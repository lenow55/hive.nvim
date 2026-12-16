-- Tests for Task 2 (team lifecycle fixes): generation-gating against
-- timer/idle races, atomic mailbox read in reconcile_member, pcall around
-- create_timeout_timer, and monotonic team ids across clear_all().
--
-- 1. stale ChatDone after wake(): ignored when no tool call happened since
--    the wake (was: stale ChatDone dropped the freshly woken RUNNING into
--    IDLE, losing the result).
-- 2. timer re-reset: _reset_timeout_timer twice back-to-back; only the
--    newest timer may produce exactly one on_timeout effect (fail).
-- 3. reconcile_member: mailbox is read exactly once per wake (single read
--    with mark_read=true instead of count_unread + read).
-- 4. _reset_timeout_timer with delay 0 (create_timeout_timer errors): no
--    error escapes, a warning is logged.
-- 5. state.clear_all() must not reset the team-id counter: a fresh
--    TeamState.new() after clear_all() must not collide with team_1.
--
-- Fixtures modeled on tests/test_team_teardown.lua (child neovim, real
-- utils/lifecycle spy-wrapped, mock chat, capturing hierarchy mocks).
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

        local function make_chat(bufnr)
          return {
            bufnr = bufnr,
            hidden = true,
            status = "ready",
            messages = {},
            submits = 0,
            stopped = false,
            tool_outputs = {},
            tool_registry = {
              in_use = {},
              add = function(self, name)
                self.in_use[name] = true
              end,
              add_tool_system_prompt = function() end,
            },
            add_message = function(self, message)
              table.insert(self.messages, vim.deepcopy(message))
            end,
            add_tool_output = function(self, _tool, opts)
              table.insert(self.tool_outputs, opts)
            end,
            submit = function(self)
              self.submits = self.submits + 1
            end,
            stop = function(self)
              self.stopped = true
            end,
          }
        end

        package.loaded["codecompanion.utils.log"] = {
          debug = function() end,
          info = function() end,
          warn = function() end,
          error = function() end,
          trace = function() end,
        }

        package.loaded["codecompanion.config"] = {
          constants = {
            SYSTEM_ROLE = "system",
            USER_ROLE = "user",
            LLM_ROLE = "llm",
          },
        }

        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
        }

        package.loaded["hive.agents"] = {
          activate = function()
            return true
          end,
        }

        package.loaded["hive.agents.hierarchy"] = {
          create_session = function() end,
          start_timer = function() end,
          set_status = function() end,
          tool_started = function() end,
          tool_finished = function() end,
          get_parent = function()
            return 0
          end,
        }

        package.loaded["hive.utils.notify"] = {
          notify = function() end,
          error_notify = function() end,
        }

        -- Real subagent foundation modules, spy-wrapped: runtime.lua holds a
        -- captured reference to `subagent`, so the wrappers must live on the
        -- same module tables the runtime sees. create_child_chat stays a mock
        -- (the real one needs CodeCompanion chats).
        package.loaded["hive.tools.subagent.utils"] = nil
        package.loaded["hive.tools.subagent.lifecycle"] = nil
        local utils = require("hive.tools.subagent.utils")
        local lifecycle = require("hive.tools.subagent.lifecycle")

        -- _G.timeout_delay_override shortens the idle timeout for tests.
        local orig_create_timeout_timer = utils.create_timeout_timer
        utils.create_timeout_timer = function(args)
          local delay = _G.timeout_delay_override or args.delay_ms
          return orig_create_timeout_timer({ delay_ms = delay, on_timeout = args.on_timeout })
        end

        -- setup_listeners returns a real augroup so teardown's cleanup is
        -- observable (autocmd creation inside a deleted group fails).
        local orig_setup_listeners = lifecycle.setup_listeners
        lifecycle.setup_listeners = function(args)
          return orig_setup_listeners({
            child_bufnr = args.child_bufnr,
            group_name = "team_teammate_teardown_test",
            callbacks = args.callbacks,
          })
        end

        package.loaded["hive.tools.subagent"] = {
          utils = utils,
          messages = require("hive.tools.subagent.messages"),
          status = require("hive.tools.subagent.status"),
          lifecycle = vim.tbl_extend("force", lifecycle, {
            create_child_chat = function(_args)
              local bufnr = vim.api.nvim_create_buf(false, true)
              return make_chat(bufnr)
            end,
            hide_child_restore_parent = function() end,
            create_hierarchy_session = function() end,
          }),
        }

        package.loaded["hive.team.runtime"] = nil
        package.loaded["hive.team.state"] = nil
        package.loaded["hive.team.messages"] = nil
        package.loaded["hive.team.hooks"] = nil
        package.loaded["hive.team.tasks"] = nil
        package.loaded["hive.team.worker"] = nil
        package.loaded["hive.tools.team"] = nil
        package.loaded["hive.notify_controller"] = {
          instance = function()
            return {
              notify = function() end,
            }
          end,
        }

        -- Build a started teammate wired to a throwaway team runtime and put
        -- it in "running" state. The teammate is stashed in
        -- _G.races_probe_teammate; its chat buffer in _G.races_bufnr.
        function _G.make_races_teammate()
          local runtime_mod = require("hive.team.runtime")
          runtime_mod.TeamRuntime.clear_all()

          local manager_bufnr = vim.api.nvim_create_buf(false, true)
          local team = runtime_mod.TeamRuntime.new({
            name = "races-test",
            manager_chat = { bufnr = manager_bufnr },
          })

          assert(team:add_member({
            name = "builder",
            system_prompt = "Build carefully",
          }))

          local teammate = team.teammates.builder
          teammate.status = "running"
          teammate.team.state:set_member_status("builder", "running")
          _G.races_bufnr = teammate.bufnr
          _G.races_probe_teammate = teammate
          return teammate
        end

        -- Release every uv timer the fixture created so the child neovim can
        -- exit cleanly after the case.
        function _G.cleanup_races_fixtures()
          local tm = _G.races_probe_teammate
          if tm then
            pcall(function() tm:_stop_timeout_timer() end)
            pcall(function() tm:_stop_grace_timer() end)
          end
        end
      ]])
    end,
    post_case = function()
      child.lua([[ _G.cleanup_races_fixtures() ]])
      child.stop()
    end,
  },
})

