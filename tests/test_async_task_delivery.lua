-- Tests for the task tool's async_delivery option: non-blocking dispatch
-- (output_cb released immediately) and idle-gated FIFO delivery of the
-- consolidated batch result to the parent chat.
--
-- Mirrors tests/test_subagent_tools.lua (mocked subagent runtime, child
-- neovim) and the POC tests/test_async_delivery.lua structure.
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

        local config = require("hive.config")
        config.setup({
          agents = {
            small_model = nil,
            big_model = nil,
            confirm_expensive_models = {},
          },
          tools = {
            status = {
              scroll_to_show = false,
              scroll_cursor_distance = 5,
            },
          },
        })
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["tools"] = new_set()

--- Inject the mocked subagent runtime whose listeners complete on_done
--- synchronously during spawn (same shape as test_subagent_tools.lua).
local function inject_mocked_runtime()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent"] = nil
    package.loaded["hive.tools.subagent.models"] = nil

    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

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
        stop = function() end,
      }
      return child_chat, next_bufnr
    end

    lifecycle.setup_listeners = function(args)
      if args.callbacks.on_tool_started then
        args.callbacks.on_tool_started({ data = { bufnr = args.child_bufnr, tool = "read_file" } }, "read_file")
      end
      if args.callbacks.on_tool_finished then
        args.callbacks.on_tool_finished({ data = { bufnr = args.child_bufnr, name = "read_file" } }, "read_file")
      end
      if args.callbacks.on_done then args.callbacks.on_done({ data = { bufnr = args.child_bufnr } }) end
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
    }
  ]=])
end

--- Install a capture spy as the delivery module (tests of the dispatch path,
--- completion path, and the zero-spawned edge case). The spy is held on _G so
--- the request_delivery closure can reference it across child.lua boundaries.
local function install_delivery_spy()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    local spy = {
      calls = {},
      request_delivery = function(chat, batch_id, result_text, is_error)
        table.insert(_G._delivery_spy.calls, {
          chat = chat,
          batch_id = batch_id,
          result_text = result_text,
          is_error = is_error,
        })
      end,
    }
    _G._delivery_spy = spy
    package.loaded["hive.tools.subagent.delivery"] = spy
    _G.deliveries = spy.calls
  ]=])
end

--- Create a mock parent chat (in the child) that satisfies
--- delivery.chat_is_idle, and register it as the chat for its buffer so the
--- ChatDone cross-chat guard (Chat.buf_get_chat) behaves like production.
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
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(bufnr)
        if bufnr == _G.test_parent.bufnr then return _G.test_parent end
      end,
    }
    return _G.test_parent.bufnr
  ]=])
end

local function parent_msgs()
  return child.lua_get("#_G.test_parent.messages") or 0
end

local function wait_for(predicate, message)
  local deadline = vim.uv.hrtime() + 3000 * 1000 * 1000
  while not predicate() do
    if vim.uv.hrtime() > deadline then
      expect.equality(true, false, message)
      return
    end
    vim.wait(20)
  end
end

--- Fire User CodeCompanionChatDone for the mock parent (same idiom the CC
--- core uses: utils.fire("ChatDone", { bufnr = ... })).
local function fire_chat_done()
  child.lua([[
    require("codecompanion.utils").fire("ChatDone", { bufnr = _G.test_parent.bufnr })
    vim.wait(300) -- let the scheduled delivery callback run
  ]])
end

T["tools"]["async dispatch releases output_cb immediately, before the batch completes"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    -- Capturing listener: the batch must stay pending after dispatch.
    local sub = require("hive.tools.subagent")
    sub.lifecycle.setup_listeners = function(args)
      _G.child_callbacks = _G.child_callbacks or {}
      _G.child_callbacks[args.child_bufnr] = args.callbacks
      return args.child_bufnr + 1000
    end

    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local task = require("hive.tools.task")
    local calls = {}

    local cmd_ret = task.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      tasks = {
        { subagent_type = "explorer", description = "Scan files", prompt = "Find key files" },
        { subagent_type = "analyzer", description = "Check diagnostics", prompt = "Find issues" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      cmd_ret = cmd_ret,
      call_count = #calls,
      first = calls[1],
      deliveries = #_G.deliveries,
    }
  ]=])

  expect.equality(result.cmd_ret, nil, "async cmds must use the async pattern (return nil)")
  expect.equality(result.call_count, 1, "output_cb must be released exactly once, at dispatch")
  expect.equality(result.first.status, "success", "dispatch marker must report success")
  local batch_id = result.first.data:match("batch=(task_[%d_]+)")
  expect.equality(true, batch_id ~= nil, "dispatch marker must contain batch=<id>")
  expect.equality(
    true,
    result.first.data:find("2 subagent(s) started in the background (batch=" .. batch_id .. ")", 1, true) ~= nil,
    "dispatch marker text must match the spec"
  )
  expect.equality(
    true,
    result.first.data:find("[task_result batch=" .. batch_id .. "]", 1, true) ~= nil,
    "dispatch marker must name the delivery tag"
  )
  expect.equality(result.deliveries, 0, "nothing may be delivered before the batch completes")
