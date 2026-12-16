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
        package.loaded["hive.team.state"] = nil
        package.loaded["hive.team.tasks"] = nil
        package.loaded["hive.team.messages"] = nil
        package.loaded["hive.team.hooks"] = nil
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["dag_and_events"] = new_set()

T["dag_and_events"]["tasks: validates DAG cycles, missing deps, positional aliases, and priority ordering"] = function()
  local result = child.lua([[
    local tasks_mod = require("hive.team.tasks")
    local store = tasks_mod.TeamTaskStore.new()

    -- Reject A <-> B cycle atomically without mutating store
    local added_cycle, cycle_err = store:add_batch({
      { id = "a", content = "Task A", dependencies = { "b" } },
      { id = "b", content = "Task B", dependencies = { "a" } },
    })

    local count_after_cycle = #store:list()

    -- Reject missing dependency without mutating store
    local added_missing, missing_err = store:add_batch({
      { id = "a", content = "Task A", dependencies = { "does_not_exist" } },
    })

    local count_after_missing = #store:list()

    -- Positional aliases and priority ordering
    local batch, batch_err = store:add_batch({
      { content = "Setup base", priority = "low", category = "impl" },
      { content = "Medium work", priority = "medium", category = "impl", dependencies = { "1" } },
      { content = "Critical work", priority = "critical", category = "impl", dependencies = { "1" } },
    })

    -- Before task_1 completes, only task_1 is claimable
    local any_claimable_before = store:has_any_claimable()
    local claimable_for_alice = store:has_claimable_for("alice", "implementer", "impl")
    local claimable_for_other_cat = store:has_claimable_for("carol", "implementer", "other")
    local first_claim = store:claim_next("alice", "implementer", "impl")
    local blocked_claim = store:claim_next("bob", "implementer", "impl")
    local any_claimable_mid = store:has_any_claimable()

    -- Complete task_1, then bob should claim critical (task_3) before medium (task_2)
    store:complete("task_1", "done")
    local unresolved_before_finish = store:has_unresolved()
    local second_claim = store:claim_next("bob", "implementer", "impl")
    local third_claim = store:claim_next("alice", "implementer", "impl")
    store:complete("task_3", "done")
    store:complete("task_2", "done")
    local unresolved_after_finish = store:has_unresolved()

    return {
      added_cycle = added_cycle,
      cycle_err = cycle_err,
      count_after_cycle = count_after_cycle,
      added_missing = added_missing,
      missing_err = missing_err,
      count_after_missing = count_after_missing,
      batch_err = batch_err,
      batch_count = batch and #batch or 0,
      task2_deps = batch and batch[2].dependencies or {},
      task3_deps = batch and batch[3].dependencies or {},
      any_claimable_before = any_claimable_before,
      claimable_for_alice = claimable_for_alice,
      claimable_for_other_cat = claimable_for_other_cat,
      first_claim_id = first_claim and first_claim.id or nil,
      blocked_claim = blocked_claim,
      any_claimable_mid = any_claimable_mid,
      unresolved_before_finish = unresolved_before_finish,
      second_claim_id = second_claim and second_claim.id or nil,
      third_claim_id = third_claim and third_claim.id or nil,
      unresolved_after_finish = unresolved_after_finish,
    }
  ]])

  expect.equality(result.added_cycle == nil or result.added_cycle == vim.NIL, true)
  expect.equality(type(result.cycle_err), "string")
  expect.equality(result.count_after_cycle, 0)
  expect.equality(result.added_missing == nil or result.added_missing == vim.NIL, true)
  expect.equality(type(result.missing_err), "string")
  expect.equality(result.count_after_missing, 0)
  expect.equality(result.batch_err == nil or result.batch_err == vim.NIL, true)
  expect.equality(result.batch_count, 3)
  expect.equality(result.task2_deps, { "task_1" })
  expect.equality(result.task3_deps, { "task_1" })
  expect.equality(result.any_claimable_before, true)
  expect.equality(result.claimable_for_alice, true)
  expect.equality(result.claimable_for_other_cat, false)
  expect.equality(result.first_claim_id, "task_1")
  expect.equality(result.blocked_claim == nil or result.blocked_claim == vim.NIL, true)
  expect.equality(result.any_claimable_mid, false)
  expect.equality(result.unresolved_before_finish, true)
  expect.equality(result.second_claim_id, "task_3")
  expect.equality(result.third_claim_id, "task_2")
  expect.equality(result.unresolved_after_finish, false)
end

T["dag_and_events"]["tasks: detects broken dependency when upstream task is cancelled or blocked"] = function()
  local result = child.lua([[
    local tasks_mod = require("hive.team.tasks")
    local store = tasks_mod.TeamTaskStore.new()

    assert(store:add_batch({
      { id = "task_a", content = "Upstream A", category = "impl" },
      { id = "task_b", content = "Downstream B", category = "impl", dependencies = { "task_a" } },
      { id = "task_c", content = "Upstream C", category = "impl" },
      { id = "task_d", content = "Downstream D", category = "impl", dependencies = { "task_c" } },
    }))

    local initial_broken = store:has_broken_dependency(store:get("task_b"))

    -- Block task_a -> task_b has broken dependency and cannot be claimed
    store:block("task_a", "missing credential")
    local broken_after_block = store:has_broken_dependency(store:get("task_b"))

    -- Cancel task_c -> task_d has broken dependency and cannot be claimed
    store:update("task_c", { status = "cancelled" })
    local broken_after_cancel = store:has_broken_dependency(store:get("task_d"))

    local claim = store:claim_next("alice", "implementer", "impl")

    return {
      initial_broken = initial_broken,
      broken_after_block = broken_after_block,
      broken_after_cancel = broken_after_cancel,
      claim = claim,
      blocking_deps = store:get_blocking_deps(store:get("task_b")),
    }
  ]])

  expect.equality(result.initial_broken, false)
  expect.equality(result.broken_after_block, true)
  expect.equality(result.broken_after_cancel, true)
  expect.equality(result.claim == nil or result.claim == vim.NIL, true)
  expect.equality(result.blocking_deps, { "task_a" })
end

T["dag_and_events"]["state: advisory file locks enforce mutual exclusion, timeout expiry, and release_agent_locks"] = function()
  local result = child.lua([[
    local state_mod = require("hive.team.state")
    state_mod.TeamState.clear_all()

    local state = state_mod.TeamState.new({
      name = "locks",
      manager_bufnr = 1,
      manager_chat = { bufnr = 1 },
    })

    state:add_member({ name = "a", role = "implementer", system_prompt = "A" })
    state:add_member({ name = "b", role = "implementer", system_prompt = "B" })

    local ok_a1, err_a1 = state:acquire_lock("a", "foo.lua")
    local ok_b1, err_b1 = state:acquire_lock("b", "foo.lua")
    local ok_a2, err_a2 = state:acquire_lock("a", "foo.lua")
    local locked1, owner1 = state:is_locked("foo.lua")
    local count1 = state:lock_count()

    state:acquire_lock("a", "bar.lua")
    state:release_agent_locks("a")

    local locked_after_release = state:is_locked("foo.lua")
    local count_after_release = state:lock_count()

    -- Timeout expiry: acquire with 1ms timeout, wait 15ms, then b can take it
    local ok_short = state:acquire_lock("a", "baz.lua", 1)
    vim.wait(15)
    local ok_b_after_expiry, err_b_after_expiry = state:acquire_lock("b", "baz.lua")
    local locked_baz, owner_baz = state:is_locked("baz.lua")
    local wrong_release = state:release_lock("a", "baz.lua")
    local right_release = state:release_lock("b", "baz.lua")

    local live_impl_before = state:has_live_member_with_role("implementer")
    state:set_member_status("a", "stopped")
    state:set_member_status("b", "failed")
    local live_impl_after = state:has_live_member_with_role("implementer")

    state:increment_member_completed("a")
    local member_a = state:get_member("a")

    return {
      ok_a1 = ok_a1,
      err_a1 = err_a1,
      ok_b1 = ok_b1,
      err_b1 = err_b1,
      ok_a2 = ok_a2,
      err_a2 = err_a2,
      locked1 = locked1,
      owner1 = owner1,
      count1 = count1,
      locked_after_release = locked_after_release,
      count_after_release = count_after_release,
      ok_short = ok_short,
      ok_b_after_expiry = ok_b_after_expiry,
      err_b_after_expiry = err_b_after_expiry,
      locked_baz = locked_baz,
      owner_baz = owner_baz,
      wrong_release = wrong_release,
      right_release = right_release,
      live_impl_before = live_impl_before,
      live_impl_after = live_impl_after,
      tasks_completed = member_a.tasks_completed,
      category = member_a.category,
    }
  ]])

  expect.equality(result.ok_a1, true)
  expect.equality(result.err_a1 == nil or result.err_a1 == vim.NIL, true)
  expect.equality(result.ok_b1, false)
  expect.equality(type(result.err_b1), "string")
  expect.equality(result.ok_a2, true)
  expect.equality(result.err_a2 == nil or result.err_a2 == vim.NIL, true)
  expect.equality(result.locked1, true)
  expect.equality(result.owner1, "a")
  expect.equality(result.count1, 1)
  expect.equality(result.locked_after_release, false)
  expect.equality(result.count_after_release, 0)
  expect.equality(result.ok_short, true)
  expect.equality(result.ok_b_after_expiry, true)
  expect.equality(result.err_b_after_expiry == nil or result.err_b_after_expiry == vim.NIL, true)
  expect.equality(result.locked_baz, true)
  expect.equality(result.owner_baz, "b")
  expect.equality(result.wrong_release, false)
  expect.equality(result.right_release, true)
  expect.equality(result.live_impl_before, true)
  expect.equality(result.live_impl_after, false)
  expect.equality(result.tasks_completed, 1)
  expect.equality(result.category, "implementer")
