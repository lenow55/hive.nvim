-- Tests for Task 1 (team lifecycle fixes): idempotent teardown() on
-- TeammateRuntime.
--
-- Closes HIGH #1 (uv-timer leak: on_timeout never stopped the fired
-- timer), HIGH #3 (buffer/autogroup leak: cleanup_listeners/nvim_buf_delete
-- were never called from lua/hive/team/) and MED-HIGH #4 (late scheduled
-- callbacks after state:destroy() — protected by the teardown_done gate).
--
-- Fixtures modeled on tests/test_team.lua (child neovim, mock chat with
-- stop, capturing hierarchy mocks). Unlike test_team.lua the subagent mock
-- RE-USES the real utils/lifecycle modules (spy-wrapped) so runtime.lua's
-- captured `subagent` table and the test helpers always see the same
-- functions.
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
        -- _G.teardown_probe_teammate; its chat buffer in _G.teardown_bufnr.
        function _G.make_teardown_teammate()
          local runtime_mod = require("hive.team.runtime")
          runtime_mod.TeamRuntime.clear_all()

          local manager_bufnr = vim.api.nvim_create_buf(false, true)
          local team = runtime_mod.TeamRuntime.new({
            name = "teardown-test",
            manager_chat = { bufnr = manager_bufnr },
          })

          assert(team:add_member({
            name = "builder",
            system_prompt = "Build carefully",
          }))

          local teammate = team.teammates.builder
          teammate.status = "running"
          teammate.team.state:set_member_status("builder", "running")
          _G.teardown_bufnr = teammate.bufnr
          _G.teardown_probe_teammate = teammate
          return teammate
        end

        -- Re-arm the idle timer through the REAL _reset_timeout_timer code
        -- path with a 10ms delay so the idle callback fires within a test.
        function _G.arm_short_timeout_timer()
          _G.timeout_delay_override = 10
          local ok, err = pcall(function() _G.teardown_probe_teammate:_reset_timeout_timer() end)
          _G.timeout_delay_override = nil
          if not ok then error("arm_short_timeout_timer: " .. tostring(err)) end
        end

        -- Release every uv timer the fixture created so the child neovim can
        -- exit cleanly after the case.
        function _G.cleanup_teardown_fixtures()
          local tm = _G.teardown_probe_teammate
          if tm then
            pcall(function() tm:_stop_timeout_timer() end)
            pcall(function() tm:_stop_grace_timer() end)
          end
        end
      ]])
    end,
    post_case = function()
      child.lua([[ _G.cleanup_teardown_fixtures() ]])
      child.stop()
    end,
  },
})

T["team teardown"] = new_set()

T["team teardown"]["teardown removes the teammate buffer and autogroup"] = function()
  local result = child.lua([[
    local teammate = _G.make_teardown_teammate()
    local bufnr = _G.teardown_bufnr
    local aug = teammate.aug

    teammate:teardown()

    -- The listener autogroup must be gone: creating a fresh autocmd inside a
    -- deleted group id must fail.
    local aug_gone = not pcall(vim.api.nvim_create_autocmd, "User", {
      group = aug,
      pattern = "NeverFired",
      callback = function() end,
    })

    return {
      teardown_done = teammate.teardown_done,
      buf_valid = vim.api.nvim_buf_is_valid(bufnr),
      aug_gone = aug_gone,
    }
  ]])

  expect.equality(result.teardown_done, true)
  expect.equality(result.buf_valid, false)
  expect.equality(result.aug_gone, true)
end

T["team teardown"]["second teardown is a no-op and raises no error"] = function()
  local result = child.lua([[
    local teammate = _G.make_teardown_teammate()
    local bufnr = _G.teardown_bufnr

    teammate:teardown()

    local ok, err = pcall(function() teammate:teardown() end)
    return { ok = ok, err = tostring(err), buf_valid = vim.api.nvim_buf_is_valid(bufnr) }
  ]])

  expect.equality(result.ok, true)
  expect.equality(result.buf_valid, false)
end

T["team teardown"]["on_timeout after firing leaves no live timer"] = function()
  -- 10ms idle timeout fired through the real _reset_timeout_timer path.
  child.lua([[ _G.make_teardown_teammate(); _G.arm_short_timeout_timer() ]])

  -- Wait for the timer to fire and its scheduled callback to run: the
  -- teammate must transition running -> failed via the idle timeout.
  local fired = vim.wait(5000, function()
    return child.lua([[ return _G.teardown_probe_teammate.status == "failed" ]])
  end)
  if not fired then error("idle timeout callback did not fire within 5s") end
  expect.equality(fired, true)

  -- Brief check 3: after firing, timeout_timer must be nil or closing.
  local result = child.lua([[
    local teammate = _G.teardown_probe_teammate
    return { timer = teammate.timeout_timer == nil or teammate.timeout_timer:is_closing() }
  ]])
  expect.equality(result.timer, true)

  -- Release the fixture (timers/buffers) so the child can exit cleanly.
  child.lua([[ _G.cleanup_teardown_fixtures() ]])
end

T["team teardown"]["teardown inside non-nested User autocmd leaves no stale diagnostics"] = function()
  local result = child.lua([[
    local teammate = _G.make_teardown_teammate()
    local bufnr = _G.teardown_bufnr
    local ns = vim.api.nvim_create_namespace("test_teardown_diag")
    vim.diagnostic.set(ns, bufnr, { { lnum = 0, col = 0, message = "stale diag" } })

    local aug = vim.api.nvim_create_augroup("TestNonNestedTeardown", { clear = true })
    vim.api.nvim_create_autocmd("User", {
      group = aug,
      pattern = "TestTeardownInsideAutocmd",
      callback = function()
        teammate:teardown()
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "TestTeardownInsideAutocmd" })
    pcall(vim.api.nvim_del_augroup_by_id, aug)

    local remaining = vim.diagnostic.get()
    return {
      buf_valid = vim.api.nvim_buf_is_valid(bufnr),
      diag_count = #remaining,
    }
  ]])

  expect.equality(result.buf_valid, false)
  expect.equality(result.diag_count, 0)
end

return T