end

T["tools"]["async batch delivers the consolidated result on completion"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local task = require("hive.tools.task")
    local calls = {}

    task.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      tasks = {
        { subagent_type = "explorer", description = "Scan files", prompt = "Find key files" },
        { subagent_type = "analyzer", description = "Check diagnostics", prompt = "Find issues" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      call_count = #calls,
      first = calls[1],
      delivery_count = #_G.deliveries,
      delivery = _G.deliveries[1],
      deliveries = _G.deliveries,
    }
  ]=])

  expect.equality(result.call_count, 1, "output_cb must fire exactly once (the dispatch marker)")
  expect.equality(true, result.first.data:find("started in the background", 1, true) ~= nil)
  local batch_id = result.first.data:match("batch=(task_[%d_]+)")

  -- Per-child async delivery: each completed child delivers its own
  -- <subagent_result> block. The first child (explorer) is non-last (no
  -- batch-complete line); the last child (analyzer) closes the batch.
  expect.equality(result.delivery_count, 2, "completion must enqueue one delivery per child")
  expect.equality(result.delivery.batch_id, batch_id, "delivery must use the batch id from the marker")
  local first, last = result.deliveries[1], result.deliveries[2]
  expect.equality(
    true,
    first.result_text:find('<subagent_result agent="explorer"', 1, true) ~= nil,
    "first delivery must carry the explorer block"
  )
  expect.equality(
    true,
    first.result_text:find('<subagent_result agent="analyzer"', 1, true) == nil,
    "first delivery must not carry the other child's block"
  )
  expect.equality(
    true,
    first.result_text:find("Batch complete", 1, true) == nil,
    "the non-last child's delivery must not close the batch"
  )
  expect.equality(
    true,
    last.result_text:find('<subagent_result agent="analyzer"', 1, true) ~= nil,
    "last delivery must carry the analyzer block"
  )
  expect.equality(
    true,
    last.result_text:find("Batch complete: 2 succeeded, 0 failed", 1, true) ~= nil,
    "the last child's delivery must close the batch"
  )
  expect.equality(first.is_error, false, "an all-success batch must not be flagged as error")
  expect.equality(last.is_error, false, "an all-success batch must not be flagged as error")
end

