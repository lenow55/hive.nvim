-- Tests for the "Chats" hub (lua/hive/agent_manager.lua) subagent rows:
-- rows must be durable (survive the state cache TTL wipe), live-rendered
-- (child events re-render), and unit-correct (clock units, status
-- precedence, buffer validity).
--
-- The cases run in a child neovim against the real modules: real scratch
-- codecompanion buffers, real hive.state, real hive.agents.hierarchy
-- sessions (created the way lua/hive/tools/subagent/lifecycle.lua does it:
-- parent_bufnr set, hidden = true), and the real hub window. Rendered rows
-- are read from the buffer with filetype "codecompanion-chat-hub".
--
-- mini.test child API notes for this build:
--   child.lua(str)    → raw nvim_exec_lua(str): statements OK, return value lost.
--   child.lua_get(str)→ nvim_exec_lua("return " .. str): EXPR ONLY, value returned.
local MiniTest = require("mini.test")

local expect = MiniTest.expect
local child = MiniTest.new_child_neovim()
local new_set = MiniTest.new_set

local T = new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "scripts/minimal_init.lua" })
      child.lua([[
        vim.opt.rtp:prepend(".")

        package.loaded["codecompanion.utils.log"] = {
          debug = function() end,
          info = function() end,
          warn = function() end,
          error = function() end,
          trace = function() end,
        }
        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
          setup_winbar = function() end,
        }

        require("hive.agents.hierarchy").clear()
      ]])
    end,
    post_case = function()
      pcall(child.lua, 'pcall(function() require("hive.agent_manager").close() end)')
      child.stop()
    end,
  },
})

--- Create a scratch buffer with the given filetype in the child neovim.
---@param ft string|nil
---@return number bufnr
local function mkbuf(ft)
  return child.lua_get(
    string.format(
      "(function() local b = vim.api.nvim_create_buf(false, true); if %q ~= '' then vim.api.nvim_set_option_value('filetype', %q, { buf = b }) end; return b end)()",
      ft or "",
      ft or ""
    )
  )
end

--- Create a hierarchy session the way lifecycle.lua spawn_child does it.
---@param opts table bufnr, parent_bufnr?, agent_name, description?, hidden?
local function mk_session(opts)
  child.lua(
    string.format(
      [[
      require("hive.agents.hierarchy").create_session({
        bufnr = %d,
        parent_bufnr = %s,
        agent_name = %q,
        agent_type = "subagent",
        description = %q,
        hidden = %s,
      })
    ]],
      opts.bufnr,
      opts.parent_bufnr and tostring(opts.parent_bufnr) or "nil",
      opts.agent_name or "worker",
      opts.description or "",
      tostring(opts.hidden or true)
    )
  )
end

--- Open the real hub (singleton) and stash the hub bufnr in a child global.
---@return boolean ok
local function open_hub()
  local ok = child.lua_get([[
    (function()
      require("hive.agent_manager").open()
      local api = vim.api
      _G.hub_bufnr = nil
      for _, b in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_valid(b) and api.nvim_get_option_value("filetype", { buf = b }) == "codecompanion-chat-hub" then
          _G.hub_bufnr = b
        end
      end
      return _G.hub_bufnr ~= nil
    end)()
  ]])
  return ok
end

--- Read the rendered hub lines.
---@return string[] lines
local function hub_lines()
  local lines = child.lua_get([[
    (function()
      if not _G.hub_bufnr then return {} end
      return vim.api.nvim_buf_get_lines(_G.hub_bufnr, 0, -1, false)
    end)()
  ]])
  return lines or {}
end

local function join(lines)
  return table.concat(lines or {}, "\n")
end

--- Find a child header line (name appears in the header) and the following
--- status line.
---@param lines string[]
---@param name string
---@return string|nil header_line
---@return string|nil status_line
local function child_status(lines, name)
  for i, l in ipairs(lines) do
    if l:find(name, 1, true) then return l, lines[i + 1] end
  end
  return nil, nil
end

--- Render the hub synchronously.
local function hub_refresh()
  child.lua('require("hive.agent_manager").refresh()')
end

T["hub"] = new_set()

