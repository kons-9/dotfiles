-- nvim --headless -u NONE -i NONE -l test/chat_preview_transport.lua
dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local uv = vim.uv
local root = vim.fn.tempname()
local stdpath = vim.fn.stdpath
vim.fn.stdpath = function(which) return which == "state" and root or stdpath(which) end
vim.fn.mkdir(root .. "/chat_bridge", "p", 448)

local server = assert(uv.new_tcp())
assert(server:bind("127.0.0.1", 0))
local peer, requests = nil, {}
assert(server:listen(4, vim.schedule_wrap(function(err)
  assert(not err, err)
  local socket, partial = assert(uv.new_tcp()), ""
  assert(server:accept(socket))
  peer = socket
  assert(socket:read_start(vim.schedule_wrap(function(read_err, chunk)
    if socket:is_closing() then return end
    assert(not read_err, read_err)
    if not chunk then return socket:close() end
    partial = partial .. chunk
    while true do
      local line = partial:find("\n", 1, true)
      if not line then break end
      table.insert(requests, vim.json.decode(partial:sub(1, line - 1)))
      partial = partial:sub(line + 1)
    end
  end)))
end)))
local token = "test-token"
assert(vim.fn.writefile({ vim.json.encode({ port = server:getsockname().port, token = token }) },
  root .. "/chat_bridge/endpoint.json") == 0)

local transport = require("agent_chat.integrations.broker_client")
local function wait(pred) assert(vim.wait(3000, pred, 10)) end
local function frame(packet) return vim.json.encode(packet) .. "\n" end
local function request(method, params)
  local replies = {}
  transport.request(method, params, function(err, result)
    assert(not vim.in_fast_event())
    table.insert(replies, { err = err, result = result })
  end)
  assert(#replies == 0)
  return replies
end

local function run()
  local snapshots, disconnects = {}, {}
  transport.subscribe(function(snapshot, err)
    assert(not vim.in_fast_event())
    if snapshot then table.insert(snapshots, snapshot) else table.insert(disconnects, err) end
  end)
  local subscription_calls = 0
  local unsubscribe = transport.subscribe(function() subscription_calls = subscription_calls + 1 end)

  local first = request("list", {})
  local second = request("open", { backend = "pi" })
  wait(function() return #requests == 2 end)
  local list, open = requests[1], requests[2]
  assert(list.token == token and open.token == token and list.id ~= open.id)
  assert(list.method == "list" and vim.json.encode(list.params) == "{}")
  assert(open.method == "open" and open.params.backend == "pi")

  local frames = frame({ id = open.id, error = "broker error" })
    .. frame({ event = "snapshot", session = { id = "session" } })
    .. frame({ id = list.id, result = false })
  assert(peer:write(frames:sub(1, 8)))
  assert(not vim.wait(50, function() return #second ~= 0 end, 5))
  assert(peer:write(frames:sub(9)))
  wait(function() return #first == 1 and #second == 1 and #snapshots == 1 end)
  assert(not first[1].err and first[1].result == false and second[1].err == "broker error")
  assert(snapshots[1].id == "session" and subscription_calls == 1)
  unsubscribe()

  local mutation = request("send", { session = "session", text = "do not retry" })
  wait(function() return #requests == 3 end)
  assert(requests[3].method == "send" and requests[3].token == token)
  peer:close()
  wait(function() return #mutation == 1 and #disconnects == 1 end)
  assert(mutation[1].err == disconnects[1])
  assert(not vim.wait(150, function() return #requests > 3 end, 10))

  local again = request("list")
  wait(function() return #requests >= 4 end)
  assert(#requests == 4 and requests[4].method == "list")
  assert(peer:write(frame({ id = requests[4].id, result = vim.NIL })))
  wait(function() return #again == 1 end)
  assert(not again[1].err and again[1].result == nil and #mutation == 1 and subscription_calls == 1)

  local shutdown = request("shutdown")
  wait(function() return #requests == 5 end)
  assert(peer:write(frame({ id = requests[5].id, result = vim.NIL })))
  wait(function() return #shutdown == 1 end)
  assert(not shutdown[1].err)
  peer:close()
  assert(not vim.wait(150, function() return #disconnects > 1 end, 10))

  assert(vim.fn.delete(root .. "/chat_bridge/endpoint.json") == 0)
  for _, method in ipairs({ "open", "send", "cancel", "permission", "set_config" }) do
    local offline = request(method, { session = "old-session" })
    wait(function() return #offline == 1 end)
    assert(offline[1].err:find("existing broker is not running", 1, true), method)
  end
  local offline_shutdown = request("shutdown")
  wait(function() return #offline_shutdown == 1 end)
  assert(offline_shutdown[1].err:find("existing broker is not running", 1, true))
  assert(#requests == 5 and #disconnects == 1)
end

local function test_spawn_env()
  -- Use the real launch path without starting Node, and exercise both host branches.
  local executables = require("agent_chat.integrations.node_runtime")
  local old_spawn, old_resolve, old_env = uv.spawn, executables.resolve_node, executables.broker_env
  local old_has, old_environ = vim.fn.has, vim.fn.environ
  local windows, extra, spawned
  executables.resolve_node = function(callback) callback(nil, { node = "test-node" }) end
  executables.broker_env = function() return extra end
  vim.fn.has = function(feature) return feature == "win32" and (windows and 1 or 0) or old_has(feature) end
  vim.fn.environ = function()
    return { Path = "inherited Path", PATH = "inherited PATH", chat_bridge_mise_path = "old", Home = "x=y" }
  end
  uv.spawn = function(node, opts)
    assert(node == "test-node" and opts.detached and opts.hide)
    spawned = opts
    return nil, "test spawn failure"
  end

  local function launch_env(win, overrides)
    windows, extra, spawned = win, overrides, nil
    local replies = request("list")
    wait(function() return #replies == 1 end)
    assert(replies[1].err:find("test spawn failure", 1, true) and spawned)
    if not spawned.env then return end
    local values = {}
    for _, entry in ipairs(spawned.env) do
      local name, value = entry:match("^([^=]+)=(.*)$")
      local key = win and name:upper() or name
      assert(not values[key], "duplicate environment variable: " .. name)
      values[key] = value
    end
    return values
  end
  local function check()
    local overrides = { CHAT_BRIDGE_MISE_PATH = "resolved=path" }
    local win = launch_env(true, overrides)
    assert(win.HOME == "x=y" and win.PATH and win.CHAT_BRIDGE_MISE_PATH == "resolved=path")
    local posix = launch_env(false, overrides)
    assert(posix.Home == "x=y" and posix.PATH == "inherited PATH" and posix.Path == "inherited Path")
    assert(posix.chat_bridge_mise_path == "old" and posix.CHAT_BRIDGE_MISE_PATH == "resolved=path")
    assert(launch_env(true, {}) == nil, "without overrides the spawn should inherit the environment unchanged")
  end
  local ok, failure = xpcall(check, debug.traceback)
  uv.spawn, executables.resolve_node, executables.broker_env = old_spawn, old_resolve, old_env
  vim.fn.has, vim.fn.environ = old_has, old_environ
  assert(ok, failure)
end

local ok, failure = xpcall(function()
  run()
  test_spawn_env()
end, debug.traceback)
if peer and not peer:is_closing() then peer:close() end
server:close()
vim.fn.stdpath = stdpath
vim.fn.delete(root, "rf")
assert(ok, failure)
print("ChatPreview transport: framing, replies, snapshots, reconnect, no mutation retry, spawn environment passed")