end

T["dag_and_events"]["messages: peer-to-peer delivery and broadcast excludes sender"] = function()
  local result = child.lua([[
    local messages_mod = require("hive.team.messages")
    local mailbox = messages_mod.TeamMailbox.new()

    mailbox:send({ from = "a", to = "b", type = "peer", content = "hi" })

    local unread_a_after_peer = mailbox:count_unread("a")
    local unread_b_after_peer = mailbox:count_unread("b")
    local unread_leader_after_peer = mailbox:count_unread("leader")

    local b_peer_msgs = mailbox:read("b")

    mailbox:send({ from = "a", to = "*", content = "all" })

    local unread_a_after_bcast = mailbox:count_unread("a")
    local unread_b_after_bcast = mailbox:count_unread("b")
    local a_msgs = mailbox:read("a")
    local b_bcast_msgs = mailbox:read("b")

    return {
      unread_a_after_peer = unread_a_after_peer,
      unread_b_after_peer = unread_b_after_peer,
      unread_leader_after_peer = unread_leader_after_peer,
      b_peer_count = #b_peer_msgs,
      b_peer_content = b_peer_msgs[1] and b_peer_msgs[1].content or nil,
      unread_a_after_bcast = unread_a_after_bcast,
      unread_b_after_bcast = unread_b_after_bcast,
      a_msg_count = #a_msgs,
      b_bcast_count = #b_bcast_msgs,
      b_bcast_content = b_bcast_msgs[1] and b_bcast_msgs[1].content or nil,
    }
  ]])

  expect.equality(result.unread_a_after_peer, 0)
  expect.equality(result.unread_b_after_peer, 1)
  expect.equality(result.unread_leader_after_peer, 0)
  expect.equality(result.b_peer_count, 1)
  expect.equality(result.b_peer_content, "hi")
  expect.equality(result.unread_a_after_bcast, 0)
  expect.equality(result.unread_b_after_bcast, 1)
  expect.equality(result.a_msg_count, 0)
  expect.equality(result.b_bcast_count, 1)
  expect.equality(result.b_bcast_content, "all")
end

T["dag_and_events"]["hooks: auto_validation fires only when live validator exists and no explicit downstream validation task exists"] = function()
  local result = child.lua([[
    local state_mod = require("hive.team.state")
    local tasks_mod = require("hive.team.tasks")
    local hooks_mod = require("hive.team.hooks")
    state_mod.TeamState.clear_all()

    local function make_mock_team(with_validator)
      local state = state_mod.TeamState.new({
        name = "hooks-test",
        manager_bufnr = 1,
        manager_chat = { bufnr = 1 },
      })
      state:add_member({ name = "builder", role = "implementer", system_prompt = "Build" })
      if with_validator then
        state:add_member({ name = "val", role = "validator", system_prompt = "Validate" })
      end

      local tasks = tasks_mod.TeamTaskStore.new()
      local created_tasks = {}
      local leader_events = {}

      local team = {
        state = state,
        tasks = tasks,
        has_live_member_with_role = function(self, role)
          return self.state:has_live_member_with_role(role)
        end,
        send_leader_event = function(_self, evt)
          table.insert(leader_events, evt)
        end,
        create_task = function(self, args)
          local t = assert(self.tasks:add(args))
          table.insert(created_tasks, t)
          return t
        end,
        created_tasks = created_tasks,
        leader_events = leader_events,
      }
      return team
    end

    local hooks = hooks_mod.TeamHooks.new()

    -- Case 1: No live validator -> 0 validation tasks created
    local team1 = make_mock_team(false)
    local t1 = assert(team1.tasks:add({ id = "task_1", content = "Build feature" }))
    hooks:run(team1, "TaskCompleted", {
      member = team1.state.members.builder,
      task = t1,
      result = "done",
    })

    -- Case 2: Live validator + explicit downstream validation task depending on task_1 -> 0 duplicate tasks
    local team2 = make_mock_team(true)
    local t2_impl = assert(team2.tasks:add({ id = "task_1", content = "Build feature" }))
    assert(team2.tasks:add({
      id = "task_2",
      content = "Explicit review",
      kind = "validation",
      target_role = "validator",
      dependencies = { "task_1" },
    }))
    hooks:run(team2, "TaskCompleted", {
      member = team2.state.members.builder,
      task = t2_impl,
      result = "done",
    })

    -- Case 3: Live validator + no downstream validation -> 1 validation task created
    local team3 = make_mock_team(true)
    local t3 = assert(team3.tasks:add({ id = "task_1", content = "Build feature" }))
    hooks:run(team3, "TaskCompleted", {
      member = team3.state.members.builder,
      task = t3,
      result = "done",
    })

    return {
      case1_created = #team1.created_tasks,
      case2_created = #team2.created_tasks,
      case3_created = #team3.created_tasks,
      case3_kind = team3.created_tasks[1] and team3.created_tasks[1].kind or nil,
      case3_source = team3.created_tasks[1] and team3.created_tasks[1].source_task_id or nil,
    }
  ]])

  expect.equality(result.case1_created, 0)
  expect.equality(result.case2_created, 0)
  expect.equality(result.case3_created, 1)
  expect.equality(result.case3_kind, "validation")
  expect.equality(result.case3_source, "task_1")
end