T["hub"]["get_children finds children even when the parent has no session"] = function()
  local summary = child.lua_get([[
    (function()
      local hierarchy = require("hive.agents.hierarchy")
      hierarchy.clear()

      -- The async case: children spawned by a parent chat that never got
      -- its own hierarchy session (parent.children stays empty).
      hierarchy.create_session({ bufnr = 11, parent_bufnr = 10, agent_name = "explorer", agent_type = "subagent" })
      hierarchy.create_session({ bufnr = 12, parent_bufnr = 10, agent_name = "analyzer", agent_type = "subagent" })
      local first_call = hierarchy.get_children(10)
      local first_snapshot = vim.deepcopy(first_call)

      -- Returned table is a copy: callers cannot mutate the hierarchy.
      table.insert(first_call, 99)
      local after_mutation = hierarchy.get_children(10)

      -- Parent session exists but the reverse link was not recorded (the
      -- child was created before the parent's session). The scan must still
      -- find the child.
      hierarchy.clear()
      hierarchy.create_session({ bufnr = 21, parent_bufnr = 20, agent_name = "worker", agent_type = "subagent" })
      hierarchy.create_session({ bufnr = 20, agent_name = "orchestrator", agent_type = "agent" })
      local scan_only = hierarchy.get_children(20)

      return {
        first_snapshot = first_snapshot,
        after_mutation = after_mutation,
        scan_only = scan_only,
      }
    end)()
  ]])
  expect.equality(
    { 11, 12 },
    summary.first_snapshot,
    "must list every live session whose parent_bufnr matches, ascending"
  )
  expect.equality({ 11, 12 }, summary.after_mutation, "returned table must be a copy callers cannot mutate")
  expect.equality(
    { 21 },
    summary.scan_only,
    "must find children even when the parent's own session lacks the reverse link"
  )
end

T["hub"]["subagent rows survive the parent's state reset"] = function()
  local parent = mkbuf("codecompanion")
  local c1 = mkbuf("codecompanion")
  local c2 = mkbuf("codecompanion")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))

  -- Sessions created the way lifecycle.lua spawn_child does them.
  mk_session({ bufnr = c1, parent_bufnr = parent, agent_name = "Explorer", description = "Find auth files" })
  mk_session({ bufnr = c2, parent_bufnr = parent, agent_name = "Analyzer", description = "Check API errors" })
  child.lua(string.format("local h = require('hive.agents.hierarchy'); h.start_timer(%d); h.start_timer(%d)", c1, c2))
  child.lua(
    string.format(
      "require('hive.state').setup({})\nlocal m = require('hive.state').instance(); m:on_chat_opened(%d); m:on_subagent_started(%d, %d, { agent_name = 'Explorer' }); m:on_subagent_started(%d, %d, { agent_name = 'Analyzer' })",
      parent,
      parent,
      c1,
      parent,
      c2
    )
  )

  expect.equality(true, open_hub(), "hub buffer must exist")

  -- The orchestrator's request finishes and the completion timer fires:
  -- the state cache (the old sole source for children) is wiped.
  child.lua(
    string.format(
      "local m = require('hive.state').instance(); m:on_tool_finished(%d, 'task'); m:on_request_finished(%d, 'success'); m:on_chat_done(%d); m:reset_parent_state(%d)",
      parent,
      parent,
      parent,
      parent
    )
  )
  hub_refresh()

  local lines = hub_lines()
  local h1, s1 = child_status(lines, "Explorer")
  local h2, s2 = child_status(lines, "Analyzer")
  expect.equality(true, h1 ~= nil, "Explorer row must survive reset_parent_state, got: " .. join(lines))
  expect.equality(true, h2 ~= nil, "Analyzer row must survive reset_parent_state, got: " .. join(lines))
  expect.equality(
    true,
    s1 ~= nil and s1:find("Running", 1, true) ~= nil,
    "Explorer must show a live Running status, got: " .. tostring(s1)
  )
  expect.equality(
    true,
    s2 ~= nil and s2:find("Running", 1, true) ~= nil,
    "Analyzer must show a live Running status, got: " .. tostring(s2)
  )
end

