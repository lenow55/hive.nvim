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

        local function make_timer()
          return {
            stop = function() end,
            close = function() end,
            is_closing = function()
              return false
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
          interactions = {
            chat = {
              tools = {},
            },
          },
        }

        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
        }

        package.loaded["hive.agents"] = {
          activate = function() end,
        }

        package.loaded["hive.agents.hierarchy"] = {
          start_timer = function() end,
          set_status = function() end,
          get_parent = function()
            return 0
          end,
          tool_started = function() end,
          tool_finished = function() end,
        }

        package.loaded["hive.tools.subagent"] = {
          utils = {
            STATUS_ICONS = {},
            create_timeout_timer = function(_args)
              return make_timer()
            end,
            create_spinner_timer = function(_args)
              return make_timer()
            end,
            safe_close_timer = function(timer)
              if timer and not timer:is_closing() then
                timer:stop()
                timer:close()
              end
            end,
            get_elapsed_ms = function(_start)
              return 3000
            end,
            fire = function() end,
          },
          status = {
            render = function() end,
            clear = function() end,
            clear_after_delay = function() end,
          },
          lifecycle = {
            cleanup_listeners = function() end,
          },
        }

        package.loaded["hive.tools.subagent.models"] = {
          detect_suspicious_fast_completion = function(_args)
            return false, nil
          end,
        }

        package.loaded["hive.swarm.session"] = nil
        package.loaded["hive.swarm.orchestrator"] = nil
        package.loaded["hive.swarm.agent"] = nil
        package.loaded["hive.swarm.tools.manager"] = nil
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["swarm"] = new_set()

T["swarm"]["manager normalizes task ids and numeric dependency aliases"] = function()
  local result = child.lua([[
    _G._captured_swarm_tasks = nil

    package.loaded["hive.swarm.orchestrator"] = {
      SwarmOrchestrator = {
        new = function(_args)
          return {
            session = { tasks = {} },
            define_agent = function(self, _agent)
              return self, nil
            end,
            define_tasks = function(self, tasks)
              _G._captured_swarm_tasks = vim.deepcopy(tasks)
              return self
            end,
            start = function()
              return true, nil
            end,
            stop = function() end,
          }
        end,
      },
    }

    local manager = require("hive.swarm.tools.manager")
    local tool = manager.get_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)

    local result = tool.cmds[1]({
      chat = { bufnr = bufnr },
    }, {
      command = "start",
      agents = {
        { name = "builder", category = "build", system_prompt = "Build", tools = {} },
        { name = "reviewer", category = "review", system_prompt = "Review", tools = {} },
      },
      tasks = {
        { content = "Build main feature", category = "build" },
        { id = "ship_review", content = "Review result", category = "review", dependencies = { "1" } },
      },
    }, {
      output_cb = function() end,
    })

    manager.clear_all()

    return {
      status = result and result.status or "ok",
      error = result and result.data or nil,
      captured = _G._captured_swarm_tasks ~= nil,
      first_id = _G._captured_swarm_tasks and _G._captured_swarm_tasks[1].id or nil,
      second_id = _G._captured_swarm_tasks and _G._captured_swarm_tasks[2].id or nil,
      second_dep = _G._captured_swarm_tasks and _G._captured_swarm_tasks[2].dependencies[1] or nil,
      schema_has_id = tool.schema["function"].parameters.properties.tasks.items.properties.id ~= nil,
    }
  ]])

  expect.equality(result.status, "ok")
  expect.equality(result.error == nil or result.error == vim.NIL, true)
  expect.equality(result.captured, true)
  expect.equality(result.first_id, "task_1")
  expect.equality(result.second_id, "ship_review")
  expect.equality(result.second_dep, "task_1")
  expect.equality(result.schema_has_id, true)
end

T["swarm"]["session work state keeps validator waiting until dependencies finish"] = function()
  local result = child.lua([[
    local session_mod = require("hive.swarm.session")
    session_mod.clear_all()

    local session = session_mod.SwarmSession.new({
      manager_bufnr = 1,
      manager_chat = { bufnr = 1 },
    })

    session:add_agent({
      name = "builder",
      category = "build",
      system_prompt = "Build",
      tools = {},
    })
    session:add_agent({
      name = "validator",
      category = "validation",
      system_prompt = "Validate",
      tools = {},
    })

    local tasks = assert(session:add_tasks({
      { id = "task_build_1", content = "Implement part 1", category = "build" },
      { id = "task_build_2", content = "Implement part 2", category = "build" },
      {
        id = "task_validate",
        content = "Validate results",
        category = "validation",
        dependencies = { "task_build_1", "task_build_2" },
      },
    }))

    session:start()

    local waiting_before = session:get_agent_work_state("validator")

    session:claim_task("builder", "build")
    session:complete_task("builder", "done 1")
    local waiting_mid = session:get_agent_work_state("validator")

    session:claim_task("builder", "build")
    session:complete_task("builder", "done 2")
    local after = session:get_agent_work_state("validator")

    return {
      created_ids = { tasks[1].id, tasks[2].id, tasks[3].id },
      waiting_before = waiting_before,
      waiting_mid = waiting_mid,
      after = after,
    }
  ]])

  expect.equality(result.created_ids, { "task_build_1", "task_build_2", "task_validate" })
  expect.equality(result.waiting_before, "waiting")
  expect.equality(result.waiting_mid, "waiting")
  expect.equality(result.after, "claimable")
