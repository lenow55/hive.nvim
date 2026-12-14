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

return T