T["tools"]["async batch with zero spawned children delivers the spawn failure, not a marker"] = function()
  -- All spawns fail (spawn_child returns nil). spawn_subagent calls
  -- on_task_complete synchronously per failure, so the last failure's
  -- "pending <= 0" block delivers the consolidated spawn-failure error through
  -- the async path. execute() must NOT deliver again (that would double-deliver)
  -- but it MUST still send the dispatch marker to release the orchestrator.
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent"] = nil

    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

    local function make_timer()
      return {
        stop = function() end,
        close = function() end,
        is_closing = function()
          return false
        end,
      }
    end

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
      lifecycle = {
        spawn_child = function()
          return nil, nil
        end,
        setup_listeners = function()
          return 1
        end,
        cleanup_listeners = function() end,
      },
      messages = {
        extract_result_with_tools = function()
          return "should not be used", 0
        end,
      },
    }

    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]=])
  install_delivery_spy()
  local result = child.lua([=[
    local api = vim.api
    local task = require("hive.tools.task")
    local calls = {}

    task.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      tasks = {
        { subagent_type = "explorer", description = "A", prompt = "a" },
        { subagent_type = "analyzer", description = "B", prompt = "b" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      call_count = #calls,
      first = calls[1],
      delivery_count = #_G.deliveries,
      delivery = _G.deliveries[1],
      deliveries = _G.deliveries,
    }
  ]=])

  expect.equality(result.call_count, 1, "the orchestrator must be released even when zero children spawned")
  expect.equality(result.first.status, "success", "the release marker reports success (it is not an error path)")
  expect.equality(
    true,
    result.first.data:find("0 subagent(s) started in the background", 1, true) ~= nil,
    "zero-spawned marker must state that 0 subagents started"
  )
  -- Per-child async delivery: each failed spawn delivers its own error, and
  -- execute() must NOT deliver again (that would double-deliver).
  expect.equality(
    result.delivery_count,
    2,
    "one delivery per failed spawn (no double-delivery from on_task_complete + execute)"
  )
  local first, last = result.deliveries[1], result.deliveries[2]
  expect.equality(true, first.is_error == true, "zero-spawned delivery must be flagged as an error")
  expect.equality(true, last.is_error == true, "last zero-spawned delivery must be flagged as an error")
  expect.equality(
    true,
    first.result_text:find("Failed to spawn subagent", 1, true) ~= nil,
    "zero-spawned delivery must carry the spawn failure text"
  )
  expect.equality(
    true,
    last.result_text:find("Failed to spawn subagent", 1, true) ~= nil,
    "last zero-spawned delivery must carry the spawn failure text"
  )
  expect.equality(
    true,
    last.result_text:find("Batch complete: 0 succeeded, 2 failed", 1, true) ~= nil,
    "the last delivery must close the batch with the failure counts"
  )
end

T["tools"]["result is delivered immediately when the parent chat is idle"] = function()
  make_parent()
  local result = child.lua([=[
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_123", "CONSOLIDATED BODY", false)
    vim.wait(200)
    return {
      submitted = _G.test_parent.submitted,
      msg_count = #_G.test_parent.messages,
      buf_count = #_G.test_parent.buf_messages,
      msg0 = _G.test_parent.messages[1] and _G.test_parent.messages[1].content,
      buf0 = _G.test_parent.buf_messages[1] and _G.test_parent.buf_messages[1].content,
    }
  ]=])

  expect.equality(result.submitted, 1, "idle parent must be re-submitted once")
  expect.equality(result.msg_count, 1, "one chat message must be added")
  expect.equality(result.buf_count, 1, "one buffer message must be added")
  expect.equality(true, result.msg0:find("[task_result batch=task_123]", 1, true) ~= nil, "tag missing")
  expect.equality(true, result.msg0:find("CONSOLIDATED BODY", 1, true) ~= nil, "body missing")
  expect.equality(true, result.buf0 == "[task_result batch=task_123]", "buffer line must be the tag only")
  expect.equality(true, result.msg0:find("[ERROR]", 1, true) == nil, "success delivery must not carry [ERROR]")
end

T["tools"]["result is queued while the parent is busy and delivered on ChatDone"] = function()
  make_parent()
  child.lua([[
    _G.test_parent.current_request = {} -- busy
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_456", "QUEUED BODY", false)
    vim.wait(200)
    _G.queued_count = #(delivery._pending[_G.test_parent] or {})
  ]])
  expect.equality(child.lua_get([[_G.queued_count]]), 1, "busy parent must hold the result in the queue")
  expect.equality(child.lua_get("_G.test_parent.submitted"), 0, "busy parent must not be submitted")
  expect.equality(parent_msgs(), 0, "nothing may be delivered while busy")

  -- The core clears current_request before ChatDone fires; mirror that order.
  child.lua([[
    _G.test_parent.current_request = nil
  ]])
  fire_chat_done()

  wait_for(function()
    return child.lua_get("_G.test_parent.submitted") == 1
  end, "ChatDone on an idle parent must deliver the queued result")
  expect.equality(true, child.lua_get([[
      _G.test_parent.messages[1] ~= nil
        and _G.test_parent.messages[1].content:find("QUEUED BODY", 1, true) ~= nil
        and _G.test_parent.messages[1].content:find("[task_result batch=task_456]", 1, true) ~= nil
    ]]) == true, "delivered message must carry tag and body")
  expect.equality(
    child.lua_get("require('hive.tools.subagent.delivery')._pending[_G.test_parent] == nil"),
    true,
    "the queue entry must be cleaned up after delivery"
  )
end

T["tools"]["FIFO: two queued batches are delivered one per idle cycle, in completion order"] = function()
  make_parent()
  child.lua([[
    _G.test_parent.current_request = {}
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_a", "FIRST BATCH BODY", false)
    delivery.request_delivery(_G.test_parent, "task_b", "SECOND BATCH BODY", false)
    vim.wait(200)
  ]])
  expect.equality(parent_msgs(), 0, "nothing may be delivered while the parent is busy")

  child.lua([[
    _G.test_parent.current_request = nil
  ]])
  fire_chat_done()
  wait_for(function()
    return parent_msgs() == 1
  end, "first ChatDone must deliver exactly the first queued batch")
  expect.equality(true, child.lua_get([[
      _G.test_parent.messages[1].content:find("FIRST BATCH BODY", 1, true) ~= nil
        and _G.test_parent.messages[1].content:find("[task_result batch=task_a]", 1, true) ~= nil
    ]]) == true, "first delivery must be the first-completed batch")

  child.lua([[
    _G.test_parent.current_request = nil
  ]])
  fire_chat_done()
  wait_for(function()
    return parent_msgs() == 2
  end, "second ChatDone must deliver the second queued batch")
  expect.equality(true, child.lua_get([[
      _G.test_parent.messages[2].content:find("SECOND BATCH BODY", 1, true) ~= nil
        and _G.test_parent.messages[2].content:find("[task_result batch=task_b]", 1, true) ~= nil
    ]]) == true, "second delivery must be the second-completed batch")

  -- A third idle cycle with an empty queue must not produce a phantom delivery.
  fire_chat_done()
  expect.equality(parent_msgs(), 2, "empty queue must not produce a phantom delivery")
end

T["tools"]["error batches are delivered with an [ERROR] marker"] = function()
  make_parent()
  local result = child.lua([=[
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_err", "SOMETHING WENT WRONG", true)
    vim.wait(200)
    return {
      msg0 = _G.test_parent.messages[1] and _G.test_parent.messages[1].content,
      buf0 = _G.test_parent.buf_messages[1] and _G.test_parent.buf_messages[1].content,
    }
  ]=])
  expect.equality(
    true,
    result.msg0:find("[task_result batch=task_err]", 1, true) ~= nil,
    "error delivery must carry the result tag"
  )
  expect.equality(true, result.msg0:find("[ERROR]", 1, true) ~= nil, "error delivery must be marked [ERROR]")
  expect.equality(true, result.buf0:find("[ERROR]", 1, true) ~= nil, "buffer line must be marked [ERROR] too")
  expect.equality(
    true,
    result.msg0:find("SOMETHING WENT WRONG", 1, true) ~= nil,
    "error delivery must contain the error text"
  )
end

T["tools"]["a closed parent buffer drops pending deliveries cleanly (BufWipeout cleanup)"] = function()
  make_parent()
  child.lua([[
    _G.test_parent.current_request = {} -- busy: the result must queue
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_gone", "SHOULD-DROP", false)
    vim.wait(200)
    _G.armed = #vim.api.nvim_get_autocmds({ group = "HiveTaskDelivery:" .. _G.test_parent.bufnr })
  ]])
  expect.equality(
    child.lua_get([[_G.armed]]),
    2,
    "BufWipeout and ChatDone listeners must be armed while a result is pending"
  )

  child.lua([[
    vim.api.nvim_buf_delete(_G.test_parent.bufnr, { force = true })
    vim.wait(300) -- allow the scheduled augroup cleanup to run
    local delivery = require("hive.tools.subagent.delivery")
    local ok, acmds = pcall(function()
      return vim.api.nvim_get_autocmds({ group = "HiveTaskDelivery:" .. _G.test_parent.bufnr })
    end)
    -- A deleted augroup is invalid to query -> treat as "0 remaining".
    _G.group_left = (ok and #acmds) or 0
    _G.pending_left = delivery._pending[_G.test_parent] == nil
    _G.drop_ok = pcall(function()
      delivery.request_delivery(_G.test_parent, "task_after", "LATE BODY", false)
    end)
  ]])
  expect.equality(child.lua_get([[_G.group_left]]), 0, "the delivery augroup must self-clean on BufWipeout")
  expect.equality(child.lua_get([[_G.pending_left]]), true, "queued results must be dropped")
  expect.equality(child.lua_get([[_G.drop_ok]]), true, "delivery for a dead buffer must not error")
  expect.equality(parent_msgs(), 0, "nothing may be delivered to a dead buffer")
end

T["tools"]["ChatDone from a different buffer does not deliver this parent's batch"] = function()
  make_parent()
  child.lua([[
    _G.other_parent = {
      bufnr = vim.api.nvim_create_buf(false, true),
      current_request = nil,
      _compacting = false,
      tool_orchestrator = nil,
      messages = {},
      submitted = 0,
      add_buf_message = function(self, _data) end,
      add_message = function(self, _data) end,
      submit = function(self, _opts) self.submitted = self.submitted + 1 end,
    }
    _G.test_parent.current_request = {}
    local delivery = require("hive.tools.subagent.delivery")
    delivery.request_delivery(_G.test_parent, "task_xbuf", "XBUF BODY", false)
    vim.wait(200)

    -- The other chat finishes its turn; this parent's queued result must stay.
    require("codecompanion.utils").fire("ChatDone", { bufnr = _G.other_parent.bufnr })
    vim.wait(300)
  ]])
  expect.equality(parent_msgs(), 0, "a foreign ChatDone must not deliver this parent's result")
  expect.equality(child.lua_get("_G.test_parent.submitted"), 0, "a foreign ChatDone must not submit this parent")
  expect.equality(child.lua_get("#_G.other_parent.messages"), 0, "the other chat must not receive the result")

  -- The matching ChatDone must then deliver exactly one message.
  child.lua([[
    _G.test_parent.current_request = nil
  ]])
  fire_chat_done()
  wait_for(function()
    return parent_msgs() == 1
  end, "the matching ChatDone must deliver the queued result")
  expect.equality(true, child.lua_get("_G.test_parent.messages[1].content:find('XBUF BODY', 1, true) ~= nil") == true)
end

T["tools"]["blocking mode (async_delivery off) still calls output_cb exactly once at the end"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = false } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local task = require("hive.tools.task")
    local calls = {}

    task.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      tasks = {
        { subagent_type = "explorer", description = "Scan files", prompt = "Find key files" },
        { subagent_type = "analyzer", description = "Check diagnostics", prompt = "Find issues" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      call_count = #calls,
      first = calls[1],
      deliveries = #_G.deliveries,
    }
  ]=])

  expect.equality(result.call_count, 1, "blocking mode must call output_cb exactly once (at completion)")
  expect.equality(result.first.status, "success")
  expect.equality(true, result.first.data:find('<subagent_result agent="explorer"', 1, true) ~= nil)
  expect.equality(true, result.first.data:find('<subagent_result agent="analyzer"', 1, true) ~= nil)
  expect.equality(true, result.first.data:find("2 succeeded", 1, true) ~= nil)
  expect.equality(
    true,
    result.first.data:find("started in the background", 1, true) == nil,
    "blocking mode must not produce a dispatch marker"
  )
  expect.equality(result.deliveries, 0, "blocking mode must never use the delivery queue")