T["hub"]["rows persist after completion and drop when the child chat closes"] = function()
  local parent = mkbuf("codecompanion")
  local c1 = mkbuf("codecompanion")
  local c2 = mkbuf("codecompanion")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))

  mk_session({ bufnr = c1, parent_bufnr = parent, agent_name = "Explorer", description = "Find auth files" })
  mk_session({ bufnr = c2, parent_bufnr = parent, agent_name = "Analyzer", description = "Check API errors" })
  child.lua(string.format("local h = require('hive.agents.hierarchy'); h.start_timer(%d); h.start_timer(%d)", c1, c2))

  expect.equality(true, open_hub(), "hub buffer must exist")
  -- The first hub render pcalls require("codecompanion"), whose module-load
  -- reinitialises _G.codecompanion_buffers = {}; restore the chat list the
  -- way a live session holds it, then re-render.
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  hub_refresh()

  -- Child 1 completes; its chat stays open: the Done row must persist.
  child.lua(string.format("require('hive.agents.hierarchy').set_status(%d, 'completed', 'ok')", c1))
  hub_refresh()
  local lines = hub_lines()
  local h1, s1 = child_status(lines, "Explorer")
  expect.equality(true, h1 ~= nil, "completed child's row must persist while its chat is open, got: " .. join(lines))
  expect.equality(
    true,
    s1 ~= nil and s1:find("Done", 1, true) ~= nil,
    "completed child must render Done with its duration, got: " .. tostring(s1)
  )
  local h2 = child_status(lines, "Analyzer")
  expect.equality(true, h2 ~= nil, "sibling child row must be unaffected, got: " .. join(lines))

  -- (hidden) marker (brief rule 8): sessions were created hidden = true, so
  -- the marker must render while hidden and disappear after hierarchy.show().
  local _, s2h = child_status(lines, "Analyzer")
  expect.equality(
    true,
    s2h ~= nil and s2h:find("(hidden)", 1, true) ~= nil,
    "hidden child must render the (hidden) marker while hidden, got: " .. tostring(s2h)
  )
  child.lua(string.format("require('hive.agents.hierarchy').show(%d)", c1))
  hub_refresh()
  lines = hub_lines()
  local _, s1v = child_status(lines, "Explorer")
  local _, s2v = child_status(lines, "Analyzer")
  expect.equality(
    true,
    s1v ~= nil and s1v:find("(hidden)", 1, true) == nil,
    "(hidden) marker must disappear after hierarchy.show(), got: " .. tostring(s1v)
  )
  expect.equality(
    true,
    s2v ~= nil and s2v:find("(hidden)", 1, true) ~= nil,
    "still-hidden sibling must keep its (hidden) marker, got: " .. tostring(s2v)
  )

  -- User closes child 1's chat: the row disappears.
  child.lua(
    string.format("require('hive.agents.hierarchy').remove(%d); vim.api.nvim_buf_delete(%d, { force = true })", c1, c1)
  )
  hub_refresh()
  lines = hub_lines()
  local h1b = child_status(lines, "Explorer")
  local h2b = child_status(lines, "Analyzer")
  expect.equality(true, h1b == nil, "closed child's row must be gone, got: " .. join(lines))
  expect.equality(true, h2b ~= nil, "still-open sibling row must remain, got: " .. join(lines))
end

