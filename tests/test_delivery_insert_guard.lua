-- Tests for Insert/Replace/Select-mode deferral in hive.tools.subagent.delivery.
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
        package.loaded["codecompanion.config"] = {
          constants = { USER_ROLE = "user", SYSTEM_ROLE = "system" },
        }
        package.loaded["hive.tools.subagent.delivery"] = nil

        _G.test_chat = {
          bufnr = vim.api.nvim_create_buf(false, true),
          current_request = nil,
          _compacting = false,
          tool_orchestrator = nil,
          submits = 0,
          buf_messages = {},
          messages = {},
          add_buf_message = function(self, data) table.insert(self.buf_messages, data) end,
          add_message = function(self, data) table.insert(self.messages, data) end,
          submit = function(self, _opts) self.submits = self.submits + 1 end,
        }

        package.loaded["codecompanion.interactions.chat"] = {
          buf_get_chat = function(bufnr)
            if bufnr == _G.test_chat.bufnr then return _G.test_chat end
          end,
        }
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["delivery_insert_guard"] = new_set()

T["delivery_insert_guard"]["defers delivery while user is in Insert mode in parent chat and flushes once on InsertLeave"] = function()
  local res = child.lua([[
    local delivery = require("hive.tools.subagent.delivery")
    local chat = _G.test_chat
    local current_mode = { mode = "i" }

    local orig_get_buf = vim.api.nvim_get_current_buf
    local orig_get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_current_buf = function() return chat.bufnr end
    vim.api.nvim_get_mode = function() return current_mode end

    delivery.request_delivery(chat, "b1", "done", false)
    vim.wait(50)
    local submits_during_insert = chat.submits

    current_mode = { mode = "n" }
    vim.api.nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })
    vim.wait(200, function() return chat.submits >= 1 end)
    local submits_after_leave = chat.submits

    vim.api.nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })
    vim.wait(50)
    local submits_after_second_leave = chat.submits

    vim.api.nvim_get_current_buf = orig_get_buf
    vim.api.nvim_get_mode = orig_get_mode

    return {
      submits_during_insert = submits_during_insert,
      submits_after_leave = submits_after_leave,
      submits_after_second_leave = submits_after_second_leave,
    }
  ]])

  expect.equality(res.submits_during_insert, 0)
  expect.equality(res.submits_after_leave, 1)
  expect.equality(res.submits_after_second_leave, 1)
end

T["delivery_insert_guard"]["delivers immediately when user is in Insert mode in a different buffer"] = function()
  local res = child.lua([[
    local delivery = require("hive.tools.subagent.delivery")
    local chat = _G.test_chat
    local other_buf = vim.api.nvim_create_buf(false, true)

    local orig_get_buf = vim.api.nvim_get_current_buf
    local orig_get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_current_buf = function() return other_buf end
    vim.api.nvim_get_mode = function() return { mode = "i" } end

    delivery.request_delivery(chat, "b2", "done", false)
    vim.wait(50)

    vim.api.nvim_get_current_buf = orig_get_buf
    vim.api.nvim_get_mode = orig_get_mode

    return {
      submits = chat.submits,
    }
  ]])

  expect.equality(res.submits, 1)
end

T["delivery_insert_guard"]["defers delivery in Replace modes in parent chat and flushes once on InsertLeave"] = function()
  local res = child.lua([[
    local delivery = require("hive.tools.subagent.delivery")
    local chat = _G.test_chat
    local current_mode = { mode = "R" }

    local orig_get_buf = vim.api.nvim_get_current_buf
    local orig_get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_current_buf = function() return chat.bufnr end
    vim.api.nvim_get_mode = function() return current_mode end

    local results = {}
    for _, mode in ipairs({ "R", "Rc", "ic" }) do
      chat.submits = 0
      current_mode = { mode = mode }
      delivery.request_delivery(chat, "b_" .. mode, "done", false)
      vim.wait(30)
      local during = chat.submits
      current_mode = { mode = "n" }
      vim.api.nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })
      vim.wait(200, function() return chat.submits >= 1 end)
      local after_first = chat.submits
      vim.api.nvim_exec_autocmds("ModeChanged", { pattern = mode .. ":n" })
      vim.wait(40)
      table.insert(results, { mode = mode, during = during, after = after_first, after_second = chat.submits })
    end

    vim.api.nvim_get_current_buf = orig_get_buf
    vim.api.nvim_get_mode = orig_get_mode
    return results
  ]])

  for _, r in ipairs(res) do
    expect.equality(r.during, 0, "must defer in mode " .. r.mode)
    expect.equality(r.after, 1, "must flush on InsertLeave after mode " .. r.mode)
    expect.equality(r.after_second, 1, "must not double-flush on subsequent ModeChanged after mode " .. r.mode)
  end
