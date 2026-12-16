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

return T