T["hub"]["terminal session status beats a stale cached running status"] = function()
  local helper = child.lua_get([[
    (function()
      local ChatHub = require("hive.agent_manager")._ChatHub
      if not ChatHub then return { ok = false } end
      local hub = ChatHub.new()
      local r = hub._resolve_child_status
      if type(r) ~= "function" then return { ok = false } end
      return {
        ok = true,
        terminal_session_vs_stale_running = r(hub, "completed", "running"),
        failed_session_vs_running = r(hub, "failed", "running"),
        state_completed_vs_session_running = r(hub, "running", "completed"),
        both_terminal_session_wins = r(hub, "failed", "completed"),
        both_non_terminal_session_wins = r(hub, "running", "pending"),
      }
    end)()
  ]])
  expect.equality(true, helper.ok, "agent_manager must expose _ChatHub with _resolve_child_status")
  expect.equality("completed", helper.terminal_session_vs_stale_running, "session terminal beats cached running")
  expect.equality("failed", helper.failed_session_vs_running, "session failed beats cached running")
  expect.equality(
    "completed",
    helper.state_completed_vs_session_running,
    "state terminal beats non-terminal session status"
  )
  expect.equality("failed", helper.both_terminal_session_wins, "both terminal: the session status wins")
  expect.equality("running", helper.both_non_terminal_session_wins, "both non-terminal: the live session status wins")

  -- End-to-end: sessions marked completed/failed must render Done/Failed
  -- even while the state cache still says running.
  local parent = mkbuf("codecompanion")
  local c1 = mkbuf("codecompanion")
  local c2 = mkbuf("codecompanion")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))

  mk_session({ bufnr = c1, parent_bufnr = parent, agent_name = "Explorer", description = "Find auth files" })
  mk_session({ bufnr = c2, parent_bufnr = parent, agent_name = "Analyzer", description = "Check API errors" })
  child.lua(string.format("local h = require('hive.agents.hierarchy'); h.start_timer(%d); h.start_timer(%d)", c1, c2))
  child.lua(
    string.format("require('hive.state').setup({}); require('hive.state').instance():on_chat_opened(%d)", parent)
  )
  child.lua(
    string.format(
      "local h = require('hive.agents.hierarchy'); h.set_status(%d, 'completed', 'ok'); h.set_status(%d, 'failed', 'boom')",
      c1,
      c2
    )
  )
  -- Stale state cache: both children "running", sessions terminal.
  child.lua(
    string.format(
      "local m = require('hive.state').instance(); m:on_subagent_started(%d, %d, { agent_name = 'Explorer' }); m:on_subagent_started(%d, %d, { agent_name = 'Analyzer' })",
      parent,
      c1,
      parent,
      c2
    )
  )

  expect.equality(true, open_hub(), "hub buffer must exist")
  hub_refresh()
  local lines = hub_lines()
  local _, s1 = child_status(lines, "Explorer")
  local _, s2 = child_status(lines, "Analyzer")
  expect.equality(
    true,
    s1 ~= nil and s1:find("Done", 1, true) ~= nil,
    "terminal session must beat stale cached running, got: " .. tostring(s1)
  )
  expect.equality(
    true,
    s1 ~= nil and s1:find("Running", 1, true) == nil,
    "stale running must not win, got: " .. tostring(s1)
  )
  expect.equality(
    true,
    s2 ~= nil and s2:find("Failed", 1, true) ~= nil,
    "terminal failed session must beat stale cached running, got: " .. tostring(s2)
  )
end

T["hub"]["elapsed time is unit-correct for state-only rows"] = function()
  local parent = mkbuf("codecompanion")
  -- State-only child: a valid buffer with NO hierarchy session (rows render
  -- only while their buffer is valid, so the fixture uses a real one).
  local ghost = mkbuf(nil)
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  child.lua(
    string.format(
      "require('hive.state').setup({})\nlocal p = require('hive.state').instance():get_parent(%d, true)\n-- Deterministic clock: fixed 500 ms start time (uv.now ms).\np.subagents[%d] = { child_bufnr = %d, agent_name = 'Ghost', agent_type = 'task', status = 'running', tool_count = 3, description = 'No session here', start_time = vim.uv.now() - 500 }",
      parent,
      ghost,
      ghost
    )
  )

  expect.equality(true, open_hub(), "hub buffer must exist")
  hub_refresh()
  local lines = hub_lines()
  local h, s = child_status(lines, "Ghost")
  expect.equality(true, h ~= nil, "state-only child row must render, got: " .. join(lines))
  -- The elapsed must be on the second scale (~500ms + a few ms of test
  -- overhead). The old bug treated this uv.now-ms value as hrtime
  -- nanoseconds and rendered "850m 27s"; that must not reappear.
  local ms
  local m = s and s:match("%s(%d+)ms%s*$")
  if m then
    ms = tonumber(m)
  else
    local sec = s and s:match("%s(%d+%.%d+)s%s*$")
    if sec then ms = tonumber(sec) * 1000 end
  end
  expect.equality(true, ms ~= nil, "status line must end with an elapsed value, got: " .. tostring(s))
  expect.equality(true, ms >= 400 and ms <= 3000, "elapsed must be ~500ms (second scale), got: " .. tostring(s))
  expect.equality(
    true,
    s:find("%d+m ", 1) == nil,
    "absurd minute-scale output (e.g. 850m) must not appear, got: " .. tostring(s)
  )
end

