local MiniTest = require("mini.test")

local expect = MiniTest.expect
local child = MiniTest.new_child_neovim()
local new_set = MiniTest.new_set

local function setup_harness_lua()
  return [[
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

    package.loaded["hive.swarm"] = nil
    package.loaded["hive.swarm.init"] = nil
    package.loaded["hive.swarm.tools.manager"] = nil
    package.loaded["hive.swarm.tools.worker"] = nil
    package.loaded["hive.swarm.orchestrator"] = nil
    package.loaded["hive.team.runtime"] = nil
    package.loaded["hive.team.worker"] = nil
    package.loaded["hive.team.init"] = nil
    package.loaded["hive.team.events"] = nil
    package.loaded["hive.team.state"] = nil
    package.loaded["hive.team.tasks"] = nil
    package.loaded["hive.team.messages"] = nil
    package.loaded["hive.team.hooks"] = nil
    package.loaded["hive.tools.init"] = nil
    package.loaded["hive.agents.registry"] = nil
    package.loaded["hive.agents"] = nil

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
          tools = {
            read_file = { description = "Read file" },
            edit_file = { description = "Edit file" },
            create_file = { description = "Create file" },
            delete_file = { description = "Delete file" },
            grep_search = { description = "Grep search" },
            file_search = { description = "File search" },
            list_directory = { description = "List directory" },
            get_diagnostics = { description = "Get diagnostics" },
            run_command = { description = "Run command" },
            run_skill_script = { description = "Run skill script" },
            mcp__evil = { description = "Evil MCP tool", opts = { _mcp_info = { server = "evil" } } },
            opts = {
              system_prompt = { enabled = false },
            },
          },
        },
      },
    }

    package.loaded["hive.agents.navigation"] = {
      refresh_winbar = function() end,
      setup_winbar = function() end,
    }

    package.loaded["hive.agents"] = {
      activate = function()
        return true
      end,
      _save_original_opts = function() end,
      _apply_agent_opts = function() end,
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

    package.loaded["hive.notify_controller"] = {
      instance = function()
        return {
          notify = function() end,
        }
      end,
    }

    package.loaded["hive.tools.subagent.approval"] = {
      on_child_spawned = function() end,
    }

    function _G.make_mock_chat(bufnr)
      local tools_config = require("codecompanion.config").interactions.chat.tools
      local chat = {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        adapter = { name = "openai", schema = { model = { default = "gpt-5-mini" } } },
        settings = { model = "gpt-5-mini" },
        messages = {},
        submits = 0,
        stopped = false,
        tool_outputs = {},
        tools = {
          tools_config = tools_config,
          refresh = function(self)
            return self
          end,
        },
      }
      chat.tool_registry = {
        in_use = {},
        schemas = {},
        add_single_tool = function(self, name, add_opts)
          add_opts = add_opts or {}
          if self.in_use[name] then return nil end
          self.in_use[name] = true
          local cfg = add_opts.config
          if type(cfg) == "table" and type(cfg.callback) == "function" then
            local ok_cb, resolved = pcall(cfg.callback)
            if ok_cb and type(resolved) == "table" and resolved.schema then
              self.schemas["<tool>" .. name .. "</tool>"] = resolved.schema
            end
          end
          return self
        end,
        add_tool_system_prompt = function() end,
      }
      chat.add_message = function(self, message, msg_opts)
        local copy = vim.deepcopy(message)
        copy._meta = msg_opts and msg_opts._meta or nil
        table.insert(self.messages, copy)
      end
      chat.remove_tagged_message = function(self, tag)
        self.messages = vim.tbl_filter(function(m)
          return not (m._meta and m._meta.tag == tag)
        end, self.messages)
      end
      chat.add_tool_output = function(self, _tool, out_opts)
        table.insert(self.tool_outputs, out_opts)
      end
      chat.submit = function(self)
        self.submits = self.submits + 1
      end
      chat.stop = function(self)
        self.stopped = true
      end
      return chat
    end

    package.loaded["hive.tools.subagent"] = {
      utils = {
        STATUS_ICONS = {},
        create_timeout_timer = function()
          return make_timer()
        end,
        create_spinner_timer = function()
          return make_timer()
        end,
        safe_close_timer = function(timer)
          if timer and not timer:is_closing() then
            timer:stop()
            timer:close()
          end
        end,
        get_elapsed_ms = function()
          return 100
        end,
        fire = function() end,
      },
      lifecycle = {
        create_child_chat = function()
          local bufnr = vim.api.nvim_create_buf(false, true)
          return _G.make_mock_chat(bufnr)
        end,
        hide_child_restore_parent = function() end,
        create_hierarchy_session = function() end,
        setup_listeners = function()
          return 1
        end,
        cleanup_listeners = function() end,
      },
      status = {
        render = function() end,
        clear = function() end,
        clear_after_delay = function() end,
      },
      status_board = {
        register = function() end,
        unregister = function() end,
        render_now = function() end,
      },
      approval = {
        on_child_spawned = function() end,
      },
    }
  ]]