local function setup_runtime_harness_lua()
  return [[
    package.loaded["hive.team.runtime"] = nil
    package.loaded["hive.team.worker"] = nil
    package.loaded["hive.team.init"] = nil
    package.loaded["hive.team.events"] = nil
    package.loaded["hive.team.state"] = nil
    package.loaded["hive.team.tasks"] = nil
    package.loaded["hive.team.messages"] = nil
    package.loaded["hive.team.hooks"] = nil
    package.loaded["hive.tools.team"] = nil
    package.loaded["hive.tools.init"] = nil
    package.loaded["hive.builder.blueprints"] = nil
    package.loaded["hive.builder.skills"] = nil
    package.loaded["hive.builder.catalog"] = nil
    package.loaded["hive.tools.subagent.status_board"] = nil
    package.loaded["hive.tools.subagent.lifecycle"] = nil
    package.loaded["hive.tools.subagent.approval"] = nil
    package.loaded["hive.agents.hierarchy"] = nil
    package.loaded["hive.agents.chat_config"] = nil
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
            ask_questions = { description = "Ask questions" },
            mcp__pg = { description = "Query postgres", opts = { _mcp_info = { server = "pg" } } },
            groups = {
              agent = {
                description = "Built-in agent group",
                tools = { "read_file", "edit_file", "ask_questions" },
              },
              mcp_pg = {
                description = "MCP server pg",
                tools = { "mcp__pg" },
              },
            },
            opts = {
              system_prompt = { enabled = false },
            },
          },
        },
      },
    }

    _G.deliveries = {}
    package.loaded["hive.tools.subagent.delivery"] = {
      request_delivery = function(chat, id, result, is_error, opts)
        table.insert(_G.deliveries, {
          chat = chat,
          id = id,
          result = result,
          is_error = is_error,
          opts = opts,
        })
      end,
    }

    _G.notifications = {}
    package.loaded["hive.notify_controller"] = {
      instance = function()
        return {
          notify = function(_self, status, msg)
            table.insert(_G.notifications, { status = status, message = msg })
          end,
        }
      end,
    }

    package.loaded["hive.agents.navigation"] = {
      refresh_winbar = function() end,
      setup_winbar = function() end,
    }

    _G.approval_spawns = {}
    package.loaded["hive.tools.subagent.approval"] = {
      on_child_spawned = function(parent_chat, child_bufnr)
        table.insert(_G.approval_spawns, {
          parent_bufnr = parent_chat and parent_chat.bufnr or nil,
          child_bufnr = child_bufnr,
        })
      end,
    }

    function _G.make_mock_chat(bufnr, opts)
      opts = opts or {}
      local chat = {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        adapter = opts.adapter or { name = "openai", schema = { model = { default = "gpt-5-mini" } } },
        settings = opts.settings or { model = "gpt-5-mini" },
        messages = {},
        context_items = {},
        submits = 0,
        stopped = false,
        tool_outputs = {},
        tools = {
          tools_config = opts.tools_config or require("codecompanion.config").interactions.chat.tools,
          refresh = function(self)
            return self
          end,
        },
      }
      chat.tool_registry = {
        in_use = {},
        groups = {},
        schemas = {},
        added_single = {},
        added_groups = {},
        add_single_tool = function(self, name, add_opts)
          add_opts = add_opts or {}
          if self.in_use[name] then return nil end
          self.in_use[name] = true
          self.added_single[name] = {
            visible = add_opts.visible,
            config = add_opts.config,
          }
          local cfg = add_opts.config
          if type(cfg) == "table" and type(cfg.callback) == "function" then
            local ok_cb, resolved = pcall(cfg.callback)
            if ok_cb and type(resolved) == "table" and resolved.schema then
              self.schemas["<tool>" .. name .. "</tool>"] = resolved.schema
            end
          end
          return self
        end,
        add_group = function(self, group_name, group_opts)
          local tc = (group_opts and group_opts.config) or require("codecompanion.config").interactions.chat.tools
          local g = tc.groups and tc.groups[group_name]
          if not g then return nil end
          self.added_groups[group_name] = true
          self.groups[group_name] = vim.deepcopy(g.tools or {})
          for _, m in ipairs(g.tools or {}) do
            self.in_use[m] = true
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

    _G.spawn_calls = {}
    local real_lifecycle = require("hive.tools.subagent.lifecycle")
    real_lifecycle.create_child_chat = function(args)
      table.insert(_G.spawn_calls, vim.deepcopy(args))
      local bufnr = vim.api.nvim_create_buf(false, true)
      local spec = args.model_spec_override
      local adapter_name = (spec and spec.adapter) or "openai"
      local model_name = (spec and spec.model) or "gpt-5-mini"
      local settings = { model = model_name }
      if spec and spec.reasoning_effort then settings["reasoning.effort"] = spec.reasoning_effort end
      return _G.make_mock_chat(bufnr, {
        adapter = { name = adapter_name, schema = { model = { default = model_name } } },
        settings = settings,
      })
    end
    real_lifecycle.hide_child_restore_parent = function() end

    package.loaded["hive.tools.subagent"] = {
      utils = require("hive.tools.subagent.utils"),
      lifecycle = real_lifecycle,
      status = require("hive.tools.subagent.status"),
      status_board = require("hive.tools.subagent.status_board"),
      approval = require("hive.tools.subagent.approval"),
    }

    local hive_config = require("hive.config")
    hive_config.setup({
      tools = {
        team_coalesce_ms = 20,
        interrupt_grace_ms = 50,
        grace_rearm_debounce_ms = 0,
      },
    })
  ]]
end

T["dag_and_events"]["lazy waiting startup: worker with blocked DAG task makes 0 submits until upstream complete_task wakes it immediately"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local team_tool = require("hive.tools.team")
    local worker = require("hive.team.worker")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)

    local create_res = team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "dag-team",
      members = {
        { name = "dev", preset = "implementer" },
        { name = "qa", preset = "tester" },
      },
      tasks = {
        { id = "task_1", owner = "dev", content = "Implement feature" },
        { id = "task_2", owner = "qa", content = "Test feature", dependencies = { "task_1" } },
      },
    }, {})

    local team = runtime_mod.TeamRuntime.get_active(manager_bufnr)
    local dev = team.teammates.dev
    local qa = team.teammates.qa

    local before = {
      create_status = create_res.status,
      dev_submits = dev.chat.submits,
      dev_status = dev.status,
      qa_submits = qa.chat.submits,
      qa_status = qa.status,
    }

    local complete_tool = worker.get("complete_task")
    local complete_res = complete_tool.cmds[1]({
      chat = dev.chat,
    }, {
      result = "Implemented feature cleanly",
    }, {})

    local after = {
      complete_status = complete_res.status,
      task1_status = team.tasks:get("task_1").status,
      task2_status = team.tasks:get("task_2").status,
      qa_submits = qa.chat.submits,
      qa_status = qa.status,
      qa_last_msg = qa.chat.messages[#qa.chat.messages] and qa.chat.messages[#qa.chat.messages].content or "",
    }

    team:shutdown("done")
    return { before = before, after = after }
  ]])

  expect.equality(result.before.create_status, "success")
  expect.equality(result.before.dev_submits, 1)
  expect.equality(result.before.dev_status, "running")
  expect.equality(result.before.qa_submits, 0)
  expect.equality(result.before.qa_status, "waiting")
  expect.equality(result.after.complete_status, "success")
  expect.equality(result.after.task1_status, "completed")
  expect.equality(result.after.task2_status, "in_progress")
  expect.equality(result.after.qa_submits, 1)
  expect.equality(result.after.qa_status, "running")
  expect.equality(result.after.qa_last_msg:find("task_2", 1, true) ~= nil, true)
end