T["hub"]["needs animation while only a child is running"] = function()
  local parent = mkbuf("codecompanion")
  local c1 = mkbuf("codecompanion")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  mk_session({ bufnr = c1, parent_bufnr = parent, agent_name = "Explorer", description = "Find auth files" })
  child.lua(string.format("require('hive.agents.hierarchy').start_timer(%d)", c1))
  child.lua(
    string.format("require('hive.state').setup({}); require('hive.state').instance():on_chat_opened(%d)", parent)
  )

  local result = child.lua_get([[
    (function()
      local ChatHub = require("hive.agent_manager")._ChatHub
      if not ChatHub then return { ok = false } end
      local hub = ChatHub.new()
      return { ok = true, needs = hub:_needs_animation() }
    end)()
  ]])
  expect.equality(true, result.ok, "agent_manager must expose _ChatHub for test construction")
  expect.equality(true, result.needs, "parent idle but one child running: _needs_animation() must be true")

  -- And when the child becomes terminal, animation is no longer needed.
  child.lua(string.format("require('hive.agents.hierarchy').set_status(%d, 'completed', 'ok')", c1))
  local after = child.lua_get("require('hive.agent_manager')._ChatHub.new():_needs_animation()")
  expect.equality(false, after, "all children terminal and parent idle: _needs_animation() must be false")
end

T["hub"]["no hub entry points at an invalid or negative child buffer"] = function()
  local parent = mkbuf("codecompanion")
  local c2 = mkbuf("codecompanion") -- created, then deleted before the hub opens
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  child.lua(string.format("vim.api.nvim_buf_delete(%d, { force = true })", c2))
  child.lua(
    string.format(
      "require('hive.state').setup({})\nlocal m = require('hive.state').instance()\nm:on_chat_opened(%d)\n-- Spawn-failure placeholder: negative bufnr.\nm:on_subagent_started(%d, -1, { agent_name = 'Phantom' })\n-- A child whose buffer has already been deleted.\nm:on_subagent_started(%d, %d, { agent_name = 'Ghost' })",
      parent,
      parent,
      parent,
      c2
    )
  )

  expect.equality(true, open_hub(), "hub buffer must exist")
  hub_refresh()

  local entries = child.lua_get([[
    (function()
      local inst = require("hive.agent_manager")._get_instance()
      local out = {}
      if inst and inst.entries then
        for _, e in ipairs(inst.entries) do
          table.insert(out, e.bufnr or "none")
        end
      end
      return out
    end)()
  ]]) or {}
  -- Positive control: the case must not pass vacuously. The parent buffer is
  -- in _G.codecompanion_buffers, so its header row must be present in
  -- entries — if discovery is broken the negative loop below would be empty.
  local parent_present = false
  for _, bufnr in ipairs(entries) do
    if bufnr == parent then parent_present = true end
  end
  expect.equality(
    true,
    #entries >= 1 and parent_present,
    "parent chat must be present in hub.entries so the negative checks below run, got: " .. vim.inspect(entries)
  )
  for _, bufnr in ipairs(entries) do
    expect.equality(
      false,
      bufnr == -1 or bufnr == vim.NIL,
      "no entry may point at a negative/invalid bufnr, got: " .. vim.inspect(entries)
    )
  end
  local lines = hub_lines()
  local ghost = child_status(lines, "Ghost")
  expect.equality(true, ghost == nil, "deleted child buffer must not render a row, got: " .. join(lines))
  expect.equality(
    true,
    join(lines):find("Phantom", 1, true) == nil,
    "spawn-failure placeholder must never render, got: " .. join(lines)
  )
end