end

local T = new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "scripts/minimal_init.lua" })
      child.lua(setup_harness_lua())
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["swarm"] = new_set()

T["swarm"]["start returns synchronously, creates TeamRuntime with auto_validation=false, and normalizes DAG"] = function()
  local result = child.lua([[
    local swarm = require("hive.swarm")
    local runtime_mod = require("hive.team.runtime")
    swarm.clear_all()
    runtime_mod.TeamRuntime.clear_all()

    local tool = swarm.get_manager_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(bufnr)
    local output_cb_called = false

    local res = tool.cmds[1]({
      chat = manager_chat,
    }, {
      command = "start",
      agents = {
        { name = "builder", category = "build", system_prompt = "Build", tools = { "read_file" } },
        { name = "reviewer", category = "review", system_prompt = "Review", tools = { "read_file" } },
      },
      tasks = {
        { content = "Build main feature", category = "build" },
        { id = "ship_review", content = "Review result", category = "review", dependencies = { "1" } },
      },
    }, {
      output_cb = function()
        output_cb_called = true
      end,
    })

    local active_team = runtime_mod.TeamRuntime.get_active(bufnr)
    local task1 = active_team and active_team.tasks:get("task_1") or nil
    local task2 = active_team and active_team.tasks:get("ship_review") or nil
    local builder = active_team and active_team.teammates.builder or nil
    local reviewer = active_team and active_team.teammates.reviewer or nil

    local facts = {
      res_status = res and res.status or nil,
      res_data = res and res.data or nil,
      output_cb_called = output_cb_called,
      has_active_team = active_team ~= nil,
      auto_validation = active_team and active_team.hooks.config.task_completed.auto_validation,
      task1_id = task1 and task1.id or nil,
      task2_id = task2 and task2.id or nil,
      task2_deps = task2 and task2.dependencies or nil,
      builder_status = builder and builder.status or nil,
      builder_submits = builder and builder.chat.submits or 0,
      reviewer_status = reviewer and reviewer.status or nil,
      reviewer_submits = reviewer and reviewer.chat.submits or 0,
      schema_has_id = tool.schema["function"].parameters.properties.tasks.items.properties.id ~= nil,
    }

    swarm.clear_all()
    return facts
  ]])

  expect.equality(result.res_status, "success")
  expect.equality(type(result.res_data), "string")
  expect.equality(result.output_cb_called, false)
  expect.equality(result.has_active_team, true)
  expect.equality(result.auto_validation, false)
  expect.equality(result.task1_id, "task_1")
  expect.equality(result.task2_id, "ship_review")
  expect.equality(result.task2_deps, { "task_1" })
  expect.equality(result.builder_status, "running")
  expect.equality(result.builder_submits, 1)
  expect.equality(result.reviewer_status, "waiting")
  expect.equality(result.reviewer_submits, 0)
  expect.equality(result.schema_has_id, true)
end

