-- Tests for hive.team.events (TeamEventBus and LeaderNotifier).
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
        package.loaded["hive.team.events"] = nil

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

        _G.test_chat = {
          bufnr = vim.api.nvim_create_buf(false, true),
        }
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["leader_delivery"] = new_set()

T["leader_delivery"]["TeamEventBus: delivers synchronous payloads, supports unsubscribe and clear"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    local bus = events.TeamEventBus.new()

    local seen_a = {}
    local seen_b = {}

    local unsub_a = bus:on("task_completed", function(payload)
      table.insert(seen_a, payload.id)
    end)
    bus:on("task_completed", function(payload)
      table.insert(seen_b, payload.id)
    end)

    bus:emit("task_completed", { id = "t1" })
    unsub_a()
    unsub_a() -- idempotent
    bus:emit("task_completed", { id = "t2" })

    bus:clear()
    bus:emit("task_completed", { id = "t3" })

    return {
      seen_a = seen_a,
      seen_b = seen_b,
    }
  ]])

  expect.equality(res.seen_a, { "t1" })
  expect.equality(res.seen_b, { "t1", "t2" })
end

T["leader_delivery"]["passive updates never wake leader; bare idle without changes never wakes leader (anti-ack-loop)"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    local snapshot = {
      running = 1,
      in_grace = 0,
      claimable = 0,
      tasks = { pending = 0, assigned = 0, in_progress = 1, blocked = 0, completed = 1, cancelled = 0 },
    }

    local notifier = events.LeaderNotifier.new({
      team_id = "team_1",
      team_name = "alpha",
      manager_chat = _G.test_chat,
      coalesce_ms = 20,
      get_snapshot = function() return snapshot end,
    })

    notifier:record_passive("alice completed task_1")
    notifier:check_quiescence(snapshot)
    vim.wait(60)
    local after_passive_while_running = #_G.deliveries

    -- Fresh notifier with _dirty == false: check_quiescence must be a no-op
    local clean_notifier = events.LeaderNotifier.new({
      team_id = "team_2",
      team_name = "beta",
      manager_chat = _G.test_chat,
      coalesce_ms = 20,
      get_snapshot = function()
        return { running = 0, in_grace = 0, claimable = 0 }
      end,
    })
    clean_notifier:check_quiescence({ running = 0, in_grace = 0, claimable = 0 })
    vim.wait(60)
    local after_clean_quiescence = #_G.deliveries

    notifier:destroy()
    clean_notifier:destroy()

    return {
      after_passive_while_running = after_passive_while_running,
      after_clean_quiescence = after_clean_quiescence,
    }
  ]])

  expect.equality(res.after_passive_while_running, 0)
  expect.equality(res.after_clean_quiescence, 0)
end

T["leader_delivery"]["coalesces multiple attention events within 250ms into a single <team_events> delivery"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    local notifier = events.LeaderNotifier.new({
      team_id = "team_1",
      team_name = "alpha",
      manager_chat = _G.test_chat,
      coalesce_ms = 20,
      get_snapshot = function()
        return {
          running = 1,
          in_grace = 0,
          claimable = 0,
          tasks = { pending = 0, assigned = 0, in_progress = 1, blocked = 1, completed = 0, cancelled = 0 },
        }
      end,
    })

    notifier:notify_attention("task_blocked", "task_1 blocked by alice: missing env", true)
    notifier:notify_attention("question", "bob asks: which API version?", false)

    vim.wait(60)
    local count = #_G.deliveries
    local first = _G.deliveries[1]

    notifier:destroy()

    return {
      count = count,
      id = first and first.id or nil,
      is_error = first and first.is_error or nil,
      tag_prefix = first and first.opts and first.opts.tag_prefix or nil,
      result = first and first.result or "",
    }
  ]])

  expect.equality(res.count, 1)
  expect.equality(res.id, "alpha")
  expect.equality(res.tag_prefix, "[team_events team=%s]")
  expect.equality(res.is_error, true)
  expect.equality(res.result:find('<team_events team="alpha">', 1, true) ~= nil, true)
  expect.equality(res.result:find("</team_events>", 1, true) ~= nil, true)
  expect.equality(res.result:find("task_blocked", 1, true) ~= nil, true)
  expect.equality(res.result:find("task_1 blocked by alice: missing env", 1, true) ~= nil, true)
  expect.equality(res.result:find("question", 1, true) ~= nil, true)
  expect.equality(res.result:find("bob asks: which API version?", 1, true) ~= nil, true)
  expect.equality(res.result:find("blocked=1", 1, true) ~= nil, true)
end