T["hub"]["subagent completed event re-renders the hub without a manual refresh"] = function()
  -- Rule 6: the hub must re-render from the subagent lifecycle events
  -- themselves. hive.state and the spinner are not involved here (the state
  -- instance is nil, spinner.lua is never loaded in the child), and the tick
  -- timer is explicitly stopped below, so the hub's own autocmd — deferred
  -- through vim.schedule — is the only re-render source left.
  local parent = mkbuf("codecompanion")
  local c1 = mkbuf("codecompanion")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  mk_session({ bufnr = c1, parent_bufnr = parent, agent_name = "Explorer", description = "Find auth files" })
  child.lua(string.format("require('hive.agents.hierarchy').start_timer(%d)", c1))

  expect.equality(true, open_hub(), "hub buffer must exist")
  -- The first hub render pcalls require("codecompanion"), whose module-load
  -- reinitialises _G.codecompanion_buffers = {}; restore the chat list the
  -- way a live session holds it, then re-render.
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  hub_refresh()

  local before = join(hub_lines())
  local _, s_before = child_status(hub_lines(), "Explorer")
  expect.equality(
    true,
    s_before ~= nil and s_before:find("Running", 1, true) ~= nil,
    "child must render Running before the event, got: " .. tostring(s_before)
  )

  -- Static panel: stop the tick timer so no tick can re-render before the event.
  local stopped = child.lua_get([[
    (function()
      local inst = require("hive.agent_manager")._get_instance()
      inst:_stop_timer()
      return inst.timer == nil
    end)()
  ]])
  expect.equality(true, stopped, "tick timer must be stopped (panel static) before the event fires")

  -- The session becomes terminal the way lifecycle.lua marks it, but with no
  -- timer and no render the row must still show the stale Running status.
  child.lua(string.format("require('hive.agents.hierarchy').set_status(%d, 'completed', 'ok')", c1))
  local _, s_stale = child_status(hub_lines(), "Explorer")
  expect.equality(
    true,
    s_stale ~= nil and s_stale:find("Running", 1, true) ~= nil,
    "with the timer stopped the row must stay stale until an event re-renders, got: " .. tostring(s_stale)
  )

  -- Fire the real HiveSubagentCompleted user event the task tool fires.
  child.lua(
    string.format(
      'require("hive.tools.subagent.utils").fire("SubagentCompleted", { parent_bufnr = %d, child_bufnr = %d, status = "success", tool_count = 0, duration_ms = 10 })',
      parent,
      c1
    )
  )

  -- Wait for the hub's vim.schedule-deferred re-render — no refresh() call.
  -- The wait runs inside the child (one roundtrip): vim.wait() processes the
  -- child's event loop, so the scheduled re-render lands while we wait.
  -- If the event path is broken this returns the stale line after 5 s and
  -- the assertion below fails fast.
  local s_after = child.lua_get([[
    (function()
      local deadline = vim.uv.now() + 5000
      local s = nil
      while true do
        local hub = _G.hub_bufnr
        if hub and vim.api.nvim_buf_is_valid(hub) then
          local lines = vim.api.nvim_buf_get_lines(hub, 0, -1, false)
          for i, l in ipairs(lines) do
            if l:find("Explorer", 1, true) then
              s = lines[i + 1]
              if s and s:find("Done", 1, true) then return s end
              break
            end
          end
        end
        if vim.uv.now() > deadline then return s end
        vim.wait(50)
      end
    end)()
  ]])

  local after = join(hub_lines())
  expect.equality(
    true,
    s_after ~= nil and s_after:find("Done", 1, true) ~= nil,
    "child row must show Done after HiveSubagentCompleted without calling refresh(), got: " .. tostring(s_after)
  )
  expect.equality(true, before ~= after, "rendered hub rows must change purely from the event")
end