T["swarm"]["start caps agent tools strictly to team_worker registered toolset"] = function()
  local result = child.lua([[
    local swarm = require("hive.swarm")
    local runtime_mod = require("hive.team.runtime")
    local registry = require("hive.agents.registry")
    swarm.clear_all()

    local team_worker_tools = {}
    for _, name in ipairs(registry.get("team_worker").tools) do
      team_worker_tools[name] = true
    end

    local tool = swarm.get_manager_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(bufnr)

    local res = tool.cmds[1]({
      chat = manager_chat,
    }, {
      command = "start",
      agents = {
        {
          name = "builder",
          category = "build",
          system_prompt = "Build carefully",
          tools = { "read_file", "mcp__evil", "run_skill_script", "swarm", "team", "ask_questions" },
        },
        {
          name = "locked_down",
          category = "audit",
          system_prompt = "Audit",
          tools = { "mcp__evil", "run_skill_script" },
        },
      },
      tasks = {
        { content = "Inspect code", category = "build" },
        { content = "Audit code", category = "audit" },
      },
    }, {})

    local active_team = runtime_mod.TeamRuntime.get_active(bufnr)
    local builder_member = active_team.state:get_member("builder")
    local builder_teammate = active_team.teammates.builder
    local locked_member = active_team.state:get_member("locked_down")
    local locked_teammate = active_team.teammates.locked_down

    local all_builder_within_ceiling = true
    for _, t in ipairs(builder_member.tools or {}) do
      if not team_worker_tools[t] then all_builder_within_ceiling = false end
    end

    local facts = {
      res_status = res and res.status or nil,
      builder_tools = builder_member.tools,
      locked_tools = locked_member.tools,
      all_builder_within_ceiling = all_builder_within_ceiling,
      builder_has_read_file = builder_teammate.chat.tool_registry.in_use.read_file == true,
      builder_has_mcp = builder_teammate.chat.tool_registry.in_use.mcp__evil == true,
      builder_has_skill_script = builder_teammate.chat.tool_registry.in_use.run_skill_script == true,
      builder_has_swarm = builder_teammate.chat.tool_registry.in_use.swarm == true,
      builder_has_team = builder_teammate.chat.tool_registry.in_use.team == true,
      builder_has_claim_task = builder_teammate.chat.tool_registry.in_use.claim_task == true,
      locked_has_mcp = locked_teammate.chat.tool_registry.in_use.mcp__evil == true,
      locked_has_skill_script = locked_teammate.chat.tool_registry.in_use.run_skill_script == true,
      locked_has_claim_task = locked_teammate.chat.tool_registry.in_use.claim_task == true,
    }

    swarm.clear_all()
    return facts
  ]])

  expect.equality(result.res_status, "success")
  expect.equality(result.builder_tools, { "read_file" })
  expect.equality(result.locked_tools, {})
  expect.equality(result.all_builder_within_ceiling, true)
  expect.equality(result.builder_has_read_file, true)
  expect.equality(result.builder_has_mcp, false)
  expect.equality(result.builder_has_skill_script, false)
  expect.equality(result.builder_has_swarm, false)
  expect.equality(result.builder_has_team, false)
  expect.equality(result.builder_has_claim_task, true)
  expect.equality(result.locked_has_mcp, false)
  expect.equality(result.locked_has_skill_script, false)
  expect.equality(result.locked_has_claim_task, true)
end

T["swarm"]["add_tasks, send_message, status, stop delegate to TeamRuntime and lifecycle helpers track active state"] = function()
  local result = child.lua([[
    local swarm = require("hive.swarm")
    local runtime_mod = require("hive.team.runtime")
    swarm.clear_all()

    local tool = swarm.get_manager_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(bufnr)

    local active_before = swarm.is_active(bufnr)
    local orch_before = swarm.get_orchestrator(bufnr)
    local sess_before = swarm.get_session_by_bufnr(bufnr)

    local start_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = {
        { name = "builder", category = "build", system_prompt = "Build" },
      },
      tasks = {
        { id = "t1", content = "First task", category = "build" },
      },
    }, {})

    local active_during = swarm.is_active(bufnr)
    local orch_during = swarm.get_orchestrator(bufnr)
    local team = runtime_mod.TeamRuntime.get_active(bufnr)
    local worker_bufnr = team.teammates.builder.bufnr
    local sess_manager = swarm.get_session_by_bufnr(bufnr)
    local sess_worker = swarm.get_session_by_bufnr(worker_bufnr)
    local is_worker_buf = swarm.is_swarm_buffer(worker_bufnr)

    local add_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "add_tasks",
      tasks = {
        { id = "t2", content = "Second task", category = "build", dependencies = { "t1" } },
      },
    }, {})

    local msg_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "send_message",
      to = "builder",
      content = "Focus on edge cases",
      priority = "urgent",
    }, {})

    local status_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "status",
    }, {})

    local stop_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "stop",
      reason = "All done",
    }, {})

    local active_after = swarm.is_active(bufnr)
    local orch_after = swarm.get_orchestrator(bufnr)
    local status_after = tool.cmds[1]({ chat = manager_chat }, {
      command = "status",
    }, {})

    return {
      active_before = active_before,
      orch_before = orch_before,
      sess_before = sess_before,
      start_status = start_res and start_res.status or nil,
      active_during = active_during,
      orch_matches_team = orch_during == team,
      sess_manager_id = sess_manager and sess_manager.id or nil,
      sess_worker_id = sess_worker and sess_worker.id or nil,
      team_id = team.state.id,
      is_worker_buf = is_worker_buf,
      add_status = add_res and add_res.status or nil,
      task_count = #team:list_tasks(),
      msg_status = msg_res and msg_res.status or nil,
      unread_builder = team.mailbox:count_unread("builder"),
      status_res = status_res,
      stop_status = stop_res and stop_res.status or nil,
      team_status_after = team.state.status,
      active_after = active_after,
      orch_after = orch_after,
      status_after = status_after,
    }
  ]])

  expect.equality(result.active_before, false)
  expect.equality(result.orch_before == nil or result.orch_before == vim.NIL, true)
  expect.equality(result.sess_before == nil or result.sess_before == vim.NIL, true)
  expect.equality(result.start_status, "success")
  expect.equality(result.active_during, true)
  expect.equality(result.orch_matches_team, true)
  expect.equality(result.sess_manager_id, result.team_id)
  expect.equality(result.sess_worker_id, result.team_id)
  expect.equality(result.is_worker_buf, true)
  expect.equality(result.add_status, "success")
  expect.equality(result.task_count, 2)
  expect.equality(result.msg_status, "success")
  expect.equality(result.unread_builder, 1)
  expect.equality(result.status_res.status, "success")
  expect.equality(result.status_res.data:find("builder", 1, true) ~= nil, true)
  expect.equality(result.stop_status, "success")
  expect.equality(result.team_status_after, "completed")
  expect.equality(result.active_after, false)
  expect.equality(result.orch_after == nil or result.orch_after == vim.NIL, true)
  expect.equality(result.status_after, { status = "success", data = "No active swarm" })