T["dag_and_events"]["peer send_message wakes idle peer immediately; wake_count does not trigger stall_resubmit failure"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local worker = require("hive.team.worker")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "wake-team",
      manager_chat = manager_chat,
      coalesce_ms = 20,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_member({ name = "qa", preset = "tester" }))

    local dev = team.teammates.dev
    local qa = team.teammates.qa
    local send_tool = worker.get("send_message")
    local complete_tool = worker.get("complete_task")

    -- Initial task to make dev running and qa idle
    assert(team:add_tasks({ { id = "t0", owner = "dev", content = "Init" } }))
    qa.status = "idle"
    team.state:set_member_status("qa", "idle")

    -- Wake qa 5 times via alternating peer messages and tasks
    for i = 1, 5 do
      if i % 2 == 1 then
        local msg_res = send_tool.cmds[1]({ chat = dev.chat }, {
          to = "qa",
          content = "Peer check #" .. i,
          type = "update",
        }, {})
        assert(msg_res.status == "success")
      else
        assert(team:add_tasks({ { owner = "qa", content = "Follow-up task #" .. i } }))
        assert(complete_tool.cmds[1]({ chat = qa.chat }, { result = "ok " .. i }, {}).status == "success")
      end
      assert(qa.status == "running")
      -- A real turn ends with at least one tool call (T-12 tool_started);
      -- the stale-ChatDone gate (no tool since wake => ignore) needs it.
      vim.api.nvim_exec_autocmds("User", {
        pattern = "CodeCompanionToolStarted",
        data = { bufnr = qa.bufnr, tool = "send_message" },
      })
      vim.api.nvim_exec_autocmds("User", {
        pattern = "CodeCompanionChatDone",
        data = { bufnr = qa.bufnr },
      })
      assert(qa.status == "idle")
    end

    local qa_wake_count = qa.wake_count
    local qa_submits = qa.chat.submits
    local qa_stall_count = qa.stall_resubmit_count
    local qa_status = qa.status

    -- Duplicate CodeCompanionChatDone within CHATDONE_DEDUP_MS on stalled dev is ignored
    -- A real turn ends with at least one tool call (stale-ChatDone gate).
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolStarted",
      data = { bufnr = dev.bufnr, tool = "claim_task" },
    })
    local submits_before_dup = dev.chat.submits
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = dev.bufnr },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = dev.bufnr },
    })
    local submits_after_dup = dev.chat.submits
    local dev_stall_count = dev.stall_resubmit_count

    team:shutdown("done")
    return {
      qa_wake_count = qa_wake_count,
      qa_submits = qa_submits,
      qa_stall_count = qa_stall_count,
      qa_status = qa_status,
      submits_before_dup = submits_before_dup,
      submits_after_dup = submits_after_dup,
      dev_stall_count = dev_stall_count,
    }
  ]])

  expect.equality(result.qa_wake_count, 5)
  expect.equality(result.qa_submits, 5)
  expect.equality(result.qa_stall_count, 0)
  expect.equality(result.qa_status, "idle")
  expect.equality(result.submits_after_dup - result.submits_before_dup, 1)
  expect.equality(result.dev_stall_count, 1)
end

T["dag_and_events"]["single-worker failure isolates fault, releases locks, checks broken-DAG deadlock, and keeps healthy peers alive"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local worker = require("hive.team.worker")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "fault-team",
      manager_chat = manager_chat,
      coalesce_ms = 20,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_member({ name = "qa", preset = "tester" }))
    assert(team:add_tasks({
      { id = "task_1", owner = "dev", content = "Write module" },
      { id = "task_2", owner = "qa", content = "Test module", dependencies = { "task_1" } },
    }))

    local dev = team.teammates.dev
    local qa = team.teammates.qa
    local lock_tool = worker.get("lock_file")
    assert(lock_tool.cmds[1]({ chat = dev.chat }, { path = "a.lua" }, {}).status == "success")

    dev.chat.status = "error"
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = dev.bufnr },
    })

    vim.wait(100, function() return #_G.deliveries >= 1 end)
    vim.wait(30)

    local locked_after = team.state:is_locked("a.lua")
    local delivery_text = _G.deliveries[1] and _G.deliveries[1].result or ""

    local out = {
      dev_status = dev.status,
      qa_status = qa.status,
      team_status = team.state.status,
      locked_after = locked_after,
      task1_status = team.tasks:get("task_1").status,
      delivery_count = #_G.deliveries,
      has_member_failed = delivery_text:find("member_failed", 1, true) ~= nil,
      has_deadlock = delivery_text:find("deadlock", 1, true) ~= nil,
    }

    team:shutdown("done")
    return out
  ]])

  expect.equality(result.dev_status, "failed")
  expect.equality(result.qa_status, "waiting")
  expect.equality(result.team_status, "active")
  expect.equality(result.locked_after, false)
  expect.equality(result.task1_status, "blocked")
  expect.equality(result.delivery_count, 1)
  expect.equality(result.has_member_failed, true)
  expect.equality(result.has_deadlock, true)
end

T["dag_and_events"]["user stop enters paused with interrupt_grace_ms, blocks send_message auto-wake, re-arms on InsertEnter, notifies on expiry, and resumes on manual submit"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "pause-team",
      manager_chat = manager_chat,
      coalesce_ms = 20,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_tasks({ { id = "task_1", owner = "dev", content = "Work" } }))
    local dev = team.teammates.dev

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatStopped",
      data = { bufnr = dev.bufnr },
    })

    local status_after_stop = dev.status
    local in_grace_after_stop = dev.in_grace
    local team_status_after_stop = team.state.status
    local submits_before_msg = dev.chat.submits

    team:send_message({ to = "dev", content = "note" })
    local submits_after_msg = dev.chat.submits
    local unread_while_paused = team.mailbox:count_unread("dev")
    local deliveries_while_in_grace = #_G.deliveries

    local deadline1 = dev.grace_deadline
    vim.wait(15)
    vim.api.nvim_exec_autocmds("InsertEnter", { buffer = dev.bufnr })
    local deadline2 = dev.grace_deadline

    vim.wait(150, function() return #_G.deliveries >= 1 end)
    vim.wait(30)

    local status_after_expiry = dev.status
    local in_grace_after_expiry = dev.in_grace
    local delivery_count = #_G.deliveries
    local delivery_text = _G.deliveries[1] and _G.deliveries[1].result or ""

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionRequestStarted",
      data = { bufnr = dev.bufnr },
    })
    local status_after_resume = dev.status

    team:shutdown("done")
    return {
      status_after_stop = status_after_stop,
      in_grace_after_stop = in_grace_after_stop,
      team_status_after_stop = team_status_after_stop,
      submits_before_msg = submits_before_msg,
      submits_after_msg = submits_after_msg,
      unread_while_paused = unread_while_paused,
      deliveries_while_in_grace = deliveries_while_in_grace,
      rearmed = deadline2 > deadline1,
      status_after_expiry = status_after_expiry,
      in_grace_after_expiry = in_grace_after_expiry,
      delivery_count = delivery_count,
      has_member_paused = delivery_text:find("member_paused", 1, true) ~= nil,
      status_after_resume = status_after_resume,
    }
  ]])

  expect.equality(result.status_after_stop, "paused")
  expect.equality(result.in_grace_after_stop, true)
  expect.equality(result.team_status_after_stop, "active")
  expect.equality(result.submits_before_msg, 1)
  expect.equality(result.submits_after_msg, 1)
  expect.equality(result.unread_while_paused, 1)
  expect.equality(result.deliveries_while_in_grace, 0)
  expect.equality(result.rearmed, true)
  expect.equality(result.status_after_expiry, "paused")
  expect.equality(result.in_grace_after_expiry, false)
  expect.equality(result.delivery_count, 1)
  expect.equality(result.has_member_paused, true)
  expect.equality(result.status_after_resume, "running")
end

