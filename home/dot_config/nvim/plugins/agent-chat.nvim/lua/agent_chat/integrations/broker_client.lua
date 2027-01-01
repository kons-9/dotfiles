local M = {}
local uv = vim.uv
local api = vim.api
local node_runtime = require("agent_chat.integrations.node_runtime")
local connection
local next_id = 0
local subscribers = {}
local startup_timeout = 15000

local function complete(callback, err, result)
  vim.schedule(function() callback(err, result) end)
end

local function publish(snapshot, err)
  vim.schedule(function()
    for _, subscription in ipairs(vim.tbl_keys(subscribers)) do
      local fn = subscribers[subscription]
      if fn then
        local ok, failure = pcall(fn, snapshot, err)
        if not ok then vim.notify(tostring(failure), vim.log.levels.ERROR) end
      end
    end
  end)
end

local function stop_polling(client)
  if client.timer then
    client.timer:close()
    client.timer = nil
  end
end

local function disconnect(client, reason)
  if connection ~= client then return end
  connection = nil
  stop_polling(client)
  if client.socket then client.socket:close() end
  local err = "Chat broker: " .. reason
  for _, request in ipairs(client.waiting or {}) do complete(request.callback, err) end
  for _, request in pairs(client.pending) do
    if request.timer then request.timer:stop(); request.timer:close() end
    complete(request.callback, err)
  end
  if not client.waiting and not client.shutdown then publish(nil, err) end
end

local function send(client, request)
  next_id = next_id + 1
  local id = next_id
  local params = request.params
  local ok, json = pcall(vim.json.encode, {
    id = id, token = client.token, method = request.method, turnEvents = true,
    params = next(params) == nil and vim.empty_dict() or params,
  })
  if not ok then return complete(request.callback, "Chat broker: cannot encode request: " .. json) end
  client.pending[id] = request
  request.timer = assert(uv.new_timer())
  local starts_agent = request.method == "open" or request.method == "pi_import"
  request.timer:start(starts_agent and 75000 or 15000, 0, vim.schedule_wrap(function()
    if client.pending[id] == request then disconnect(client, request.method .. " timed out") end
  end))
  local write, err = client.socket:write(json .. "\n", vim.schedule_wrap(function(failure)
    if failure then disconnect(client, failure) end
  end))
  if not write then disconnect(client, err) end
end