T["team races"] = new_set()

T["team races"]["stale ChatDone after wake() does not drop RUNNING into IDLE"] = function()
  local result = child.lua([[
    local teammate = _G.make_races_teammate()
    teammate:_stop_timeout_timer()

    -- Send the teammate into IDLE first (the state wake() accepts).
    teammate:enter_idle("test end of turn")
    teammate._in_on_chat_done = false
    teammate._last_done_at = 0

    local woke, wake_err = teammate:wake({ prompt = "fresh work", reason = "test wake" })

    -- Stale ChatDone from the PRE-wake turn arrives; no tool call has
    -- happened since wake(). It must be ignored.
    teammate:on_chat_done()

    local status_after_stale = teammate.status

    -- A genuine ChatDone after a real tool call is NOT stale.
    teammate.saw_tool_since_wake = true
    teammate:on_chat_done()

    return {
      woke = woke,
      wake_err = wake_err,
      status_after_stale = status_after_stale,
      status_after_genuine = teammate.status,
    }
  ]])

  expect.equality(result.woke, true, "wake must succeed from IDLE: " .. tostring(result.wake_err))
  expect.equality(
    result.status_after_stale,
    "running",
    "stale ChatDone must not drop the woken teammate out of RUNNING"
  )
  expect.equality(result.status_after_genuine, "idle", "ChatDone after a tool call must still end the turn in IDLE")
end