T["dag_and_events"]["team tool rejects caller-supplied tools on both preset and blueprint_id, spawns immutable approved blueprint with visible=true tools and agentskills"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    package.preload["codecompanion.skills"] = function()
      error("FORBIDDEN codecompanion.skills")
    end
    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function()
        return {
          tdd = {
            name = function() return "tdd" end,
            description = function() return "Test-driven development" end,
            read_content = function() return "Always write failing test first." end,
            opts = { scripts_require_approval = false },
          },
        }
      end,
    }

    local runtime_mod = require("hive.team.runtime")
    local blueprints = require("hive.builder.blueprints")
    local catalog = require("hive.builder.catalog")
    local team_tool = require("hive.tools.team")
    runtime_mod.TeamRuntime.clear_all()
    blueprints.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)

    -- 1. Reject tools on preset
    local bad_preset = team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "sec-1",
      members = {
        { name = "x", preset = "implementer", tools = { "mcp__pg" } },
      },
    }, {})

    -- 2. Enqueue & approve blueprint
    local snap = catalog.build_snapshot(manager_chat)
    local batch = assert(blueprints.enqueue_batch(manager_chat, {
      {
        name = "pg_dev",
        base_preset = "implementer",
        role = "pg_engineer",
        tools = { "read_file", "mcp__pg" },
        skills = { "tdd" },
        system_prompt = "Handle PostgreSQL migrations",
        model_spec = { adapter = "anthropic", model = "claude-sonnet-4", reasoning_effort = "high" },
      },
    }, snap))
    local frozen = assert(blueprints.approve(manager_bufnr, batch.pending_ids[1]))
    -- Simulate frozen blueprint containing a group that holds an excluded tool (defense in depth)
    blueprints._stores[manager_bufnr].approved[frozen.id].tools = { "read_file", "mcp__pg", "agent" }

    -- 3. Reject tools on blueprint_id
    local bad_bp = team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "sec-2",
      members = {
        { name = "x", blueprint_id = frozen.id, tools = { "run_command" } },
      },
    }, {})

    -- 4. Valid blueprint_id spawn
    local ok_bp = team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "bp-team",
      members = {
        { name = "x", blueprint_id = frozen.id },
      },
    }, {})

    local team = runtime_mod.TeamRuntime.get_active(manager_bufnr)
    local member_rt = team.teammates.x
    local reg = member_rt.chat.tool_registry

    local has_skill_ctx = false
    for _, item in ipairs(member_rt.chat.context_items) do
      if item.id == "<editor_context>skill:tdd</editor_context>" then
        has_skill_ctx = true
        break
      end
    end

    local has_skill_msg = false
    for _, msg in ipairs(member_rt.chat.messages) do
      if type(msg.content) == "string" and msg.content:find('<agent-skill name="tdd">', 1, true) then
        has_skill_msg = true
        break
      end
    end

    local all_worker_visible = true
    for _, wname in ipairs(runtime_mod.TEAM_WORKER_TOOLS) do
      if not reg.in_use[wname] or not reg.added_single[wname] or reg.added_single[wname].visible ~= true then
        all_worker_visible = false
        break
      end
    end

    local last_spawn = _G.spawn_calls[#_G.spawn_calls]
    local out = {
      bad_preset_status = bad_preset.status,
      bad_bp_status = bad_bp.status,
      ok_bp_status = ok_bp.status,
      has_read_file = reg.in_use.read_file == true,
      read_file_visible = reg.added_single.read_file and reg.added_single.read_file.visible or false,
      has_mcp_pg = reg.in_use.mcp__pg == true,
      mcp_pg_visible = reg.added_single.mcp__pg and reg.added_single.mcp__pg.visible or false,
      has_edit_from_filtered_agent = reg.in_use.edit_file == true,
      edit_visible = reg.added_single.edit_file and reg.added_single.edit_file.visible or false,
      agent_group_added_blindly = reg.added_groups.agent == true,
      has_ask_questions = reg.in_use.ask_questions == true,
      has_run_command = reg.in_use.run_command == true,
      all_worker_visible = all_worker_visible,
      has_skill_ctx = has_skill_ctx,
      has_skill_msg = has_skill_msg,
      spawn_agent_name = last_spawn and last_spawn.agent_name or nil,
      spawn_model_spec = last_spawn and last_spawn.model_spec_override or nil,
      approval_count = #_G.approval_spawns,
    }

    team:shutdown("done")
    blueprints.clear_all()
    return out
  ]])

  expect.equality(result.bad_preset_status, "error")
  expect.equality(result.bad_bp_status, "error")
  expect.equality(result.ok_bp_status, "success")
  expect.equality(result.has_read_file, true)
  expect.equality(result.read_file_visible, true)
  expect.equality(result.has_mcp_pg, true)
  expect.equality(result.mcp_pg_visible, true)
  expect.equality(result.has_edit_from_filtered_agent, true)
  expect.equality(result.edit_visible, true)
  expect.equality(result.agent_group_added_blindly, false)
  expect.equality(result.has_ask_questions, false)
  expect.equality(result.has_run_command, false)
  expect.equality(result.all_worker_visible, true)
  expect.equality(result.has_skill_ctx, true)
  expect.equality(result.has_skill_msg, true)
  expect.equality(result.spawn_agent_name, "implementer")
  expect.equality(result.spawn_model_spec, {
    adapter = "anthropic",
    model = "claude-sonnet-4",
    reasoning_effort = "high",
  })
  expect.equality(result.approval_count, 1)
end

T["dag_and_events"]["team.build_schema({}) omits empty enum and registers status_board provider"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local team_tool = require("hive.tools.team")
    local status_board = require("hive.tools.subagent.status_board")
    runtime_mod.TeamRuntime.clear_all()

    local schema = team_tool.build_schema({})
    local props = schema["function"].parameters.properties
    local members_preset = props.members.items.properties.preset
    local member_preset = props.member.properties.preset

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "board-team",
      manager_chat = manager_chat,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_member({ name = "qa", preset = "tester" }))
    assert(team:add_tasks({
      { id = "task_1", owner = "dev", content = "Code" },
      { id = "task_2", owner = "qa", content = "Verify", dependencies = { "task_1" } },
    }))

    local board = status_board._boards[manager_bufnr]
    local provider_key = "team:" .. team.state.id
    local provider = nil
    if board then
      for i, k in ipairs(board.keys) do
        if k == provider_key then
          provider = board.providers[i]
          break
        end
      end
    end

    local lines = provider and provider.build_lines("⠋") or {}
    local rendered = table.concat(lines, "\n")

    team:shutdown("done")
    local board_after = status_board._boards[manager_bufnr]

    return {
      members_preset_has_enum = members_preset.enum ~= nil,
      member_preset_has_enum = member_preset.enum ~= nil,
      provider_registered = provider ~= nil,
      rendered = rendered,
      board_cleaned = board_after == nil,
    }
  ]])

  expect.equality(result.members_preset_has_enum, false)
  expect.equality(result.member_preset_has_enum, false)
  expect.equality(result.provider_registered, true)
  expect.equality(result.rendered:find("waiting", 1, true) ~= nil, true)
  expect.equality(result.rendered:find("working", 1, true) ~= nil, true)
  expect.equality(result.rendered:find("task_1", 1, true) ~= nil, true)
  expect.equality(result.rendered:find("openai/gpt-5-mini", 1, true) ~= nil, true)
  expect.equality(result.board_cleaned, true)
end

