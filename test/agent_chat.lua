-- nvim --headless -u NONE -i NONE -l test/agent_chat.lua
-- Set CHAT_BRIDGE_TEST_APPLIED=1 to use the installed configuration instead.
local api = vim.api
local original_cwd = vim.fn.getcwd()
local test = dofile(vim.fs.joinpath(vim.fs.dirname(arg[0]), "agent_chat_test.lua"))
local root = test.root
local tmp = vim.fn.tempname()
vim.env.XDG_CONFIG_HOME = tmp .. "/config"
vim.env.XDG_STATE_HOME = tmp .. "/state"
vim.env.XDG_CACHE_HOME = tmp .. "/cache"
vim.lsp.log.set_level("OFF")
vim.lsp.log._set_filename(vim.fn.has("win32") == 1 and "NUL" or "/dev/null")
local node = assert(vim.fn.exepath("node") ~= "" and vim.fn.exepath("node"), "Node is required")
local function fixture(backend)
  return vim.json.encode({ node, root .. "/test/chat_bridge_fake_acp.mjs", backend, "plan" })
end
vim.env.CHAT_BRIDGE_PI_ARGV = fixture("pi")
vim.env.CHAT_BRIDGE_OPENCODE_ARGV = fixture("opencode")
vim.env.PI_CODING_AGENT_DIR = tmp .. "/pi-agent"
vim.fn.mkdir(tmp .. "/project", "p")
vim.api.nvim_set_current_dir(tmp .. "/project")
vim.o.columns = 92
vim.o.lines = 32

local transport = require("agent_chat.integrations.broker_client")
local ui = require("agent_chat")
local function wait_for(check, label)
  assert(vim.wait(35000, check, 15), "Timed out: " .. label)
end
local function type_key(key)
  api.nvim_feedkeys(vim.keycode(key), "mx", false)
end
local function state()
  return ui.live_session()
end
local function msg_count()
  return state() and #state().messages or 0
end
local input
local function prompt(text)
  api.nvim_buf_set_lines(input, 0, -1, false, { text })
  type_key("<CR>")
end