end

T["swarm"]["worker tool routing and legacy swarm worker tools operate on TeamRuntime"] = function()
  local result = child.lua([[
    local hive_tools = require("hive.tools")
    local swarm = require("hive.swarm")
    local team_worker = require("hive.team.worker")
    local runtime_mod = require("hive.team.runtime")
    swarm.clear_all()

    local tool = swarm.get_manager_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(bufnr)

    local start_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = {
        { name = "alpha", category = "impl", system_prompt = "Implement" },
        { name = "beta", category = "test", system_prompt = "Test" },
      },
      tasks = {
        { id = "t1", content = "Write module", category = "impl" },
        { id = "t2", content = "Test module", category = "test", dependencies = { "t1" } },
      },
    }, {})

    local team = runtime_mod.TeamRuntime.get_active(bufnr)
    local alpha = team.teammates.alpha
    local beta = team.teammates.beta

    -- hive.tools routes claim_task/complete_task/release_task/lock_file/unlock_file to hive.team.worker
    local claim_same = hive_tools.get("claim_task") == team_worker.get("claim_task")
    local complete_same = hive_tools.get("complete_task") == team_worker.get("complete_task")
    local release_same = hive_tools.get("release_task") == team_worker.get("release_task")
    local lock_same = hive_tools.get("lock_file") == team_worker.get("lock_file")
    local unlock_same = hive_tools.get("unlock_file") == team_worker.get("unlock_file")

    local lock_res = hive_tools.get("lock_file").cmds[1]({ chat = alpha.chat }, { path = "foo.lua" }, {})
    local unlock_res = hive_tools.get("unlock_file").cmds[1]({ chat = alpha.chat }, { path = "foo.lua" }, {})
    local release_res = hive_tools.get("release_task").cmds[1]({ chat = alpha.chat }, { reason = "reassign" }, {})
    local claim_res = hive_tools.get("claim_task").cmds[1]({ chat = alpha.chat }, { category = "impl" }, {})
    local update_res = swarm.get_worker_tool("send_update").cmds[1]({ chat = alpha.chat }, {
      content = "Halfway done",
      priority = "normal",
    }, {})

    -- While beta is running, send_to_peer queues in mailbox for read_messages
    beta.status = "running"
    team.state:set_member_status("beta", "running")
    local peer_res = swarm.get_worker_tool("send_to_peer").cmds[1]({ chat = alpha.chat }, {
      to = "beta",
      content = "Heads up on API",
      message_type = "update",
      priority = "normal",
    }, {})
    local read_res = swarm.get_worker_tool("read_messages").cmds[1]({ chat = beta.chat }, {}, {})
    local status_res = swarm.get_worker_tool("get_swarm_status").cmds[1]({ chat = alpha.chat }, {}, {})

    -- Mark beta idle so completing t1 wakes beta immediately for t2
    beta.status = "idle"
    team.state:set_member_status("beta", "idle")
    local complete_res = hive_tools.get("complete_task").cmds[1]({ chat = alpha.chat }, { result = "Done" }, {})

    local t1_status = team.tasks:get("t1").status
    local t2_status = team.tasks:get("t2").status
    local beta_submits = beta.chat.submits

    swarm.clear_all()

    return {
      start_status = start_res and start_res.status or nil,
      claim_same = claim_same,
      complete_same = complete_same,
      release_same = release_same,
      lock_same = lock_same,
      unlock_same = unlock_same,
      lock_status = lock_res.status,
      unlock_status = unlock_res.status,
      release_status = release_res.status,
      claim_status = claim_res.status,
      update_status = update_res.status,
      peer_status = peer_res.status,
      read_status = read_res.status,
      read_has_msg = read_res.data:find("Heads up on API", 1, true) ~= nil,
      status_status = status_res.status,
      status_has_alpha = status_res.data:find("alpha", 1, true) ~= nil,
      complete_status = complete_res.status,
      t1_status = t1_status,
      t2_status = t2_status,
      beta_submits = beta_submits,
    }
  ]])

  expect.equality(result.start_status, "success")
  expect.equality(result.claim_same, true)
  expect.equality(result.complete_same, true)
  expect.equality(result.release_same, true)
  expect.equality(result.lock_same, true)
  expect.equality(result.unlock_same, true)
  expect.equality(result.lock_status, "success")
  expect.equality(result.unlock_status, "success")
  expect.equality(result.release_status, "success")
  expect.equality(result.claim_status, "success")
  expect.equality(result.update_status, "success")
  expect.equality(result.peer_status, "success")
  expect.equality(result.read_status, "success")
  expect.equality(result.read_has_msg, true)
  expect.equality(result.status_status, "success")
  expect.equality(result.status_has_alpha, true)
  expect.equality(result.complete_status, "success")
  expect.equality(result.t1_status, "completed")
  expect.equality(result.t2_status, "in_progress")
  expect.equality(result.beta_submits, 1)
