-- Regression tests for the child-chat event LISTENER registration itself
-- (T-12 root cause).
--
-- lifecycle.setup_listeners used `return true` from its User-autocmd callbacks.
-- In Neovim a Lua autocmd callback that returns `true` is DELETED after that
-- invocation (nvim 0.12.6: a group with 3 such autocmds drops to 1 after the
-- first fire), so every chat event listener of a child chat was effectively
-- ONE-SHOT:
--   * the spawn submit consumed CodeCompanionChatSubmitted / RequestStarted,
--   * the user's real resume (ChatSubmitted, RequestStarted) then had NO
--     listener -> the grace window could never be cancelled -> a child that was
--     demonstrably working got "grace expired without resume; marking failed".
-- The grace-window tests in test_async_task_delivery_grace.lua mock
-- lifecycle.setup_listeners (they capture and call the callbacks directly), so
-- they cannot see this class of bug: these tests exercise the REAL autocmds.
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
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["tools"] = new_set()

--- Register the REAL listeners for a fake child buffer, fire each event N times,
--- report the callback hit counts and how many autocmds survived.
local function probe(events, times)
  local quoted = {}
  for i, name in ipairs(events) do
    quoted[i] = string.format("%q", name)
  end

  local code = ([[
    local lifecycle = require("hive.tools.subagent.lifecycle")
    local bufnr = vim.api.nvim_create_buf(false, true)
    local hits = {}

    local callbacks = {
      on_tool_started = function() hits.tool = (hits.tool or 0) + 1 end,
      on_tool_finished = function() hits.toolfin = (hits.toolfin or 0) + 1 end,
      on_done = function() hits.done = (hits.done or 0) + 1 end,
      on_stopped = function() hits.stopped = (hits.stopped or 0) + 1 end,
      on_resumed = function() hits.resumed = (hits.resumed or 0) + 1 end,
      on_request_started = function() hits.req = (hits.req or 0) + 1 end,
      on_closed = function() hits.closed = (hits.closed or 0) + 1 end,
    }

    local aug = lifecycle.setup_listeners({
      child_bufnr = bufnr,
      group_name = "ChildListenerProbe",
      callbacks = callbacks,
    })

    local registered = #vim.api.nvim_get_autocmds({ group = aug })

    for _ = 1, __TIMES__ do
      for _, pattern in ipairs(__EVENTS__) do
        vim.api.nvim_exec_autocmds("User", { pattern = pattern, data = { bufnr = bufnr } })
      end
    end

    return {
      registered = registered,
      remaining = #vim.api.nvim_get_autocmds({ group = aug }),
      hits = hits,
    }
  ]]):gsub("__TIMES__", tostring(times)):gsub("__EVENTS__", "{" .. table.concat(quoted, ", ") .. "}")

  return child.lua(code)
end

local CHAT_EVENTS = {
  "CodeCompanionChatSubmitted",
  "CodeCompanionRequestStarted",
  "CodeCompanionChatStopped",
  "CodeCompanionChatDone",
  "CodeCompanionChatClosed",
}

T["tools"]["every chat-event listener of a child survives repeated events (not one-shot)"] = function()
  local hits_labels = {
    resumed = "CodeCompanionChatSubmitted",
    req = "CodeCompanionRequestStarted",
    stopped = "CodeCompanionChatStopped",
    done = "CodeCompanionChatDone",
    closed = "CodeCompanionChatClosed",
  }

  local out = probe(CHAT_EVENTS, 3)

  for key, pattern in pairs(hits_labels) do
    expect.equality(
      out.hits[key] or 0,
      3,
      ("%s must reach the child listener 3 times, got %d (a callback returning true is deleted by Neovim after the first fire)"):format(
        pattern,
        out.hits[key] or 0
      )
    )
  end

  expect.equality(
    out.remaining,
    out.registered,
    ("the autocmd count must not shrink: %d registered, %d left"):format(out.registered, out.remaining)
  )
end

T["tools"]["listeners ignore events of other buffers but stay registered"] = function()
  local out = child.lua([=[
    local lifecycle = require("hive.tools.subagent.lifecycle")
    local mine = vim.api.nvim_create_buf(false, true)
    local other = vim.api.nvim_create_buf(false, true)
    local hits = {}

    local aug = lifecycle.setup_listeners({
      child_bufnr = mine,
      group_name = "ChildListenerFilterProbe",
      callbacks = {
        on_request_started = function() hits.req = (hits.req or 0) + 1 end,
        on_done = function() hits.done = (hits.done or 0) + 1 end,
      },
    })
    local registered = #vim.api.nvim_get_autocmds({ group = aug })

    for _ = 1, 2 do
      vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequestStarted", data = { bufnr = other } })
      vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionChatDone", data = { bufnr = other } })
    end
    vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequestStarted", data = { bufnr = mine } })
    vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionChatDone", data = { bufnr = mine, status = "success" } })

    return {
      req = hits.req or 0,
      done = hits.done or 0,
      registered = registered,
      remaining = #vim.api.nvim_get_autocmds({ group = aug }),
    }
  ]=])

  expect.equality(out.req, 1, "only the child's own RequestStarted may reach the callback")
  expect.equality(out.done, 1, "only the child's own ChatDone may reach the callback")
  expect.equality(
    out.remaining,
    out.registered,
    "filtered-out events (other bufnr) must not consume the listeners either"
  )
end

return T