T["dag_and_events"]["chat.tools:refresh() and Chat:submit() preserve per-chat worker and custom tools_config overrides"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local cc_tools = require("codecompanion.config").interactions.chat.tools
    -- Simulate Task 7 pre-Task-8 state: global cc_config has legacy swarm bindings for worker tools,
    -- omits block_task/send_message, and does not list custom/MCP tools added per chat.
    cc_tools.claim_task = { tag = "legacy_swarm_claim", description = "Swarm claim" }
    cc_tools.complete_task = { tag = "legacy_swarm_complete", description = "Swarm complete" }
    cc_tools.release_task = { tag = "legacy_swarm_release", description = "Swarm release" }
    cc_tools.lock_file = { tag = "legacy_swarm_lock", description = "Swarm lock" }
    cc_tools.unlock_file = { tag = "legacy_swarm_unlock", description = "Swarm unlock" }
    cc_tools.mcp__pg = nil

    package.loaded["hive.tools"] = {
      get = function(name)
        if name == "my_custom_hive_tool" then
          return {
            name = "my_custom_hive_tool",
            schema = { ["function"] = { name = "my_custom_hive_tool", description = "Custom Hive tool" } },
          }
        end
        return nil
      end,
    }

    -- Simulate real CodeCompanion v20.4.0 Chat:submit() -> Tools:refresh() replacing tools_config wholesale.
    local base_make_chat = _G.make_mock_chat
    _G.make_mock_chat = function(bufnr, opts)
      local c = base_make_chat(bufnr, opts)
      c.tools = {
        tools_config = vim.deepcopy(cc_tools),
        refresh = function(tools_self)
          tools_self.tools_config = vim.deepcopy(cc_tools)
          return tools_self
        end,
      }
      local orig_submit = c.submit
      c.submit = function(chat_self, submit_opts)
        chat_self.tools:refresh({ adapter = chat_self.adapter })
        return orig_submit(chat_self, submit_opts)
      end
      return c
    end

    local runtime_mod = require("hive.team.runtime")
    local blueprints = require("hive.builder.blueprints")
    local catalog = require("hive.builder.catalog")
    local team_tool = require("hive.tools.team")
    runtime_mod.TeamRuntime.clear_all()
    blueprints.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_tools_cfg = vim.deepcopy(cc_tools)
    manager_tools_cfg.mcp__pg = { tag = "mcp_pg_cfg", description = "Query postgres", opts = { _mcp_info = { server = "pg" } } }
    local manager_chat = base_make_chat(manager_bufnr, { tools_config = manager_tools_cfg })
    manager_chat.tools.refresh = function(tools_self)
      return tools_self
    end

    local snap = catalog.build_snapshot(manager_chat)
    local batch = assert(blueprints.enqueue_batch(manager_chat, {
      {
        name = "custom_dev",
        base_preset = "implementer",
        role = "implementer",
        tools = { "read_file", "mcp__pg" },
        system_prompt = "Build with custom tools",
      },
    }, snap))
    local frozen = assert(blueprints.approve(manager_bufnr, batch.pending_ids[1]))
    -- Inject a hive.tools-backed custom tool into frozen approved blueprint tools
    blueprints._stores[manager_bufnr].approved[frozen.id].tools = { "read_file", "my_custom_hive_tool", "mcp__pg" }

    assert(team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "refresh-team",
      members = {
        { name = "dev", blueprint_id = frozen.id },
      },
      tasks = {
        { id = "task_1", owner = "dev", content = "Run tools after submit" },
      },
    }, {}).status == "success")

    local team = runtime_mod.TeamRuntime.get_active(manager_bufnr)
    local dev = team.teammates.dev
    local tc_after_submit = dev.chat.tools.tools_config

    -- Explicit extra refresh should also retain overrides
    dev.chat.tools:refresh({ adapter = dev.chat.adapter })
    local tc_after_refresh = dev.chat.tools.tools_config

    -- Also simulate CodeCompanionChatModel wiping tools_config with global config
    dev.chat.tools.tools_config = vim.deepcopy(cc_tools)
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatModel",
      data = { bufnr = dev.bufnr, adapter = dev.chat.adapter },
    })
    local tc_after_model = dev.chat.tools.tools_config

    local function inspect_tc(tc)
      local claim_resolved = tc.claim_task and tc.claim_task.callback and tc.claim_task.callback() or nil
      local complete_resolved = tc.complete_task and tc.complete_task.callback and tc.complete_task.callback() or nil
      local block_resolved = tc.block_task and tc.block_task.callback and tc.block_task.callback() or nil
      local send_resolved = tc.send_message and tc.send_message.callback and tc.send_message.callback() or nil
      local custom_resolved = tc.my_custom_hive_tool and tc.my_custom_hive_tool.callback and tc.my_custom_hive_tool.callback() or nil
      return {
        claim_is_worker = tc.claim_task ~= nil and tc.claim_task.tag == nil and claim_resolved ~= nil and claim_resolved.name == "claim_task",
        complete_is_worker = tc.complete_task ~= nil and tc.complete_task.tag == nil and complete_resolved ~= nil and complete_resolved.name == "complete_task",
        has_block_task = block_resolved ~= nil and block_resolved.name == "block_task",
        has_send_message = send_resolved ~= nil and send_resolved.name == "send_message",
        has_custom_hive_tool = custom_resolved ~= nil and custom_resolved.name == "my_custom_hive_tool",
        has_mcp_pg = tc.mcp__pg ~= nil and tc.mcp__pg.tag == "mcp_pg_cfg",
        has_read_file = tc.read_file ~= nil,
      }
    end

    local out = {
      submits = dev.chat.submits,
      after_submit = inspect_tc(tc_after_submit),
      after_refresh = inspect_tc(tc_after_refresh),
      after_model = inspect_tc(tc_after_model),
    }

    team:shutdown("done")
    blueprints.clear_all()
    return out
  ]])

  expect.equality(result.submits, 1)
  for _, stage in ipairs({ "after_submit", "after_refresh", "after_model" }) do
    expect.equality(result[stage].claim_is_worker, true)
    expect.equality(result[stage].complete_is_worker, true)
    expect.equality(result[stage].has_block_task, true)
    expect.equality(result[stage].has_send_message, true)
    expect.equality(result[stage].has_custom_hive_tool, true)
    expect.equality(result[stage].has_mcp_pg, true)
    expect.equality(result[stage].has_read_file, true)
  end
end

T["dag_and_events"]["on_completed callback captures API errors before CodeCompanion resets chat.status to ''"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    -- Add CodeCompanion v20.4.0 callback & Chat:finish() semantics to mock chats
    local base_make_chat = _G.make_mock_chat
    _G.make_mock_chat = function(bufnr, opts)
      local c = base_make_chat(bufnr, opts)
      c.callbacks = {}
      c.add_callback = function(self, event, cb)
        self.callbacks[event] = self.callbacks[event] or {}
        if type(cb) == "function" then table.insert(self.callbacks[event], cb) end
        return self
      end
      c.remove_callback = function(self, event, cb)
        local list = self.callbacks[event]
        if not list then return self end
        for i = #list, 1, -1 do
          if list[i] == cb then table.remove(list, i) end
        end
        return self
      end
      c.finish_v20 = function(self, finish_status, err_msg)
        -- Exact CodeCompanion v20.4.0 order:
        -- 1. Capture pre-reset status -> 2. ready_for_input resets chat.status = "" -> 3. dispatch on_completed -> 4. fire ChatDone
        self.status = ""
        for _, cb in ipairs(self.callbacks.on_completed or {}) do
          cb(self, { status = finish_status, error = err_msg })
        end
        vim.api.nvim_exec_autocmds("User", {
          pattern = "CodeCompanionChatDone",
          data = { bufnr = self.bufnr },
        })
      end
      return c
    end

    local runtime_mod = require("hive.team.runtime")
    local worker = require("hive.team.worker")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "api-err-team",
      manager_chat = manager_chat,
      coalesce_ms = 20,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_member({ name = "qa", preset = "tester" }))
    assert(team:add_tasks({
      { id = "task_1", owner = "dev", content = "Implement feature" },
      { id = "task_2", owner = "qa", content = "Follow-up task" },
    }))

    local dev = team.teammates.dev
    local qa = team.teammates.qa
    local lock_tool = worker.get("lock_file")
    assert(lock_tool.cmds[1]({ chat = dev.chat }, { path = "err.lua" }, {}).status == "success")

    -- Simulate real Chat:finish(): chat.status is already "" when ChatDone fires, only on_completed saw status="error"
    dev.chat:finish_v20("error", "429 Rate Limit")

    -- fail() now defers fail_member one loop (teardown protocol): wait for the
    -- delivery AND the member status to settle before asserting.
    vim.wait(2000, function() return #_G.deliveries >= 1 and dev.status == "failed" end)
    vim.wait(30)

    -- Also verify qa Turn 1 success then Turn 2 error resets capture per turn and detects Turn 2 error
    assert(worker.get("complete_task").cmds[1]({ chat = qa.chat }, { result = "Turn 1 done" }, {}).status == "success")
    -- A real turn ends with at least one tool call (stale-ChatDone gate).
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolStarted",
      data = { bufnr = qa.bufnr, tool = "complete_task" },
    })
    qa.chat:finish_v20("success", nil)
    local qa_after_turn1 = qa.status

    assert(team:add_tasks({ { id = "task_3", owner = "qa", content = "Second wave" } }))
    qa.chat:finish_v20("error", "502 Bad Gateway")
    -- Same deferred-fail_member protocol as above.
    vim.wait(2000, function() return qa.status == "failed" end)

    local out = {
      dev_status = dev.status,
      dev_chat_status = dev.chat.status,
      task1_status = team.tasks:get("task_1").status,
      err_lock_still_held = team.state:is_locked("err.lua"),
      delivery_text = _G.deliveries[1] and _G.deliveries[1].result or "",
      qa_after_turn1 = qa_after_turn1,
      qa_after_turn2_err = qa.status,
      task3_status = team.tasks:get("task_3").status,
      team_status = team.state.status,
    }

    team:shutdown("done")
    return out
  ]])

  expect.equality(result.dev_status, "failed")
  expect.equality(result.dev_chat_status, "")
  expect.equality(result.task1_status, "blocked")
  expect.equality(result.err_lock_still_held, false)
  expect.equality(result.delivery_text:find("member_failed", 1, true) ~= nil, true)
  expect.equality(result.qa_after_turn1, "idle")
  expect.equality(result.qa_after_turn2_err, "failed")
  expect.equality(result.task3_status, "blocked")
  expect.equality(result.team_status, "active")