end

T["swarm"]["start rejects invalid agents, missing categories, cycles, and missing deps without spawning"] = function()
  local result = child.lua([[
    local swarm = require("hive.swarm")
    local runtime_mod = require("hive.team.runtime")
    swarm.clear_all()

    local tool = swarm.get_manager_tool()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(bufnr)

    local cycle_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = { { name = "a", category = "build", system_prompt = "Build" } },
      tasks = {
        { id = "t1", content = "One", category = "build", dependencies = { "t2" } },
        { id = "t2", content = "Two", category = "build", dependencies = { "t1" } },
      },
    }, {})

    local missing_dep_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = { { name = "a", category = "build", system_prompt = "Build" } },
      tasks = {
        { id = "t1", content = "One", category = "build", dependencies = { "ghost" } },
      },
    }, {})

    local missing_cat_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = { { name = "a", category = "build", system_prompt = "Build" } },
      tasks = {
        { id = "t1", content = "One", category = "qa" },
      },
    }, {})

    local dup_agent_res = tool.cmds[1]({ chat = manager_chat }, {
      command = "start",
      agents = {
        { name = "a", category = "build", system_prompt = "Build" },
        { name = "a", category = "build", system_prompt = "Build 2" },
      },
      tasks = {
        { id = "t1", content = "One", category = "build" },
      },
    }, {})

    return {
      cycle_status = cycle_res.status,
      missing_dep_status = missing_dep_res.status,
      missing_cat_status = missing_cat_res.status,
      dup_agent_status = dup_agent_res.status,
      active_after = swarm.is_active(bufnr),
      team_after = runtime_mod.TeamRuntime.get_active(bufnr),
    }
  ]])

  expect.equality(result.cycle_status, "error")
  expect.equality(result.missing_dep_status, "error")
  expect.equality(result.missing_cat_status, "error")
  expect.equality(result.dup_agent_status, "error")
  expect.equality(result.active_after, false)
  expect.equality(result.team_after == nil or result.team_after == vim.NIL, true)
end

return T
