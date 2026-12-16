local MiniTest = require("mini.test")

local expect = MiniTest.expect
local new_set = MiniTest.new_set

-- Pure-Lua tests: TeamTaskStore only needs vim.deepcopy and os.time,
-- both available when the test file runs inside headless nvim itself.
local T = new_set()

T["team_task_store"] = new_set()

T["team_task_store"]["update rejects invalid status without mutating the task"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "Task", owner = "alice" })

  local updated, err = store:update("task_1", { status = "banana" })

  expect.equality(updated, nil)
  expect.equality(err, "Invalid status: banana")
  expect.equality(store.tasks["task_1"].status, "assigned")
end

T["team_task_store"]["complete then update to in_progress clears completed_at (reopen)"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "Task", owner = "alice" })

  local ok, err = store:complete("task_1", "done")
  expect.equality(ok, true)
  expect.equality(err, nil)
  expect.equality(store.tasks["task_1"].completed_at ~= nil, true)

  local updated, update_err = store:update("task_1", { status = "in_progress" })
  expect.equality(updated ~= nil, true)
  expect.equality(update_err, nil)
  expect.equality(store.tasks["task_1"].status, "in_progress")
  expect.equality(store.tasks["task_1"].completed_at, nil)
end

T["team_task_store"]["assign from completed sets assigned and clears completed_at"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "Task" })

  store:complete("task_1", "done")
  expect.equality(store.tasks["task_1"].completed_at ~= nil, true)

  local ok, err = store:assign("task_1", "bob")
  expect.equality(ok, true)
  expect.equality(err, nil)
  expect.equality(store.tasks["task_1"].status, "assigned")
  expect.equality(store.tasks["task_1"].completed_at, nil)
end

T["team_task_store"]["assign from cancelled sets owner and clears reason"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "Task" })

  local updated = store:update("task_1", { status = "cancelled", reason = "no longer needed" })
  expect.equality(updated ~= nil, true)
  expect.equality(store.tasks["task_1"].status, "cancelled")
  expect.equality(store.tasks["task_1"].reason, "no longer needed")

  local ok, err = store:assign("task_1", "carol")
  expect.equality(ok, true)
  expect.equality(err, nil)
  expect.equality(store.tasks["task_1"].status, "assigned")
  expect.equality(store.tasks["task_1"].owner, "carol")
  expect.equality(store.tasks["task_1"].reason, nil)
end

T["team_task_store"]["update with invalid status does not mutate other fields (atomic)"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "Task", owner = "alice" })

  local updated, err = store:update("task_1", { owner = "bob", status = "banana" })

  expect.equality(updated, nil)
  expect.equality(err, "Invalid status: banana")
  expect.equality(store.tasks["task_1"].owner, "alice")
end

T["team_task_store"]["all legal status transitions via update pass"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  local statuses = { "pending", "assigned", "in_progress", "blocked", "completed", "cancelled" }

  for _, status in ipairs(statuses) do
    store:add({ id = status, content = "Task " .. status })
    local updated, err = store:update(status, { status = status })
    expect.equality(updated ~= nil, true)
    expect.equality(err, nil)
    expect.equality(store.tasks[status].status, status)
  end
end

T["team_task_store"]["add rejects unknown source_task_id"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()

  local task, err = store:add({ content = "Task", source_task_id = "nonexistent" })

  expect.equality(task, nil)
  expect.equality(err, "Unknown source task: nonexistent")
  expect.equality(store.tasks["task_1"], nil)
end

T["team_task_store"]["update rejects a source_task_id that would close a DAG cycle"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "A" })
  store:add({ content = "B", source_task_id = "task_1" })
  store:add({ content = "C" })
  -- Corrupt the store to simulate the pre-existing A(src=B), B(src=A) cycle.
  store.tasks["task_1"].source_task_id = "task_2"

  -- Factual change: linking C -> A pulls the corrupted chain in; the walk
  -- A -> B -> A repeats an id, so the link is rejected without mutation.
  local updated, err = store:update("task_3", { source_task_id = "task_1" })
  expect.equality(updated, nil)
  expect.equality(err, "DAG cycle detected")
  expect.equality(store.tasks["task_3"].source_task_id, nil)

  -- Re-setting an unchanged value is not a factual change: it passes through.
  local same_updated, same_err = store:update("task_1", { source_task_id = "task_2" })
  expect.equality(same_updated ~= nil, true)
  expect.equality(same_err, nil)
end

T["team_task_store"]["legal source_task_id chain A(nil) -> B(A) -> C(B) passes"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()

  local a, a_err = store:add({ content = "A" })
  expect.equality(a ~= nil, true)
  expect.equality(a_err, nil)

  local b, b_err = store:add({ content = "B", source_task_id = "task_1" })
  expect.equality(b ~= nil, true)
  expect.equality(b_err, nil)

  local c, c_err = store:add({ content = "C", source_task_id = "task_2" })
  expect.equality(c ~= nil, true)
  expect.equality(c_err, nil)
  expect.equality(c.source_task_id, "task_2")
end

T["team_task_store"]["update validates source_task_id and rejects atomically"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()
  store:add({ content = "A" })
  store:add({ content = "B" })

  -- Unknown source: rejected, and no other field is mutated (atomic).
  local updated, err = store:update("task_1", { owner = "alice", source_task_id = "nonexistent" })
  expect.equality(updated, nil)
  expect.equality(err, "Unknown source task: nonexistent")
  expect.equality(store.tasks["task_1"].owner, nil)
  expect.equality(store.tasks["task_1"].source_task_id, nil)

  -- Linking task_2 to task_1 is legal.
  local ok_updated, ok_err = store:update("task_2", { source_task_id = "task_1" })
  expect.equality(ok_updated ~= nil, true)
  expect.equality(ok_err, nil)

  -- Now task_1 -> task_2 would close a cycle.
  local cyc_updated, cyc_err = store:update("task_1", { source_task_id = "task_2" })
  expect.equality(cyc_updated, nil)
  expect.equality(cyc_err, "DAG cycle detected")
  expect.equality(store.tasks["task_1"].source_task_id, nil)
end

T["team_task_store"]["add normalizes empty source_task_id to nil"] = function()
  local tasks_mod = require("hive.team.tasks")
  local store = tasks_mod.TeamTaskStore.new()

  local task, err = store:add({ content = "Task", source_task_id = "" })

  expect.equality(err, nil)
  expect.equality(task ~= nil, true)
  expect.equality(task.source_task_id, nil)
  expect.equality(store.tasks["task_1"].source_task_id, nil)
end

return T