end

T["dag_and_events"]["custom presets with tools='inherit' or direct excluded single tools do not crash and strip excluded tools"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local activated_presets = {}
    local registry = require("hive.agents.registry")
    local runtime_mod = require("hive.team.runtime")
    local team_tool = require("hive.tools.team")
    local catalog = require("hive.builder.catalog")
    runtime_mod.TeamRuntime.clear_all()

    -- Spy hive.agents.activate so we prove raw activate is bypassed for both unsafe preset forms
    package.loaded["hive.agents"] = {
      activate = function(name, chat)
        table.insert(activated_presets, name)
        local def = registry.get(name)
        if def and type(def.tools) == "table" then
          for _, t in ipairs(def.tools) do
            chat.tool_registry.in_use[t] = true
          end
        end
        return true
      end,
      _save_original_opts = function() end,
      _apply_agent_opts = function() end,
    }

    registry.sync({
      custom_inherit = {
        name = "custom_inherit",
        description = "Custom inherit preset",
        type = "subagent",
        is_team = true,
        tools = "inherit",
        system_prompt = "Inherit safe parent tools",
      },
      custom_direct_excluded = {
        name = "custom_direct_excluded",
        description = "Custom direct excluded single tools preset",
        type = "subagent",
        is_team = true,
        tools = {
          "read_file",
          "team",
          "swarm",
          "build_agent",
          "propose_agents",
          "enter_plan_mode",
          "exit_plan_mode",
          "ask_questions",
        },
        system_prompt = "Safe single tools only",
      },
      team_worker = {
        name = "team_worker",
        description = "Default worker fallback",
        type = "subagent",
        is_team = true,
        tools = "inherit",
        system_prompt = "Fallback worker",
      },
    })

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    -- Parent chat uses read_file + mcp__pg + ALL excluded tools
    for _, t in ipairs({
      "read_file",
      "mcp__pg",
      "team",
      "swarm",
      "build_agent",
      "propose_agents",
      "enter_plan_mode",
      "exit_plan_mode",
      "ask_questions",
    }) do
      manager_chat.tool_registry.in_use[t] = true
    end

    local create_res = team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "safe-presets-team",
      members = {
        { name = "inh", preset = "custom_inherit" },
        { name = "dir", preset = "custom_direct_excluded" },
      },
    }, {})

    local team = runtime_mod.TeamRuntime.get_active(manager_bufnr)
    local inh_use = team and team.teammates.inh and team.teammates.inh.chat.tool_registry.in_use or {}
    local dir_use = team and team.teammates.dir and team.teammates.dir.chat.tool_registry.in_use or {}

    local forbidden_non_worker = {
      "team",
      "swarm",
      "build_agent",
      "propose_agents",
      "enter_plan_mode",
      "exit_plan_mode",
      "ask_questions",
    }

    local function count_excluded(in_use)
      local found = {}
      for _, ex_name in ipairs(forbidden_non_worker) do
        if in_use[ex_name] then table.insert(found, ex_name) end
      end
      return found
    end

    -- Also verify internal fallback to team_worker with tools = "inherit" does not crash
    local fallback_member, fallback_err = nil, nil
    if team then
      fallback_member, fallback_err = team:add_member({
        name = "fb",
        role = "implementer",
      })
    end
    local fb_use = team and team.teammates.fb and team.teammates.fb.chat.tool_registry.in_use or {}

    local out = {
      create_status = create_res.status,
      create_data = create_res.data,
      activated_presets = activated_presets,
      inh_has_read = inh_use.read_file == true,
      inh_has_mcp_pg = inh_use.mcp__pg == true,
      inh_has_claim = inh_use.claim_task == true,
      inh_excluded = count_excluded(inh_use),
      dir_has_read = dir_use.read_file == true,
      dir_has_claim = dir_use.claim_task == true,
      dir_excluded = count_excluded(dir_use),
      fb_ok = fallback_member ~= nil and fallback_err == nil,
      fb_has_read = fb_use.read_file == true,
      fb_excluded = count_excluded(fb_use),
    }

    if team then team:shutdown("done") end
    return out
  ]])

  expect.equality(result.create_status, "success")
  expect.equality(result.activated_presets, {})
  expect.equality(result.inh_has_read, true)
  expect.equality(result.inh_has_mcp_pg, true)
  expect.equality(result.inh_has_claim, true)
  expect.equality(result.inh_excluded, {})
  expect.equality(result.dir_has_read, true)
  expect.equality(result.dir_has_claim, true)
  expect.equality(result.dir_excluded, {})
  expect.equality(result.fb_ok, true)
  expect.equality(result.fb_has_read, true)
  expect.equality(result.fb_excluded, {})
end

T["dag_and_events"]["TeamRuntime:update_task rejects unknown/busy owner and releases advisory locks on reassignment"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local worker = require("hive.team.worker")
    runtime_mod.TeamRuntime.clear_all()

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    local team = runtime_mod.TeamRuntime.new({
      name = "reassign-team",
      manager_chat = manager_chat,
      coalesce_ms = 20,
    })

    assert(team:add_member({ name = "dev", preset = "implementer" }))
    assert(team:add_member({ name = "qa", preset = "tester" }))
    assert(team:add_tasks({
      { id = "task_1", owner = "dev", content = "Implement module" },
      { id = "task_2", owner = "qa", content = "Prepare harness" },
    }))

    local dev = team.teammates.dev
    local qa = team.teammates.qa
    local lock_tool = worker.get("lock_file")
    assert(lock_tool.cmds[1]({ chat = dev.chat }, { path = "shared.lua" }, {}).status == "success")
    assert(lock_tool.cmds[1]({ chat = qa.chat }, { path = "qa_only.lua" }, {}).status == "success")

    -- 1. Reject unknown owner without mutating task or releasing locks
    local res_unknown, err_unknown = team:update_task({ task_id = "task_1", owner = "ghost" })
    local shared_locked_after_unknown = team.state:is_locked("shared.lua")

    -- 2. Reject busy owner who already holds a different open task
    local res_busy, err_busy = team:update_task({ task_id = "task_1", owner = "qa" })
    local shared_locked_after_busy = team.state:is_locked("shared.lua")
    local qa_locked_after_busy = team.state:is_locked("qa_only.lua")

    -- 3. Complete qa's task_2 so qa is idle and free
    assert(worker.get("complete_task").cmds[1]({ chat = qa.chat }, { result = "Harness ready" }, {}).status == "success")
    -- A real turn ends with at least one tool call (stale-ChatDone gate).
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolStarted",
      data = { bufnr = qa.bufnr, tool = "complete_task" },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = qa.bufnr },
    })

    -- Reassign task_1 from dev -> qa: dev's advisory lock must be released and qa woken
    local qa_submits_before = qa.chat.submits
    local reassigned, reassign_err = team:update_task({ task_id = "task_1", owner = "qa" })
    local shared_locked_after_reassign = team.state:is_locked("shared.lua")
    local dev_current_after_reassign = team.state.members.dev.current_task_id
    local qa_current_after_reassign = team.state.members.qa.current_task_id
    local qa_submits_after = qa.chat.submits

    -- 4. Unassign (owner = "") while qa holds a lock must also release qa's lock
    assert(lock_tool.cmds[1]({ chat = qa.chat }, { path = "qa_new.lua" }, {}).status == "success")
    local unassigned, unassign_err = team:update_task({ task_id = "task_1", owner = "" })
    local qa_new_locked_after_unassign = team.state:is_locked("qa_new.lua")
    local qa_current_after_unassign = team.state.members.qa.current_task_id

    team:shutdown("done")
    return {
      res_unknown = res_unknown,
      err_unknown = err_unknown,
      shared_locked_after_unknown = shared_locked_after_unknown,
      res_busy = res_busy,
      err_busy = err_busy,
      shared_locked_after_busy = shared_locked_after_busy,
      qa_locked_after_busy = qa_locked_after_busy,
      reassign_err = reassign_err,
      reassigned_owner = reassigned and reassigned.owner or nil,
      shared_locked_after_reassign = shared_locked_after_reassign,
      dev_current_after_reassign = dev_current_after_reassign,
      qa_current_after_reassign = qa_current_after_reassign,
      qa_woken = qa_submits_after > qa_submits_before,
      unassign_err = unassign_err,
      unassigned_owner = unassigned and unassigned.owner or nil,
      qa_new_locked_after_unassign = qa_new_locked_after_unassign,
      qa_current_after_unassign = qa_current_after_unassign,
    }
  ]])

  expect.equality(result.res_unknown == nil or result.res_unknown == vim.NIL, true)
  expect.equality(result.err_unknown:find("Unknown teammate", 1, true) ~= nil, true)
  expect.equality(result.shared_locked_after_unknown, true)
  expect.equality(result.res_busy == nil or result.res_busy == vim.NIL, true)
  expect.equality(result.err_busy:find("already has an open task", 1, true) ~= nil, true)
  expect.equality(result.shared_locked_after_busy, true)
  expect.equality(result.qa_locked_after_busy, true)
  expect.equality(result.reassign_err == nil or result.reassign_err == vim.NIL, true)
  expect.equality(result.reassigned_owner, "qa")
  expect.equality(result.shared_locked_after_reassign, false)
  expect.equality(result.dev_current_after_reassign == nil or result.dev_current_after_reassign == vim.NIL, true)
  expect.equality(result.qa_current_after_reassign, "task_1")
  expect.equality(result.qa_woken, true)
  expect.equality(result.unassign_err == nil or result.unassign_err == vim.NIL, true)
  expect.equality(result.unassigned_owner == nil or result.unassigned_owner == vim.NIL, true)
  expect.equality(result.qa_new_locked_after_unassign, false)
  expect.equality(result.qa_current_after_unassign == nil or result.qa_current_after_unassign == vim.NIL, true)