T["hub"]["renders selectable pending blueprint row, opens approval UI on <CR>, and safely no-ops on x"] = function()
  local parent = mkbuf("codecompanion")
  local res = child.lua_get(string.format(
    [[
    (function()
      local parent = %d
      local parent_closed = false
      local parent_hidden = false
      local parent_chat = {
        bufnr = parent,
        adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
        ui = {
          hide = function() parent_hidden = true end,
          open = function() end,
        },
        close = function() parent_closed = true end,
        tools = {
          refresh = function(self)
            self.tools_config = { read_file = { description = "Read file" }, groups = {} }
            return self
          end,
        },
        add_buf_message = function() end,
        add_message = function() end,
        submit = function() end,
      }

      package.loaded["codecompanion"] = {
        buf_get_chat = function(b)
          if b == parent then return parent_chat end
        end,
      }
      _G.codecompanion_buffers = { parent }

      local blueprints = require("hive.builder.blueprints")
      local catalog = require("hive.builder.catalog")
      blueprints.clear_all()
      local snap = catalog.build_snapshot(parent_chat)
      local batch = assert(blueprints.enqueue_batch(parent_chat, {
        {
          name = "bp_one",
          role = "Role 1",
          base_preset = "implementer",
          tools = { "read_file" },
          skills = {},
          system_prompt = "Work 1",
        },
        {
          name = "bp_two",
          role = "Role 2",
          base_preset = "tester",
          tools = { "read_file" },
          skills = {},
          system_prompt = "Work 2",
        },
      }, snap))

      local mgr = require("hive.agent_manager")
      mgr.open()
      local hub_bufnr
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_get_option_value("filetype", { buf = b }) == "codecompanion-chat-hub" then
          hub_bufnr = b
        end
      end
      local lines_two = hub_bufnr and vim.api.nvim_buf_get_lines(hub_bufnr, 0, -1, false) or {}

      local inst = mgr._get_instance()
      local bp_idx = nil
      for i, e in ipairs(inst.entries or {}) do
        if e.kind == "blueprints" and e.bufnr == parent then
          bp_idx = i
          break
        end
      end

      local opened_chats = {}
      local builder = require("hive.builder")
      local orig_open_approval = builder.open_approval
      builder.open_approval = function(chat)
        table.insert(opened_chats, chat)
      end

      if bp_idx then
        inst.cursor_idx = bp_idx
        inst:_sync_cursor_to_entry()
        inst:_open_selected()
        inst:_close_selected()
      end
      builder.open_approval = orig_open_approval

      -- Approve one blueprint so pending count drops to 1 -> singular wording
      assert(blueprints.approve(parent, batch.pending_ids[1]))
      mgr.refresh()
      local lines_one = hub_bufnr and vim.api.nvim_buf_get_lines(hub_bufnr, 0, -1, false) or {}

      -- Clear remaining blueprint -> pending row disappears
      blueprints.clear(parent)
      mgr.refresh()
      local lines_zero = hub_bufnr and vim.api.nvim_buf_get_lines(hub_bufnr, 0, -1, false) or {}

      return {
        text_two = table.concat(lines_two, "\n"),
        text_one = table.concat(lines_one, "\n"),
        text_zero = table.concat(lines_zero, "\n"),
        bp_idx = bp_idx,
        opened_count = #opened_chats,
        opened_bufnr = opened_chats[1] and opened_chats[1].bufnr or nil,
        parent_hidden = parent_hidden,
        parent_closed = parent_closed,
        parent_valid = vim.api.nvim_buf_is_valid(parent),
      }
    end)()
  ]],
    parent
  ))

  expect.equality(res.bp_idx ~= nil, true)
  expect.equality(res.text_two:find("⏳ 2 blueprints awaiting approval", 1, true) ~= nil, true)
  expect.equality(res.opened_count, 1)
  expect.equality(res.opened_bufnr, parent)
  expect.equality(res.parent_hidden, false)
  expect.equality(res.parent_closed, false)
  expect.equality(res.parent_valid, true)
  expect.equality(res.text_one:find("⏳ 1 blueprint awaiting approval", 1, true) ~= nil, true)
  expect.equality(res.text_zero:find("awaiting approval", 1, true) == nil, true)
end

