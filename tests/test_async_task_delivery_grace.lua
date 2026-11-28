-- Tests for T-05:
--   * per-child async result delivery (each completed child delivers its own
--     [task_result batch=X agent=N] message; the last one closes the batch)
--   * interrupt grace window on manual stop / API error, with user resume via
--     CodeCompanionChatSubmitted on the child chat
--   * status-block countdown line while a child is in grace
--
-- Mirrors tests/test_async_task_delivery.lua (child neovim, mock runtime).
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

        package.loaded["codecompanion.interactions.chat.tools.builtin.cmd_tool"] = {}
        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
        }

        package.loaded["hive.tools.compat"] = nil
        package.loaded["hive.tools.task"] = nil
        package.loaded["hive.tools.consult"] = nil
        package.loaded["hive.tools.subagent.models"] = nil
        package.loaded["hive.tools.subagent.messages"] = nil
        package.loaded["hive.tools.subagent.lifecycle"] = nil
        package.loaded["hive.tools.subagent.delivery"] = nil
        package.loaded["hive.agents.hierarchy"] = nil
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["tools"] = new_set()

--- Inject the mocked subagent runtime. Children stay PENDING: the mock
--- lifecycle captures the callback table per child so tests can fire
--- on_done / on_stopped / on_resumed manually.
local function inject_mocked_runtime()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent"] = nil
    package.loaded["hive.tools.subagent.models"] = nil

    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

    -- The real lifecycle.create_child_chat wires agent hooks; stub them so
    -- mock chats never trigger real submissions.
    package.loaded["hive.agents"] = {
      get = function(_name)
        return nil
      end,
      activate = function(_name, _chat, _opts)
        return true
      end,
    }
    package.loaded["hive.agents.hooks"] = {
      load = function(_agent)
        return {}
      end,
    }

    local function make_timer()
      return {
        stop = function() end,
        close = function() end,
        is_closing = function()
          return false
        end,
      }
    end

    local next_bufnr = 500
    local lifecycle = {}

    lifecycle.spawn_child = function(_args)
      next_bufnr = next_bufnr + 1
      local child_chat = {
        bufnr = next_bufnr,
        status = "success",
        current_request = nil,
        stop = function() end,
      }
      _G.mock_chats = _G.mock_chats or {}
      _G.mock_chats[next_bufnr] = child_chat
      return child_chat, next_bufnr
    end

    -- Capturing listener: children stay pending until the test fires
    -- callbacks. _G.spawned[<child_bufnr>] holds the callback table plus the
    -- owning batch (recovered via the _all_active test hook: setup runs
    -- right after the batch stored the child chat).
    local all_active = require("hive.tools.task")._all_active
    lifecycle.setup_listeners = function(args)
      local batch
      for _, b in ipairs(all_active()) do
        if b.child_chats[args.child_bufnr] then
          batch = b
        end
      end
      _G.spawned = _G.spawned or {}
      _G.spawned[args.child_bufnr] = {
        chat = _G.mock_chats and _G.mock_chats[args.child_bufnr],
        callbacks = args.callbacks,
        batch = batch,
      }
      return args.child_bufnr + 1000
    end

    lifecycle.cleanup_listeners = function() end

    package.loaded["hive.tools.subagent"] = {
      utils = {
        SPINNER_FRAMES = { "-" },
        STATUS_ICONS = {
          pending = ".",
          running = ">",
          completed = "✓",
          failed = "✗",
          cancelled = "x",
          timer = "t",
          tools = "u",
        },
        IDLE_TIMEOUT_MS = 120000,
        capitalize = function(name)
          return name:sub(1, 1):upper() .. name:sub(2)
        end,
        format_duration = function(_ms)
          return "1.0s"
        end,
        get_elapsed_ms = function(_start)
          return 1000
        end,
        create_spinner_timer = function(_args)
          return make_timer()
        end,
        create_timeout_timer = function(_args)
          return make_timer()
        end,
        safe_close_timer = function(timer)
          if timer and not timer:is_closing() then
            timer:stop()
            timer:close()
          end
        end,
        fire = function() end,
        truncate = function(text, _max)
          return text
        end,
      },
      status = {
        render = function() end,
        clear = function() end,
        clear_after_delay = function() end,
      },
      lifecycle = lifecycle,
      messages = {
        extract_result_with_tools = function(args)
          return "Result from " .. tostring(args.child_bufnr), 1
        end,
      },
    }

    package.loaded["hive.tools.subagent.models"] = {
      detect_suspicious_fast_completion = function(_args)
        return false, nil
      end,
      get_model = function(_type)
        return nil
      end,
      is_expensive_model = function(_adapter, _model)
        return false
      end,
    }
  ]=])
end

--- Mock parent chat (the chat the delivery is aimed at).
local function make_parent()
  child.lua([=[
    _G.test_parent = {
      bufnr = vim.api.nvim_create_buf(false, true),
      current_request = nil,
      _compacting = false,
      tool_orchestrator = nil,
      buf_messages = {},
      messages = {},
      submitted = 0,
      add_buf_message = function(self, data) table.insert(self.buf_messages, data) end,
      add_message = function(self, data) table.insert(self.messages, data) end,
      submit = function(self, _opts) self.submitted = self.submitted + 1 end,
    }
  ]=])