T["leader_delivery"]["wave quiescence waits while running > 0 or paused in_grace > 0, then delivers once settled"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    local current_snapshot = {
      running = 0,
      in_grace = 1,
      claimable = 0,
      tasks = { pending = 0, assigned = 0, in_progress = 0, blocked = 0, completed = 2, cancelled = 0 },
    }

    local notifier = events.LeaderNotifier.new({
      team_id = "team_1",
      team_name = "alpha",
      manager_chat = _G.test_chat,
      coalesce_ms = 20,
      get_snapshot = function() return current_snapshot end,
    })

    notifier:record_passive("alice finished task_1")
    notifier:check_quiescence(current_snapshot)
    vim.wait(60)
    local count_while_in_grace = #_G.deliveries

    current_snapshot.in_grace = 0
    notifier:check_quiescence(current_snapshot)
    vim.wait(100, function() return #_G.deliveries >= 1 end)
    vim.wait(30)
    local count_after_settled = #_G.deliveries

    -- Repeating check_quiescence after delivery must not wake leader again
    notifier:check_quiescence(current_snapshot)
    vim.wait(60)
    local count_after_repeat = #_G.deliveries

    local first = _G.deliveries[1]
    notifier:destroy()

    return {
      count_while_in_grace = count_while_in_grace,
      count_after_settled = count_after_settled,
      count_after_repeat = count_after_repeat,
      result = first and first.result or "",
      tag_prefix = first and first.opts and first.opts.tag_prefix or nil,
    }
  ]])

  expect.equality(res.count_while_in_grace, 0)
  expect.equality(res.count_after_settled, 1)
  expect.equality(res.count_after_repeat, 1)
  expect.equality(res.tag_prefix, "[team_events team=%s]")
  expect.equality(res.result:find("wave_complete", 1, true) ~= nil, true)
  expect.equality(res.result:find("alice finished task_1", 1, true) ~= nil, true)
end

T["leader_delivery"]["closing parent buffer or destroy() while coalesce timer is armed cancels cleanly with 0 errors and 0 deliveries"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    vim.v.errmsg = ""

    local notifier1 = events.LeaderNotifier.new({
      team_id = "team_1",
      team_name = "alpha",
      manager_chat = _G.test_chat,
      coalesce_ms = 20,
      get_snapshot = function() return { running = 0, in_grace = 0, claimable = 0 } end,
    })

    notifier1:notify_attention("urgent", "waiting on user", false)
    vim.api.nvim_buf_delete(_G.test_chat.bufnr, { force = true })
    vim.wait(60)
    local deliveries_after_buf_close = #_G.deliveries
    local errmsg_after_buf_close = vim.v.errmsg
    notifier1:destroy()

    local valid_chat = { bufnr = vim.api.nvim_create_buf(false, true) }
    local notifier2 = events.LeaderNotifier.new({
      team_id = "team_2",
      team_name = "beta",
      manager_chat = valid_chat,
      coalesce_ms = 20,
      get_snapshot = function() return { running = 0, in_grace = 0, claimable = 0 } end,
    })

    notifier2:notify_attention("member_failed", "worker crashed", true)
    notifier2:destroy()
    vim.wait(60)

    return {
      deliveries_after_buf_close = deliveries_after_buf_close,
      errmsg_after_buf_close = errmsg_after_buf_close,
      deliveries_after_destroy = #_G.deliveries,
      errmsg_after_destroy = vim.v.errmsg,
    }
  ]])

  expect.equality(res.deliveries_after_buf_close, 0)
  expect.equality(res.errmsg_after_buf_close, "")
  expect.equality(res.deliveries_after_destroy, 0)
  expect.equality(res.errmsg_after_destroy, "")
end

T["leader_delivery"]["flush_now() cancels armed timer, delivers once immediately, and defaults coalesce_ms to 250"] = function()
  local res = child.lua([[
    local events = require("hive.team.events")
    local notifier = events.LeaderNotifier.new({
      team_id = "team_3",
      team_name = "gamma",
      manager_chat = _G.test_chat,
      get_snapshot = function()
        return { running = 0, in_grace = 0, claimable = 0 }
      end,
    })

    local default_coalesce = notifier.coalesce_ms
    notifier:notify_attention("deadlock", "cycle detected", true)
    notifier:flush_now()
    local immediate_count = #_G.deliveries

    vim.wait(60)
    local count_after_wait = #_G.deliveries

    -- _dirty was cleared by flush_now(), so check_quiescence must not fire again
    notifier:check_quiescence({ running = 0, in_grace = 0, claimable = 0 })
    vim.wait(60)
    local count_after_quiescence = #_G.deliveries

    notifier:destroy()

    return {
      default_coalesce = default_coalesce,
      immediate_count = immediate_count,
      count_after_wait = count_after_wait,
      count_after_quiescence = count_after_quiescence,
    }
  ]])

  expect.equality(res.default_coalesce, 250)
  expect.equality(res.immediate_count, 1)
  expect.equality(res.count_after_wait, 1)
  expect.equality(res.count_after_quiescence, 1)
end

return T