end

T["tools"]["multiple concurrent batches on one parent coexist and deliver in completion order"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })

    -- Capturing listener: batches stay pending until on_done is fired.
    local sub = require("hive.tools.subagent")
    sub.lifecycle.setup_listeners = function(args)
      _G.child_callbacks = _G.child_callbacks or {}
      _G.child_callbacks[args.child_bufnr] = args.callbacks
      _G.child_order = _G.child_order or {}
      table.insert(_G.child_order, args.child_bufnr)
      return args.child_bufnr + 1000
    end
  ]])
  local result = child.lua([=[
    local api = vim.api
    local task = require("hive.tools.task")
    local parent = { bufnr = api.nvim_create_buf(false, true) }
    local calls = {}

    -- Dispatch batch 1 on the parent (stays pending: no on_done fired yet).
    task.cmds[1]({ chat = parent }, {
      tasks = {
        { subagent_type = "explorer", description = "First batch", prompt = "a" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local batch1_id = calls[1].data:match("batch=(task_[%d_]+)")

    -- Dispatch batch 2 on the SAME parent.
    task.cmds[1]({ chat = parent }, {
      tasks = {
        { subagent_type = "explorer", description = "Second batch", prompt = "b" },
      },
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local batch2_id = calls[2].data:match("batch=(task_[%d_]+)")

    -- Complete batch 1 first, then batch 2.
    _G.child_callbacks[_G.child_order[1]].on_done({ data = { bufnr = _G.child_order[1] } })
    _G.child_callbacks[_G.child_order[2]].on_done({ data = { bufnr = _G.child_order[2] } })

    return {
      call_count = #calls,
      batch1 = batch1_id,
      batch2 = batch2_id,
    }
  ]=])

  expect.equality(result.call_count, 2, "each dispatch must release the orchestrator once")
  expect.equality(result.batch1 ~= nil, true, "first batch id must be present while both batches run")
  expect.equality(result.batch2 ~= nil, true, "second batch id must be present while both batches run")
  expect.equality(result.batch1 ~= result.batch2, true, "two batches must get distinct batch ids")

  -- Both batches delivered exactly once each, in completion order.
  expect.equality(child.lua_get("#_G.deliveries"), 2, "both batches must be delivered")
  expect.equality(
    child.lua_get("_G.deliveries[1].batch_id"),
    result.batch1,
    "delivery order must follow completion order"
  )
  expect.equality(child.lua_get("_G.deliveries[2].batch_id"), result.batch2)
end

return T