end

T["dag_and_events"]["team(create, team_id=...) rejects second team in same chat and colliding team_id across chats"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local runtime_mod = require("hive.team.runtime")
    local team_tool = require("hive.tools.team")
    runtime_mod.TeamRuntime.clear_all()

    local bufnr1 = vim.api.nvim_create_buf(false, true)
    local chat1 = _G.make_mock_chat(bufnr1)
    local bufnr2 = vim.api.nvim_create_buf(false, true)
    local chat2 = _G.make_mock_chat(bufnr2)

    local first_res = team_tool.cmds[1]({ chat = chat1 }, {
      command = "create",
      team_id = "primary_team",
      name = "first",
      members = { { name = "dev", preset = "implementer" } },
    }, {})

    local dup_chat_res = team_tool.cmds[1]({ chat = chat1 }, {
      command = "create",
      team_id = "other",
      name = "hijack",
      members = { { name = "qa", preset = "tester" } },
    }, {})

    local dup_id_res = team_tool.cmds[1]({ chat = chat2 }, {
      command = "create",
      team_id = "primary_team",
      name = "collide",
      members = { { name = "qa", preset = "tester" } },
    }, {})

    local active_buf1 = runtime_mod.TeamRuntime.get_active(bufnr1)
    local other_team = runtime_mod.TeamRuntime.get("other")
    local active_buf2 = runtime_mod.TeamRuntime.get_active(bufnr2)

    if active_buf1 then active_buf1:shutdown("done") end
    return {
      first_status = first_res.status,
      dup_chat_status = dup_chat_res.status,
      dup_chat_data = dup_chat_res.data,
      dup_id_status = dup_id_res.status,
      dup_id_data = dup_id_res.data,
      active_buf1_id = active_buf1 and active_buf1.state.id or nil,
      other_exists = other_team ~= nil,
      active_buf2_exists = active_buf2 ~= nil,
    }
  ]])

  expect.equality(result.first_status, "success")
  expect.equality(result.dup_chat_status, "error")
  expect.equality(result.dup_chat_data:find("already active", 1, true) ~= nil, true)
  expect.equality(result.dup_id_status, "error")
  expect.equality(result.dup_id_data:find("already exists", 1, true) ~= nil, true)
  expect.equality(result.active_buf1_id, "primary_team")
  expect.equality(result.other_exists, false)
  expect.equality(result.active_buf2_exists, false)
end

T["dag_and_events"]["custom .md is_team preset without complete_task gets <team-coordination> reminder without duplicating if already present"] = function()
  local result = child.lua(setup_runtime_harness_lua() .. [[
    local registry = require("hive.agents.registry")
    local runtime_mod = require("hive.team.runtime")
    local team_tool = require("hive.tools.team")
    runtime_mod.TeamRuntime.clear_all()

    package.loaded["hive.agents"] = {
      activate = function(name, chat)
        local def = registry.get(name)
        if not def then return false end
        if type(def.tools) == "table" then
          for _, t in ipairs(def.tools) do
            chat.tool_registry.in_use[t] = true
          end
        end
        if type(def.system_prompt) == "string" and def.system_prompt ~= "" then
          chat:add_message({
            role = "system",
            content = def.system_prompt,
          }, { visible = false, _meta = { tag = "agent_system_prompt", agent = name } })
        end
        return true
      end,
      _save_original_opts = function() end,
      _apply_agent_opts = function() end,
    }

    registry.sync({
      md_plain = {
        name = "md_plain",
        description = "Plain domain markdown role",
        type = "subagent",
        is_team = true,
        tools = { "read_file" },
        system_prompt = "You are a PostgreSQL migration specialist.",
      },
      md_with_coord = {
        name = "md_with_coord",
        description = "Markdown role with coordination rules",
        type = "subagent",
        is_team = true,
        tools = { "read_file" },
        system_prompt = "You are a reviewer. Call `complete_task` when finished.",
      },
    })

    local base_make_chat = _G.make_mock_chat
    _G.make_mock_chat = function(bufnr, opts)
      local c = base_make_chat(bufnr, opts)
      c.add_message = function(self, message, msg_opts)
        local copy = vim.deepcopy(message)
        copy._meta = msg_opts and msg_opts._meta or nil
        table.insert(self.messages, copy)
      end
      return c
    end

    local manager_bufnr = vim.api.nvim_create_buf(false, true)
    local manager_chat = _G.make_mock_chat(manager_bufnr)
    assert(team_tool.cmds[1]({ chat = manager_chat }, {
      command = "create",
      name = "md-coord-team",
      members = {
        { name = "plain", preset = "md_plain" },
        { name = "coord", preset = "md_with_coord" },
      },
    }, {}).status == "success")

    local team = runtime_mod.TeamRuntime.get_active(manager_bufnr)
    local function concat_system(chat)
      local parts = {}
      for _, m in ipairs(chat.messages) do
        if m.role == "system" then table.insert(parts, m.content) end
      end
      return table.concat(parts, "\n")
    end

    local plain_sys = concat_system(team.teammates.plain.chat)
    local coord_sys = concat_system(team.teammates.coord.chat)
    team:shutdown("done")

    return {
      plain_has_tag = plain_sys:find("<team-coordination>", 1, true) ~= nil,
      plain_has_complete = plain_sys:find("complete_task", 1, true) ~= nil,
      plain_has_block = plain_sys:find("block_task", 1, true) ~= nil,
      plain_has_send = plain_sys:find("send_message", 1, true) ~= nil,
      coord_has_tag = coord_sys:find("<team-coordination>", 1, true) ~= nil,
    }
  ]])

  expect.equality(result.plain_has_tag, true)
  expect.equality(result.plain_has_complete, true)
  expect.equality(result.plain_has_block, true)
  expect.equality(result.plain_has_send, true)
  expect.equality(result.coord_has_tag, false)
end

return T