local ok, err = xpcall(function()
  vim.cmd.runtime("plugin/agent_chat.lua")
  assert(vim.fn.maparg(" cc", "n") == "", "AgentChat commands must not install global mappings")
  test.setup_global_keymaps()
  local notifications, response_events = {}, {}
  package.loaded.wezterm_notify = { show = function(message, title)
    notifications[#notifications + 1] = { message, title }
  end }
  require("lazydir.plugins.agent_chat")[1].config()
  api.nvim_create_autocmd("User", {
    pattern = "AgentChatResponseCompleted",
    callback = function(ev)
      local key = ev.data.session .. ":" .. ev.data.turn
      response_events[key] = (response_events[key] or 0) + 1
    end,
  })
  local legacy_requests = {}
  table.insert(package.loaders, 1, function(name)
    if name == "codecompanion" or name:match("^codecompanion%.") then
      legacy_requests[#legacy_requests + 1] = name
      return function() error("Unexpected CodeCompanion load: " .. name) end
    end
  end)
  local review_opened = 0
  api.nvim_create_user_command("AiReview", function() review_opened = review_opened + 1 end, {})
  type_key(" cR")
  assert(review_opened == 1 and not state())
  assert(vim.fn.maparg(" cLc", "n") == "")
  local completed = {}
  api.nvim_create_autocmd("User", {
    pattern = "AgentChatTurnDone",
    callback = function(ev) completed[ev.data.session] = true end,
  })

  local palette_opened
  vim.ui.select = function(options, _, done)
    palette_opened = options[1][1] == "チャットを開く"
    done(nil)
  end
  type_key(" ca")
  assert(palette_opened and not state())

  local previous = api.nvim_get_current_win()
  local source = api.nvim_get_current_buf()
  api.nvim_buf_set_name(source, tmp .. "/project/buffer.lua")
  vim.bo[source].filetype = "lua"
  api.nvim_buf_set_lines(source, 0, -1, false, { "return 42", "-- inline context" })
  local review_input = require("agent_chat.ui.review_comment")
  local open_review_input = review_input.open
  review_input.open = function(_, save) save("Review: add tests") end
  type_key(" cm")
  review_input.open = open_review_input
  assert(not state()) -- Editing a review comment is local, even before any chat exists.
  type_key("Vga")
  wait_for(function() return state() and #state().commands > 0 end, "Visual ga opens AgentChat before any session exists")
  local pi_id = state().id
  input = api.nvim_get_current_buf()
  local steps = 0
  vim.ui.select = function(options, _, done)
    steps = steps + 1
    return done(steps == 1 and options[1] or options[2])
  end
  type_key(" co")
  wait_for(function() return state().usage and state().usage.model == "provider/next" end, "Model configuration")
  local function complete(prefix)
    local items
    require("agent_chat.integrations.blink").new():get_completions({ line = prefix, cursor = { 1, 1 }, bufnr = input }, function(result)
      items = result.items
    end)
    return items
  end
  local local_items, backend_items = complete("/"), complete("\\")
  assert(#local_items == 1 and local_items[1].label == "/chronicle")
  assert(vim.deep_equal(vim.tbl_map(function(item) return item.label end, backend_items),
    { "\\inspect", "\\planon", "\\planoff" }))
  api.nvim_set_current_win(previous)
  api.nvim_win_set_cursor(previous, { 2, 0 })
  type_key(" ci")
  assert(api.nvim_get_current_buf() == input and msg_count() == 0)
  vim.ui.select = function(options, _, done)
    for _, action in ipairs(options) do if action[1] == "レビューコメントを添付" then return done(action) end end
  end
  type_key("gO")
  assert(msg_count() == 0)
  api.nvim_set_current_win(previous)
  type_key(" cf")
  assert(api.nvim_get_current_buf() == input and msg_count() == 0 and vim.bo[source].modified)
  vim.g.agent_chat_send_code = false
  prompt("チェック")
  assert(msg_count() == 0 and not state().busy and api.nvim_get_current_line() == "チェック")
  vim.g.agent_chat_send_code = true
  type_key("<CR>")
  wait_for(function() return state() and #state().permissions > 0 end, "Permission")
  assert(state().messages[1].text:find("Selection: buffer.lua:1\n```lua\nreturn 42", 1, true))
  assert(state().messages[1].text:find("Line: buffer.lua:2\n```lua\n-- inline context", 1, true))
  assert(state().messages[1].text:find("Review: add tests", 1, true))
  assert(state().messages[1].text:find("File: buffer.lua\n```lua\nreturn 42\n-- inline context", 1, true))
  assert(vim.deep_equal(state().messages[1].attachmentLabels,
    { "Selection: buffer.lua:1", "Line: buffer.lua:2", "Code review", "File: buffer.lua" }))
  assert(state().messages[2].tools[1].title == "SubAgent: inspect docs")
  api.nvim_buf_set_lines(input, 0, -1, false, { "送信していない下書き" })
  type_key(" cc")
  assert(not state())
  type_key(" cc")
  wait_for(function() return state() and #state().permissions > 0 end, "Chat toggle reconnects and recovers pending approval")
  assert(state().id == pi_id)
  input = api.nvim_get_current_buf()
  assert(api.nvim_get_current_line() == "送信していない下書き")
  vim.ui.select = function(options, _, done)
    for _, option in ipairs(options) do
      if option.kind == "preview" then return done(option) end
    end
    error("No approval diff preview")
  end
  type_key("<Tab>")
  local function transcript()
    return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end
  assert(transcript():find("チェック", 1, true))
  assert(transcript():find("> 添付: Code review", 1, true))
  assert(not transcript():find("Review: add tests", 1, true))
  assert(vim.fn.search("> 添付: Code review", "w") > 0)
  type_key("<CR>")
  assert(transcript():find("v 添付: Code review", 1, true))
  assert(transcript():find("Review: add tests", 1, true))
  assert(not transcript():find("return 42", 1, true), "other attachments stay folded")
  type_key("<CR>")
  assert(not transcript():find("Review: add tests", 1, true))
  type_key("G")
  assert(api.nvim_get_current_line():find("承認待ち", 1, true))
  type_key("<CR>")
  assert(vim.bo.filetype == "diff" and not vim.bo.modifiable and #state().permissions == 1)
  assert(api.nvim_win_get_config(0).relative == "")
  local diff = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  assert(diff:find("-old\n+new", 1, true))
  type_key("<Esc>")
  vim.ui.select = function(options, _, done)
    assert(options[1].kind == "allow_once")
    done(options[1])
  end
  type_key("<CR>")
  wait_for(function() return not state().busy and state().messages[2].text == "pi: selected yes" end, "Approval")
  assert(completed[pi_id])
  type_key("<Tab>")
  assert(api.nvim_get_current_line() == "送信していない下書き")
  prompt("wait for cancel")
  wait_for(function() return state().busy and msg_count() == 4 and state().messages[4].text == "pi: " end, "Streaming")
  type_key("q")
  wait_for(function() return not state().busy and state().messages[4].text == "pi: cancelled" end, "Cancel with q from composer")
  assert(api.nvim_get_current_buf() == input and state().lastTurn.outcome == "cancelled")
  prompt("subagent single")
  wait_for(function()
    local tool = state().messages[6] and state().messages[6].tools and state().messages[6].tools[1]
    return tool and tool.subagents[1].output == "Setup inspected"
  end, "SubAgent late telemetry")
  type_key("gl")
  assert(vim.bo.filetype == "agent_chat_tools")
  type_key("<CR>")
  local inspector = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  for _, fragment in ipairs({ "provider/child", "Inspect setup", "$0.000000", "1,697 tokens", "input 1662", "read · README.md", "作業経過（報告順）", "Setup inspected" }) do
    assert(inspector:find(fragment, 1, true), fragment)
  end
  type_key("<Esc>")
  prompt("read timeline")
  wait_for(function() return not state().busy and msg_count() == 8 end, "Interleaved reads complete")
  type_key("<Tab>")
  local function rows() return api.nvim_buf_get_lines(0, 0, -1, false) end
  local function row_of(label)
    for i, line in ipairs(rows()) do if line:find(label, 1, true) then return i end end
    error("Missing row: " .. label .. "\n" .. table.concat(rows(), "\n"))
  end
  local first = row_of("> Read - hoge.lua")
  assert(row_of("出力") < first and first < row_of("> Read - second.lua"))
  assert(row_of("> Read - second.lua") < row_of("hogehogehoge"))
  assert(row_of("hogehogehoge") < row_of("> Read - src/last.lua"))
  assert(row_of("> Read - src/last.lua") < row_of("完了"))
  assert(not table.concat(rows(), "\n"):find("first read output", 1, true))
  api.nvim_win_set_cursor(0, { first, 0 })
  type_key("<CR>")
  assert(row_of("v Read - hoge.lua") < row_of("first read output"))
  assert(row_of("first read output") < row_of("> Read - second.lua"))
  type_key("<CR>")
  assert(not table.concat(rows(), "\n"):find("first read output", 1, true))
  local transcript_win = api.nvim_get_current_win()
  vim.cmd.AgentChatContext()
  assert(vim.bo.filetype == "agent_chat_session_context" and not vim.bo.modifiable)
  local metadata = table.concat(rows(), "\n")
  assert(metadata:find("履歴の添付ラベル（送信済み）\n  - Selection: buffer.lua:1\n  - Line: buffer.lua:2\n  - Code review\n  - File: buffer.lua", 1, true))
  assert(metadata:find("  - hoge.lua\n  - second.lua\n  - src/last.lua", 1, true))
  assert(not metadata:find("first read output", 1, true) and not metadata:find("Review: add tests", 1, true))
  type_key("q")
  assert(api.nvim_get_current_win() == transcript_win)
  type_key("<Tab>")
  prompt("wait for cancel")
  wait_for(function() return state().busy and msg_count() == 10 end, "First session running")
  prompt("plain prompt")
  wait_for(function() return #(state().queue or {}) == 1 end, "Enqueue while responding")
  local queued_id = state().queue[1].id
  assert(state().busy and msg_count() == 10 and state().queue[1].heading == "plain prompt")
  type_key("<Tab>")
  assert(rows()[row_of("plain prompt")]:find("送信待ち", 1, true))
  type_key("<Tab>")
  -- Hold the broker response so the loading UI can be tested independently of ACP timing.
  local request, complete_open = transport.request, nil
  transport.request = function(method, params, callback, opts)
    if method == "open" and not params.session then
      return request(method, params, function(err, snapshot)
        complete_open = function() callback(err, snapshot) end
      end, opts)
    end
    return request(method, params, callback, opts)
  end
  type_key(" cn")
  transport.request = request
  assert(not state() and vim.bo.filetype == "chat_preview_input")
  assert(vim.wo.winbar:find("ロード中", 1, true))
  local loading_input = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(loading_input, 0, -1, false, { "ロード中の下書き" })
  type_key("<CR>")
  assert(api.nvim_get_current_line() == "ロード中の下書き")
  wait_for(function() return complete_open ~= nil end, "New chat broker response")
  complete_open()
  assert(state() and state().id ~= pi_id and msg_count() == 0 and #(state().queue or {}) == 0)
  assert(api.nvim_get_current_buf() == loading_input and api.nvim_get_current_line() == "ロード中の下書き")
  assert(not vim.wo.winbar:find("ロード中", 1, true))
  transport.request("cancel", { session = pi_id }, function(err) assert(not err, err) end)
  local finished, listing
  wait_for(function()
    if finished then return true end
    if not listing then
      listing = true
      transport.request("list", {}, function(err, sessions)
        listing = false
        if err then return end
        for _, item in ipairs(sessions) do
          if item.id == pi_id and not item.busy then finished = item.lastTurn end
        end
      end)
    end
    return false
  end, "First session finishes in the background")
  assert(finished.outcome == "cancelled" and finished.index == 10)
  vim.ui.select = function() error("Workspace picker should not use vim.ui.select") end
  local function open_picker()
    type_key(" cS")
    wait_for(function() return vim.wo.winbar:find("AgentChat セッション", 1, true) end, "Bottom session split")
    assert(api.nvim_win_get_config(0).relative == "" and not vim.bo.modifiable)
    wait_for(function() return table.concat(rows(), "\n"):find("wait for cancel", 1, true) end, "Live session rows arrive")
    local row = row_of("wait for cancel")
    local label = rows()[row]
    assert(label:find("チェック", 1, true) and not label:find("接続中", 1, true))
    api.nvim_win_set_cursor(0, { row, 0 })
    return label
  end
  local cancelled_label = open_picker()
  assert(cancelled_label:find("■ 停止", 1, true) and cancelled_label:find("● 未確認", 1, true))
  type_key("<CR>")
  wait_for(function() return state() and state().id == pi_id and msg_count() == 10 end, "Session picker reconnects to live chat")
  assert(state().queuePaused and #state().queue == 1 and state().queue[1].id == queued_id)
  assert(not open_picker():find("未確認", 1, true))
  type_key("q")
  input = api.nvim_get_current_buf()
  prompt("remove this queued prompt")
  wait_for(function() return #(state().queue or {}) == 2 end, "Enqueue behind a paused prompt")
  assert(state().queuePaused and not state().busy and msg_count() == 10)
  type_key("<Tab>")
  api.nvim_win_set_cursor(0, { row_of("remove this queued prompt"), 0 })
  local confirm
  vim.ui.select = function(options, _, done)
    confirm = options[1] == "取り消す"
    done(nil)
  end
  type_key("<CR>")
  assert(confirm and #state().queue == 2)
  vim.ui.select = function(options, _, done) done(options[1]) end
  type_key("<CR>")
  wait_for(function() return #(state().queue or {}) == 1 end, "Remove a confirmed queued prompt")
  assert(state().queuePaused and state().queue[1].id == queued_id and msg_count() == 10)
  api.nvim_win_set_cursor(0, { row_of("Enter で再開"), 0 })
  type_key("<CR>")
  wait_for(function() return not state().busy and msg_count() == 12 end, "Resume the paused queue explicitly")
  assert(not state().queuePaused and #(state().queue or {}) == 0)
  assert(state().messages[11].text == "plain prompt" and state().messages[12].text == "pi: こんにちは")
  vim.cmd.AgentChat("opencode")
  wait_for(function() return state() and state().backend == "opencode" end, "OpenCode")
  input = api.nvim_get_current_buf()
  prompt("plain prompt")
  wait_for(function() return msg_count() == 2 and not state().busy end, "OpenCode response")
  assert(state().messages[2].text == "opencode: こんにちは")
  local opencode_id = state().id
  api.nvim_buf_set_lines(input, 0, -1, false, { "composer survives :close" })
  vim.cmd.close()
  wait_for(function() return not state() end, "closing a chat split hides the other one")
  assert(#api.nvim_list_wins() == 1 and api.nvim_get_current_win() == previous)
  type_key(" cc")
  wait_for(function() return state() and state().id == opencode_id end, "reopen the closed split")
  assert(api.nvim_get_current_line() == "composer survives :close")

  input = api.nvim_get_current_buf()
  prompt("\\inspect example")
  wait_for(function() return #state().permissions == 1 end, "Background notification prompt is pending")
  assert(state().messages[3].text == "/inspect example", "The agent must receive the ACP slash command and its arguments")
  local permission = state().permissions[1].id
  type_key("<Esc>")
  assert(not state())
  local before = #notifications
  transport.request("permission", { session = opencode_id, id = permission, optionId = "yes" }, function(e) assert(not e, e) end)
  local background_turn = opencode_id .. ":4"
  wait_for(function() return response_events[background_turn] end, "Completion notification while chat is hidden")
  assert(#notifications == before + 1 and vim.deep_equal(notifications[#notifications],
    { "応答が完了しました: 「/inspect example」", "AgentChat / OpenCode / project" }))
  assert(not response_events[pi_id .. ":4"] and not response_events[pi_id .. ":10"], "Cancelled responses must not notify")
  type_key(" cc")
  wait_for(function() return state() and state().id == opencode_id and msg_count() == 4 end, "Reconnect after notification")
  assert(response_events[background_turn] == 1 and #notifications == before + 1, "A completed response must not notify again")

  input = api.nvim_get_current_buf()
  -- Preparing a Chronicle is local; it must not send, read history, or replace a draft.
  local original_request = transport.request
  transport.request = function(method, ...)
    if method == "shutdown" then return original_request(method, ...) end
    error("Preparing a Chronicle must not make a broker request")
  end
  api.nvim_buf_set_lines(input, 0, -1, false, { "keep this draft" })
  vim.cmd.AgentChatChronicle()
  assert(api.nvim_get_current_line() == "keep this draft")
  api.nvim_buf_set_lines(input, 0, -1, false, { "/chronicle" })
  type_key("<CR>")
  local chronicle_draft = api.nvim_buf_get_lines(input, 0, -1, false)
  assert(chronicle_draft[1]:find("Chronicle:", 1, true) and table.concat(chronicle_draft):find("AGENTS.md", 1, true))
  assert(msg_count() == 4 and not state().busy)
  api.nvim_buf_set_lines(input, 0, -1, false, { "" })
  vim.ui.select = function(options, _, done)
    for _, action in ipairs(options) do
      if action[1]:find("Chronicle:", 1, true) then return done(action) end
    end
    error("Chronicle is missing from AgentChat actions")
  end
  type_key("gO")
  assert(vim.deep_equal(api.nvim_buf_get_lines(input, 0, -1, false), chronicle_draft))
  transport.request = original_request

  vim.cmd.AgentChat("pi")
  wait_for(function() return state() and state().id == pi_id end, "Return to Pi")
  input = api.nvim_get_current_buf()
  local function plan_badge()
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if vim.bo[buf].filetype == "chat_preview_header" and vim.fn.bufwinid(buf) ~= -1 then
        return api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find("[PLAN]", 1, true) ~= nil
      end
    end
  end
  prompt("\\planon")
  wait_for(function() return state().planMode and not state().busy and plan_badge() end, "Plan mode on")
  prompt("\\planoff")
  wait_for(function() return state().planMode == false and not state().busy and plan_badge() == false end, "Plan mode off")
  assert(#legacy_requests == 0, vim.inspect(legacy_requests))
end, debug.traceback)

local stopped = false
transport.request("shutdown", {}, function() stopped = true end)
vim.wait(10000, function() return stopped end, 15)
vim.api.nvim_set_current_dir(original_cwd)
vim.wait(5000, function() return vim.fn.delete(tmp, "rf") == 0 or vim.fn.isdirectory(tmp) == 0 end, 100)
if not ok then error(err) end
print("AgentChat full stack: migrated keys, Pi/OpenCode fixtures, attachments, approval on reconnect, draft isolation, streaming, cancel and queue passed")