T["team races"]["timer reset twice: exactly one on_timeout effect (fail)"] = function()
  -- 10ms idle timeout through the real _reset_timeout_timer path, re-armed
  -- back-to-back so both queued callbacks would race.
  child.lua([[
    local teammate = _G.make_races_teammate()

    _G.timeout_delay_override = 10
    local ok, err = pcall(function()
      teammate:_reset_timeout_timer()
      teammate:_reset_timeout_timer()
    end)
    _G.timeout_delay_override = nil
    if not ok then error("reset: " .. tostring(err)) end

    _G.fail_calls = 0
    teammate.team.fail_member = function(_, _name, _reason)
      _G.fail_calls = _G.fail_calls + 1
    end
  ]])

  local fired = vim.wait(5000, function()
    return child.lua([[ return _G.fail_calls > 0 ]])
  end)
  if not fired then error("idle timeout callback did not fire within 5s") end
  expect.equality(fired, true)

  -- Give a stale duplicate callback (if any) time to slip in.
  vim.wait(200)

  local result = child.lua([[
    local teammate = _G.races_probe_teammate
    teammate:_stop_timeout_timer()
    -- Per M3 (Task 1 contract): status stays RUNNING until the deferred
    -- fail_member runs; the effect is counted via the fail_member spy, not
    -- the status field.
    return { fail_calls = _G.fail_calls }
  ]])
  expect.equality(result.fail_calls, 1, "exactly one on_timeout effect may fire, got " .. tostring(result.fail_calls))
end

T["team races"]["reconcile_member reads the mailbox exactly once"] = function()
  local result = child.lua([[
    local teammate = _G.make_races_teammate()
    local team = teammate.team

    -- Instrument the mailbox to count reads. Only reads WITH mark_read=true
    -- are the "consuming" reads: peek reads (mark_read=false) do not consume
    -- and a peek between them is safe, so the race fix only forbids double
    -- consumption (count_unread + read were both consuming the count).
    local read_calls = 0
    local mailbox = team.mailbox
    local orig_read = mailbox.read
    mailbox.read = function(self, recipient, opts)
      if not opts or opts.mark_read ~= false then read_calls = read_calls + 1 end
      return orig_read(self, recipient, opts)
    end

    mailbox:send({ from = "leader", to = "builder", content = "do this" })

    -- Put the member in IDLE with NO current task so reconcile's only
    -- reason to wake is the unread message (an owned ready task would
    -- short-circuit the message check entirely).
    teammate.status = "idle"
    teammate._last_done_at = 0
    teammate._last_completed = nil
    teammate.team.state:set_member_status("builder", "idle")
    teammate.team.state:set_member_current_task("builder", nil)
    teammate:_stop_timeout_timer()

    local ok = team:reconcile_member("builder")

    return { ok = ok, read_calls = read_calls }
  ]])

  expect.equality(result.ok, true, "reconcile_member must wake the idle teammate")
  expect.equality(result.read_calls, 1, "reconcile_member must read the mailbox exactly once")
end

T["team races"]["_reset_timeout_timer with delay 0: no error, warning logged"] = function()
  local result = child.lua([[
    local teammate = _G.make_races_teammate()

    local warn_calls = 0
    local log = require("codecompanion.utils.log")
    log.warn = function()
      warn_calls = warn_calls + 1
    end

    -- create_timeout_timer errors on delay_ms <= 0: the reset must swallow
    -- the error (pcall) and log a warning instead of losing the timeout
    -- silently.
    _G.timeout_delay_override = 0
    local ok, err = pcall(function() teammate:_reset_timeout_timer() end)
    _G.timeout_delay_override = nil

    return { ok = ok, err = tostring(err), warn_calls = warn_calls }
  ]])

  expect.equality(result.ok, true, "_reset_timeout_timer must not raise on delay_ms=0: " .. result.err)
  expect.equality(result.warn_calls >= 1, true, "a warning must be logged when the timer cannot be created")
end

T["team races"]["clear_all keeps team ids monotonic (no team_1 collision)"] = function()
  local first_id = child.lua([[
    local state_mod = require("hive.team.state")
    state_mod.TeamState.clear_all()
    local s = state_mod.TeamState.new({ name = "first", manager_bufnr = 0, manager_chat = {} })
    return s.id
  ]])
  expect.equality(first_id, "team_1", "after clear_all the counter must not reset: first id must be team_1")

  local second_id = child.lua([[
    local state_mod = require("hive.team.state")
    state_mod.TeamState.clear_all()
    local s = state_mod.TeamState.new({ name = "second", manager_bufnr = 0, manager_chat = {} })
    return s.id
  ]])

  expect.equality(
    second_id ~= "team_1",
    true,
    "id after clear_all must not collide with the old team_1, got " .. second_id
  )
end

return T