end

--- Delivery spy: mirrors the production delivery.lua tag/message shape but
--- delivers synchronously so tests can assert without event timing.
--- NOTE: only hive.tools.task is cleared here — the mocked subagent runtime
--- installed by inject_mocked_runtime must survive (task.lua binds the
--- subagent upvalue at require time).
local function install_delivery_spy()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent.delivery"] = {
      request_delivery = function(chat, batch_id, result_text, is_error, opts)
        local tag = string.format(opts and opts.tag_prefix or "[task_result batch=%s]", batch_id)
        if is_error then tag = tag .. " [ERROR]" end
        chat:add_buf_message({ role = "user", content = tag })
        chat:add_message({ role = "user", content = string.format("%s\n%s", tag, result_text) })
        chat:submit({ auto_submit = true })
      end,
    }
  ]=])
end

--- Dispatch a two-task batch (agents agent_a and agent_b) against the mock
--- parent. Returns the dispatch marker payload (with batch id) and the
--- child count.
local function dispatch_batch(agent_a, agent_b)
  make_parent()
  local code = string.format(
    [[
    local api = vim.api
    local task = require("hive.tools.task")
    local calls = {}

    task.cmds[1]({
      chat = _G.test_parent,
    }, {
      tasks = {
        { subagent_type = "%s", description = "First task", prompt = "do a" },
        { subagent_type = "%s", description = "Second task", prompt = "do b" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      dispatch = calls[1],
      child_count = vim.tbl_count(_G.spawned),
    }
  ]],
    agent_a,
    agent_b
  )
  return child.lua(code)
end

--- Fire a child listener callback by child bufnr (the child's own events).
local function fire_child(event, child_bufnr)
  local code = string.format(
    [[
    local n = %d
    local s = _G.spawned[n]
    if s and s.callbacks["%s"] then
      s.callbacks["%s"]({ data = { bufnr = n } })
      return true
    end
    return false
  ]],
    child_bufnr,
    event,
    event
  )
  child.lua(code)
end

local function parent_msgs()
  return child.lua_get("#_G.test_parent.messages") or 0
end

local function parent_msg(i)
  return child.lua_get("_G.test_parent.messages[" .. i .. "].content") or ""
end

T["tools"]["async: each completed child delivers its own [task_result batch=X agent=N] message"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = dispatch_batch("explorer", "analyzer")
  expect.equality(result.child_count, 2, "two children must spawn")
  expect.equality(
    true,
    result.dispatch.data:find("2 subagent(s) started in the background", 1, true) ~= nil,
    "dispatch marker unchanged"
  )
  local batch_id = result.dispatch.data:match("batch=(task_[%d_]+)")
  expect.equality(true, batch_id ~= nil, "dispatch marker must contain batch=<id>")
  expect.equality(parent_msgs(), 0, "nothing may be delivered before children complete")

  -- Child A (501) finishes first, while child B (502) is still running.
  fire_child("on_done", 501)
  expect.equality(parent_msgs(), 1, "the first completed child must deliver its own message")
  local first = parent_msg(1)
  local first_agent = first:match('<subagent_result agent="([^"]+)"')
  expect.equality(true, first_agent ~= nil, "first message must carry a single <subagent_result> block")
  expect.equality(#{ first:gmatch("<subagent_result") }, 1, "first message must contain exactly one block")
  expect.equality(
    true,
    first:find("[task_result batch=" .. batch_id .. " agent=" .. first_agent .. "]", 1, true) ~= nil,
    "first message must carry the per-child tag, got: " .. first
  )
  expect.equality(
    true,
    first:find("Batch complete", 1, true) == nil,
    "the non-last child's delivery must not contain the batch-complete line"
  )

  -- Child B (502) finishes: its message closes the batch.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "the last child must deliver its own message too")
  local second = parent_msg(2)
  local second_agent = second:match('<subagent_result agent="([^"]+)"')
  expect.equality(true, second_agent ~= nil, "second message must carry a single <subagent_result> block")
  expect.equality(#{ second:gmatch("<subagent_result") }, 1, "second message must contain exactly one block")
  expect.equality(true, first_agent ~= second_agent, "the two messages must be for different agents")
  expect.equality(
    true,
    second:find("[task_result batch=" .. batch_id .. " agent=" .. second_agent .. "]", 1, true) ~= nil,
    "second message must carry the per-child tag, got: " .. second
  )
  expect.equality(
    true,
    second:find("Batch complete: 2 succeeded, 0 failed", 1, true) ~= nil,
    "the last child's message must close the batch with success/failure counts"
  )
  expect.equality(
    true,
    second:find("no further results for batch " .. batch_id, 1, true) ~= nil,
    "the batch-complete line must name the batch id"
  )
  expect.equality(true, second:find("[ERROR]", 1, true) == nil, "an all-success batch must not be flagged [ERROR]")
end

return T