T["hub"]["renders tool approval on children and parents, sorts awaiting first, shows folded badge, and updates on events"] = function()
  local parent = mkbuf("codecompanion")
  local c_run = mkbuf("codecompanion")
  local c_wait_named = mkbuf("codecompanion")
  local c_wait_nil = mkbuf("codecompanion")

  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  mk_session({ bufnr = parent, agent_name = "Build", agent_type = "agent" })
  mk_session({ bufnr = c_run, parent_bufnr = parent, agent_name = "Alpha", description = "Normal running" })
  mk_session({ bufnr = c_wait_named, parent_bufnr = parent, agent_name = "Beta", description = "Needs cmd approval" })
  mk_session({ bufnr = c_wait_nil, parent_bufnr = parent, agent_name = "Gamma", description = "Needs diff approval" })

  child.lua(string.format(
    [[
      local h = require("hive.agents.hierarchy")
      h.set_status(%d, "running")
      h.set_status(%d, "running")
      h.set_status(%d, "running")
      h.set_awaiting_approval(%d, "run_command")
      h.set_awaiting_approval(%d, nil)
    ]],
    c_run,
    c_wait_named,
    c_wait_nil,
    c_wait_named,
    c_wait_nil
  ))

  expect.equality(true, open_hub(), "hub buffer must exist")
  child.lua(string.format("_G.codecompanion_buffers = { %d }", parent))
  hub_refresh()

  local lines = hub_lines()
  local joined = join(lines)
  local pos_alpha = joined:find("Alpha", 1, true)
  local pos_beta = joined:find("Beta", 1, true)
  local pos_gamma = joined:find("Gamma", 1, true)
  local _, s_beta = child_status(lines, "Beta")
  local _, s_gamma = child_status(lines, "Gamma")

  -- Check DiagnosticWarn highlight on Beta's approval status line
  local beta_has_warn_hl = child.lua_get([[
    (function()
      local inst = require("hive.agent_manager")._get_instance()
      local lines = vim.api.nvim_buf_get_lines(inst.bufnr, 0, -1, false)
      for i, l in ipairs(lines) do
        if l:find("⚠ Approval: run_command", 1, true) then
          local marks = vim.api.nvim_buf_get_extmarks(inst.bufnr, inst.ns_id, { i - 1, 0 }, { i - 1, -1 }, { details = true })
          for _, m in ipairs(marks) do
            if m[4] and m[4].hl_group == "DiagnosticWarn" then return true end
          end
        end
      end
      return false
    end)()
  ]])

  -- Check folded summary includes approval count
  local folded_text = child.lua_get(string.format(
    [[
      (function()
        local inst = require("hive.agent_manager")._get_instance()
        inst.folded[%d] = true
        inst:_render()
        return table.concat(vim.api.nvim_buf_get_lines(inst.bufnr, 0, -1, false), "\n")
      end)()
    ]],
    parent
  ))

  -- Check idle parent with own awaiting_approval renders approval line + event-driven re-render
  local parent_event_res = child.lua_get(string.format(
    [[
      (function()
        local inst = require("hive.agent_manager")._get_instance()
        local h = require("hive.agents.hierarchy")
        inst.folded[%d] = false
        inst:_stop_timer()
        h.set_awaiting_approval(%d, "edit_file")
        vim.api.nvim_exec_autocmds("User", {
          pattern = "CodeCompanionToolApprovalRequested",
          data = { bufnr = %d, name = "edit_file" },
        })
        local deadline = vim.uv.now() + 2000
        local with_parent = ""
        while vim.uv.now() < deadline do
          with_parent = table.concat(vim.api.nvim_buf_get_lines(inst.bufnr, 0, -1, false), "\n")
          if with_parent:find("⚠ Approval: edit_file", 1, true) then break end
          vim.wait(30)
        end
        h.clear_awaiting_approval(%d)
        vim.api.nvim_exec_autocmds("User", {
          pattern = "CodeCompanionToolApprovalFinished",
          data = { bufnr = %d, choice = "Accept" },
        })
        deadline = vim.uv.now() + 2000
        local after_fin = ""
        while vim.uv.now() < deadline do
          after_fin = table.concat(vim.api.nvim_buf_get_lines(inst.bufnr, 0, -1, false), "\n")
          if not after_fin:find("⚠ Approval: edit_file", 1, true) then break end
          vim.wait(30)
        end
        return {
          has_parent_approval = with_parent:find("⚠ Approval: edit_file", 1, true) ~= nil,
          cleared_after_fin = after_fin:find("⚠ Approval: edit_file", 1, true) == nil,
        }
      end)()
    ]],
    parent,
    parent,
    parent,
    parent,
    parent
  ))

  expect.equality(s_beta ~= nil and s_beta:find("⚠ Approval: run_command", 1, true) ~= nil, true)
  expect.equality(s_gamma ~= nil and s_gamma:find("⚠ Approval required", 1, true) ~= nil, true)
  expect.equality(s_gamma ~= nil and s_gamma:find("nil", 1, true) == nil, true)
  expect.equality(pos_beta < pos_alpha and pos_gamma < pos_alpha, true)
  expect.equality(beta_has_warn_hl, true)
  expect.equality(folded_text:find("▸ 3 subagent(s) folded · ⚠ 2 approval", 1, true) ~= nil, true)
  expect.equality(parent_event_res.has_parent_approval, true)
  expect.equality(parent_event_res.cleared_after_fin, true)
end

return T