end

T["swarm"]["reconcile wakes idle agents when work becomes claimable"] = function()
  local result = child.lua([[
    local session_mod = require("hive.swarm.session")
    session_mod.clear_all()
    local orchestrator_mod = require("hive.swarm.orchestrator")

    local session = session_mod.SwarmSession.new({
      manager_bufnr = 2,
      manager_chat = { bufnr = 2 },
    })

    session:add_agent({
      name = "validator",
      category = "validation",
      system_prompt = "Validate",
      tools = {},
    })

    assert(session:add_tasks({
      { id = "task_validate", content = "Validate", category = "validation" },
    }))

    session:start()
    session:set_agent_status("validator", "idle")

    local wake_message = nil
    local orchestrator = setmetatable({
      session = session,
      session_id = session.id,
      agents = {
        validator = {
          name = "validator",
          _resubmit = function(_, message)
            wake_message = message
          end,
        },
      },
    }, {
      __index = orchestrator_mod.SwarmOrchestrator,
    })

    orchestrator:reconcile("test")

    return {
      wake_message = wake_message,
    }
  ]])

  expect.equality(type(result.wake_message), "string")
  expect.equality(result.wake_message:find("claim_task", 1, true) ~= nil, true)
end

T["swarm"]["reconcile fails fast when unresolved work cannot make progress"] = function()
  local result = child.lua([[
    local session_mod = require("hive.swarm.session")
    session_mod.clear_all()
    local orchestrator_mod = require("hive.swarm.orchestrator")

    local session = session_mod.SwarmSession.new({
      manager_bufnr = 3,
      manager_chat = { bufnr = 3 },
    })

    session:add_agent({
      name = "builder",
      category = "build",
      system_prompt = "Build",
      tools = {},
    })

    assert(session:add_tasks({
      { id = "task_blocked", content = "Blocked task", category = "build" },
    }))

    session:start()
    session.tasks.task_blocked.status = session_mod.TASK_STATUS.BLOCKED
    session:set_agent_status("builder", "idle")

    local failure = nil
    local orchestrator = setmetatable({
      session = session,
      session_id = session.id,
      agents = {
        builder = {
          name = "builder",
          _resubmit = function() end,
        },
      },
      fail = function(_, message)
        failure = message
      end,
    }, {
      __index = orchestrator_mod.SwarmOrchestrator,
    })

    orchestrator:reconcile("deadlock")

    return failure
  ]])

  expect.equality(type(result), "string")
  expect.equality(result:find("Deadlock", 1, true) ~= nil, true)
end

T["swarm"]["agent goes idle instead of completing when only waiting work remains"] = function()
  local result = child.lua([[
    local session_mod = require("hive.swarm.session")
    package.loaded["hive.swarm.session"] = {
      SESSION_STATUS = session_mod.SESSION_STATUS,
      get = function(_session_id)
        return {
          status = session_mod.SESSION_STATUS.ACTIVE,
          has_stop_signal = function()
            return false
          end,
          get_agent_work_state = function()
            return "waiting"
          end,
          set_agent_status = function() end,
        }
      end,
    }

    local agent_mod = require("hive.swarm.agent")
    local agent = agent_mod.SwarmAgent.new({
      name = "validator",
      category = "validation",
      session_id = "swarm_test",
      system_prompt = "Validate",
      tools = {},
    })

    agent.bufnr = 55
    agent.chat = { status = "success" }
    agent.started_at = vim.uv.hrtime()

    local idle_reason = nil
    local completed = false
    local failed = nil

    agent.enter_idle = function(_, reason)
      idle_reason = reason
    end
    agent.complete = function()
      completed = true
    end
    agent.fail = function(_, err)
      failed = err
    end

    agent:on_chat_done()

    return {
      idle_reason = idle_reason,
      completed = completed,
      failed = failed,
    }
  ]])

  expect.equality(type(result.idle_reason), "string")
  expect.equality(result.completed, false)
  expect.equality(result.failed == nil or result.failed == vim.NIL, true)
end

-- The T-12 root-cause fix made every child listener multi-shot (a Lua autocmd
-- callback returning true is DELETED by Neovim after the first match, so before
-- the fix each listener only ever saw ONE event and a swarm agent could not be
-- driven twice). That means CodeCompanionChatDone now reaches a live agent MORE
-- THAN ONCE per turn: CodeCompanion emits a duplicate ChatDone when a request is
-- stopped/cancelled (observed in the field: two ChatDone for one child in the
-- same second). Without a dedupe window, on_chat_done would run the turn logic
-- again and _resubmit the agent a second time for the very same turn — two
-- overlapping requests, resubmit_count inflated twice, and after
-- MAX_RESUBMIT_ATTEMPTS (3) the agent fails while its work is still fine.