end

T["delivery_insert_guard"]["defers delivery in Select modes (s, S, Ctrl-S) and flushes once on ModeChanged"] = function()
  local res = child.lua([[
    local delivery = require("hive.tools.subagent.delivery")
    local chat = _G.test_chat
    local current_mode = { mode = "s" }

    local orig_get_buf = vim.api.nvim_get_current_buf
    local orig_get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_current_buf = function() return chat.bufnr end
    vim.api.nvim_get_mode = function() return current_mode end

    local results = {}
    for _, mode in ipairs({ "s", "S", "\19" }) do
      chat.submits = 0
      current_mode = { mode = mode }
      delivery.request_delivery(chat, "b_sel_" .. tostring(string.byte(mode)), "done", false)
      vim.wait(30)
      local during = chat.submits

      -- Transitioning from Select to Insert is still typing; must stay deferred.
      current_mode = { mode = "i" }
      vim.api.nvim_exec_autocmds("ModeChanged", { pattern = mode .. ":i" })
      vim.wait(30)
      local during_insert = chat.submits

      -- Leaving typing mode directly via ModeChanged (e.g. <Esc> from Select) flushes once.
      current_mode = { mode = "n" }
      vim.api.nvim_exec_autocmds("ModeChanged", { pattern = mode .. ":n" })
      vim.wait(200, function() return chat.submits >= 1 end)
      local after_leave = chat.submits

      -- Second ModeChanged and InsertLeave must not double-flush.
      vim.api.nvim_exec_autocmds("ModeChanged", { pattern = "n:n" })
      vim.api.nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })
      vim.wait(40)
      local after_second = chat.submits

      table.insert(results, {
        label = tostring(string.byte(mode)),
        during = during,
        during_insert = during_insert,
        after_leave = after_leave,
        after_second = after_second,
      })
    end

    vim.api.nvim_get_current_buf = orig_get_buf
    vim.api.nvim_get_mode = orig_get_mode
    return results
  ]])

  for _, r in ipairs(res) do
    expect.equality(r.during, 0, "must defer in Select mode byte " .. r.label)
    expect.equality(r.during_insert, 0, "must keep deferring when Select transitions to Insert byte " .. r.label)
    expect.equality(r.after_leave, 1, "must flush on ModeChanged out of Select mode byte " .. r.label)
    expect.equality(r.after_second, 1, "must not double-flush after Select mode byte " .. r.label)
  end
end

T["delivery_insert_guard"]["defers ChatDone delivery if user entered Insert mode while parent was busy"] = function()
  local res = child.lua([[
    local delivery = require("hive.tools.subagent.delivery")
    local chat = _G.test_chat
    local current_mode = { mode = "n" }

    local orig_get_buf = vim.api.nvim_get_current_buf
    local orig_get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_current_buf = function() return chat.bufnr end
    vim.api.nvim_get_mode = function() return current_mode end

    chat.current_request = {}
    delivery.request_delivery(chat, "b3", "done", false)
    vim.wait(30)
    local submits_busy = chat.submits

    -- Turn finishes while user is typing in Insert mode in the parent chat
    chat.current_request = nil
    current_mode = { mode = "i" }
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = chat.bufnr },
    })
    vim.wait(80)
    local submits_after_chat_done_while_typing = chat.submits

    -- User exits Insert mode
    current_mode = { mode = "n" }
    vim.api.nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })
    vim.wait(200, function() return chat.submits >= 1 end)
    local submits_after_leave = chat.submits

    vim.api.nvim_get_current_buf = orig_get_buf
    vim.api.nvim_get_mode = orig_get_mode

    return {
      submits_busy = submits_busy,
      submits_after_chat_done_while_typing = submits_after_chat_done_while_typing,
      submits_after_leave = submits_after_leave,
    }
  ]])

  expect.equality(res.submits_busy, 0)
  expect.equality(res.submits_after_chat_done_while_typing, 0)
  expect.equality(res.submits_after_leave, 1)
end

return T