local function receive(client, err, chunk)
  if connection ~= client then return end
  if not chunk then return disconnect(client, err or "connection closed") end
  local start = 1
  while true do
    local newline = chunk:find("\n", start, true)
    if not newline then break end
    local frame = chunk:sub(start, newline - 1)
    if #client.partial > 0 then
      client.partial[#client.partial + 1] = frame
      frame = table.concat(client.partial)
      client.partial = {}
    end
    local ok, packet = pcall(vim.json.decode, frame)
    start = newline + 1
    if not ok or type(packet) ~= "table" then return disconnect(client, "invalid JSON message") end
    if packet.event == "snapshot" and type(packet.session) == "table" then
      publish(packet.session)
    elseif packet.event == "turn_completed" and type(packet.session) == "string" and type(packet.turn) == "number" then
      vim.schedule(function()
        api.nvim_exec_autocmds("User", { pattern = "AgentChatResponseCompleted", modeline = false,
          data = { session = packet.session, turn = packet.turn, backend = packet.backend,
            cwd = packet.cwd, title = packet.title, prompt = packet.prompt } })
      end)
    else
      local request = client.pending[packet.id]
      if not request or (type(packet.error) ~= "string" and packet.result == nil) then
        return disconnect(client, "invalid response")
      end
      client.pending[packet.id] = nil
      request.timer:stop()
      request.timer:close()
      if type(packet.error) == "string" then
        complete(request.callback, packet.error)
      else
        if request.method == "shutdown" then client.shutdown = true end
        if packet.result == vim.NIL then packet.result = nil end
        complete(request.callback, nil, packet.result)
      end
    end
  end
  if start <= #chunk then client.partial[#client.partial + 1] = chunk:sub(start) end
end

local function connect(client, endpoint)
  local socket, err = uv.new_tcp()
  if not socket then return disconnect(client, err) end
  client.socket, client.token = socket, endpoint.token
  local attempt, failure = socket:connect("127.0.0.1", endpoint.port, vim.schedule_wrap(function(connect_err)
    if connection ~= client then return end
    if connect_err then
      return disconnect(client, "cannot connect to " .. client.descriptor .. ": " .. connect_err)
    end
    local reading, read_err = socket:read_start(vim.schedule_wrap(function(e, chunk) receive(client, e, chunk) end))
    if not reading then return disconnect(client, read_err) end
    stop_polling(client)
    local waiting = client.waiting
    client.waiting = nil
    for _, request in ipairs(waiting) do
      if connection == client then
        send(client, request)
      else
        complete(request.callback, "Chat broker: connection closed")
      end
    end
  end))
  if not attempt then disconnect(client, failure) end
end

local function read_endpoint(path)
  local fd, err, code = uv.fs_open(path, "r", 0)
  if not fd then
    if code == "ENOENT" then return end
    return nil, err
  end
  local text, read_err = uv.fs_read(fd, 4097, 0)
  uv.fs_close(fd)
  if not text then return nil, read_err end
  local ok, endpoint = pcall(vim.json.decode, text)
  if #text > 4096 or not ok or type(endpoint) ~= "table" or type(endpoint.port) ~= "number"
    or endpoint.port % 1 ~= 0 or endpoint.port < 1 or endpoint.port > 65535
    or type(endpoint.token) ~= "string" or endpoint.token == "" then
    return nil, "invalid endpoint descriptor: " .. path
  end
  return endpoint
end

local function broker_script_path()
  local info = debug.getinfo(1, "S")
  local source = info and info.source or ""
  if source:sub(1, 1) ~= "@" then return nil end
  local normalized = vim.fs.normalize(source:sub(2), { expand_env = false })
  -- This file lives at <plugin root>/lua/agent_chat/integrations/broker_client.lua.
  local plugin_root = normalized
  for _ = 1, 4 do
    plugin_root = vim.fs.dirname(plugin_root)
    if not plugin_root or plugin_root == "" then return nil end
  end
  local script = vim.fs.joinpath(plugin_root, "broker", "server.mjs")
  if uv.fs_stat(script) then return script end
  return nil
end

local function resolve_broker(callback)
  local script = broker_script_path()
  if not script then return callback("broker script not found: broker/server.mjs") end
  node_runtime.resolve_node(function(err, resolved)
    if err then return callback(err) end
    callback(nil, resolved, script)
  end)
end

local function spawn_env(resolved)
  local extra = node_runtime.broker_env(resolved)
  if next(extra) == nil then return nil end -- inherit unchanged
  local windows = vim.fn.has("win32") == 1
  local env = {}
  for _, source in ipairs({ vim.fn.environ(), extra }) do
    local names = vim.tbl_keys(source)
    table.sort(names) -- Resolve duplicates within either source deterministically.
    for _, name in ipairs(names) do
      local key = windows and vim.fn.toupper(name) or name
      env[key] = name .. "=" .. source[name]
    end
  end
  return vim.tbl_values(env)
end

local function launch(client)
  client.launched = true
  local ok, made = pcall(vim.fn.mkdir, vim.fs.dirname(client.descriptor), "p", 448)
  if not ok or made ~= 1 then return disconnect(client, "cannot create state directory for " .. client.descriptor) end
  resolve_broker(function(err, resolved, script)
    if connection ~= client or client.socket then return end
    if err then return disconnect(client, err) end
    local process, spawn_err
    process, spawn_err = uv.spawn(resolved.node, {
      args = { script, client.descriptor }, env = spawn_env(resolved), detached = true, hide = true,
    }, function(code, signal)
      process:close()
      client.exit = signal == 0 and ("exit code " .. code) or ("signal " .. signal)
    end)
    if not process then return disconnect(client, "cannot start node: " .. spawn_err) end
    process:unref()
  end)
end

-- Run the current resolver independently of any existing broker. No ACP
-- session or model request is started by this diagnostic.
function M.check(callback)
  resolve_broker(function(err, resolved, script)
    if err then return callback(err) end
    local ok, failure = pcall(vim.system, { resolved.node, script, "--check" }, {
      env = node_runtime.broker_env(resolved), text = true, timeout = 12000,
    }, vim.schedule_wrap(function(result)
      if result.code ~= 0 then
        return callback("Executable check failed (exit " .. result.code .. "): " .. vim.trim(result.stderr or ""))
      end
      local decoded, paths = pcall(vim.json.decode, result.stdout or "")
      if not decoded or type(paths) ~= "table" then return callback("Executable check returned invalid output") end
      paths.nodeVersion = resolved.version
      callback(nil, paths)
    end))
    if not ok then callback(tostring(failure)) end
  end)
end

local function poll(client)
  if connection ~= client or not client.timer then return end
  if uv.hrtime() >= client.deadline then
    local detail = client.exit and (" (node " .. client.exit .. ")") or ""
    return disconnect(client, "timed out waiting for " .. client.descriptor .. detail)
  end
  if client.socket then return end
  local endpoint, err = read_endpoint(client.descriptor)
  if endpoint then
    connect(client, endpoint)
  elseif err then
    disconnect(client, err)
  elseif not client.launched then
    if not client.allow_start then return disconnect(client, "existing broker is not running") end
    launch(client)
  end
end

function M.request(method, params, callback, opts)
  vim.schedule(function()
    if params == nil then params = {} end
    if type(method) ~= "string" or type(params) ~= "table" then
      return complete(callback, "Chat broker: expected a method string and params table")
    end
    local request = { method = method, params = params, callback = callback }
    -- A broker started here cannot contain a previously issued session ID.
    local allow_start = params.session == nil and method ~= "shutdown" and not (opts and opts.existing_only)
    if connection then
      if connection.waiting then
        connection.allow_start = connection.allow_start or allow_start
        table.insert(connection.waiting, request)
      else
        send(connection, request)
      end
      return
    end
    local client = {
      descriptor = vim.fs.joinpath(vim.fn.stdpath("state"), "chat_bridge", "endpoint.json"),
      deadline = uv.hrtime() + startup_timeout * 1e6,
      waiting = { request }, pending = {}, partial = {}, allow_start = allow_start,
    }
    connection = client
    local timer, err = uv.new_timer()
    if not timer then return disconnect(client, err) end
    client.timer = timer
    local started, start_err = timer:start(100, 100, vim.schedule_wrap(function() poll(client) end))
    if not started then return disconnect(client, start_err) end
    poll(client)
  end)
end

function M.subscribe(fn)
  local subscription = {}
  subscribers[subscription] = fn
  return function() subscribers[subscription] = nil end
end

return M