--- Build an agent wired to the REAL lifecycle.setup_listeners, so the test
--- drives actual User autocommands (mocking setup_listeners is what hid the
--- one-shot bug for all of T-11/T-12).
local function make_listening_agent()
  return child.lua([=[
    local real_lifecycle = require("hive.tools.subagent.lifecycle")
    package.loaded["hive.tools.subagent"].lifecycle.setup_listeners = function(args)
      return real_lifecycle.setup_listeners(args)
    end

    local session_mod = require("hive.swarm.session")
    package.loaded["hive.swarm.session"] = {
      SESSION_STATUS = session_mod.SESSION_STATUS,
      get = function()
        return {
          status = session_mod.SESSION_STATUS.ACTIVE,
          has_stop_signal = function()
            return false
          end,
          get_agent_work_state = function()
            return "claimable"
          end,
          set_agent_status = function() end,
          release_agent_locks = function() end,
          release_task = function() end,
          send_message = function() end,
          all_agents_done = function()
            return false
          end,
          all_tasks_done = function()
            return false
          end,
        }
      end,
    }

    local agent_mod = require("hive.swarm.agent")
    local agent = agent_mod.SwarmAgent.new({
      name = "worker",
      category = "build",
      session_id = "swarm_turn_guard",
      system_prompt = "Work",
      tools = {},
    })

    local bufnr = vim.api.nvim_create_buf(true, true)
    agent.bufnr = bufnr
    agent.status = "working"
    agent.started_at = vim.uv.hrtime()
    agent.chat = {
      status = "success",
      submitted = 0,
      add_message = function() end,
      submit = function(self)
        self.submitted = self.submitted + 1
      end,
    }
    -- Never let the real completion/failure machinery run in this test.
    agent.complete = function() end
    agent.fail = function() end
    agent.enter_idle = function() end

    agent:setup_events()

    _G.swarm_agent = agent
    _G.swarm_bufnr = bufnr
    _G.swarm_fired = 0

    return { bufnr = bufnr }
  ]=])
end

local function fire_chat_done(times)
  child.lua(([[
    for _ = 1, %d do
      _G.swarm_fired = _G.swarm_fired + 1
      vim.api.nvim_exec_autocmds("User", {
        pattern = "CodeCompanionChatDone",
        data = { bufnr = _G.swarm_bufnr },
      })
    end
  ]]):format(times))
end

T["swarm"]["one CodeCompanionChatDone reaches the agent through the real autocmd"] = function()
  make_listening_agent()
  fire_chat_done(1)

  local out = child.lua([[
    return { submitted = _G.swarm_agent.chat.submitted, resubmits = _G.swarm_agent.resubmit_count }
  ]])
  expect.equality(out.submitted, 1, "a ChatDone must resubmit the agent once, got: " .. tostring(out.submitted))
  expect.equality(out.resubmits, 1)
end

T["swarm"]["a duplicate ChatDone in the same turn must not resubmit twice"] = function()
  make_listening_agent()
  -- CodeCompanion emits ChatDone twice when a request is stopped/cancelled.
  fire_chat_done(2)

  local out = child.lua([[
    return { submitted = _G.swarm_agent.chat.submitted, resubmits = _G.swarm_agent.resubmit_count }
  ]])
  expect.equality(
    out.submitted,
    1,
    ("only ONE submit per turn: a duplicate ChatDone must not start a second request (got %d)"):format(out.submitted)
  )
  expect.equality(out.resubmits, 1, "resubmit_count must not double-count one turn")
end

T["swarm"]["the resubmit of the handled turn must NOT release the dedupe window"] = function()
  make_listening_agent()
  fire_chat_done(1)
  fire_chat_done(2)

  -- Field shape of the bug: the original ChatDone is handled (and resubmits the
  -- agent), and the DUPLICATE arrives after that resubmit is already in flight. A
  -- release-on-submit hook would let it straight through, so the window must hold.
  child.lua([=[
    _G.swarm_agent:_resubmit("wake: new work available")
  ]=])
  local after_wake = child.lua([[
    return { submitted = _G.swarm_agent.chat.submitted }
  ]])
  expect.equality(after_wake.submitted, 2, "the wake submit must go out")

  fire_chat_done(1)
  local out = child.lua([[
    return { submitted = _G.swarm_agent.chat.submitted }
  ]])
  expect.equality(
    out.submitted,
    2,
    ("a ChatDone inside the window stays a duplicate even after a resubmit, got %d submits"):format(out.submitted)
  )
end

T["swarm"]["a ChatDone after the dedupe window (a turn nobody submitted for) is handled"] = function()
  make_listening_agent()
  fire_chat_done(1)

  -- Age the record instead of sleeping: the user typed into this agent's chat
  -- himself, so no start/_resubmit path ran, yet this new turn must be handled.
  child.lua([=[
    _G.swarm_agent._last_done_at = vim.uv.hrtime() - 60 * 1000 * 1000000
  ]=])
  fire_chat_done(1)

  local out = child.lua([[
    return { submitted = _G.swarm_agent.chat.submitted }
  ]])
  expect.equality(
    out.submitted,
    2,
    ("an expired dedupe window must not swallow a later ChatDone, got %d submits"):format(out.submitted)
  )
end

return T
