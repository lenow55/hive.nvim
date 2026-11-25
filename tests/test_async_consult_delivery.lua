-- Tests for the consult tool's async_delivery option: non-blocking dispatch
-- (output_cb released immediately with a marker) and idle-gated delivery of
-- the consolidated consultation result to the parent chat through the shared
-- delivery module.
--
-- Mirrors tests/test_async_task_delivery.lua (MiniTest, child neovim,
-- -u scripts/minimal_init.lua, mocked subagent runtime with captured
-- listeners) and the POC tests/test_async_delivery.lua structure.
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
        package.loaded["hive.agents.registry"] = nil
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

        -- Stub registry so the consult tool schema can build its advisor
        -- enum/roster at require time and the tool resolves advisors.
        package.loaded["hive.agents.registry"] = {
          get = function(name)
            return {
              name = name,
              is_advisor = true,
              display_name = name:sub(1, 1):upper() .. name:sub(2),
              icon = "",
            }
          end,
          get_advisor_names = function()
            return { "sage", "security", "performance" }
          end,
          subagent_roster = function(_filter)
            return "- sage (Sage): test advisor"
          end,
        }
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["tools"] = new_set()

--- Inject the mocked subagent runtime. spawn_child returns a child chat +
--- bufnr; the default setup_listeners fires on_done synchronously, and a
--- second setup replaces it to capture callbacks per child bufnr in
--- _G.child_callbacks so tests can fire on_done manually.
local function inject_mocked_runtime()
  child.lua([=[
    package.loaded["hive.tools.consult"] = nil
    package.loaded["hive.tools.subagent"] = nil
    package.loaded["hive.tools.subagent.models"] = nil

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
        KEYMAP_HINTS = "]s next",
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
        spawn_child = function(_args)
          next_bufnr = next_bufnr + 1
          _G.last_child_bufnr = next_bufnr
          _G.child_calls = _G.child_calls or {}
          local rec = { added = 0, submitted = 0 }
          _G.child_calls[next_bufnr] = rec
          local child_chat = {
            bufnr = next_bufnr,
            status = "success",
            add_message = function(_self, _msg, _opts)
              rec.added = rec.added + 1
            end,
            submit = function(_self, _opts)
              rec.submitted = rec.submitted + 1
            end,
          }
          _G.last_child_chat = child_chat
          return child_chat, next_bufnr
        end,
        setup_listeners = function(args)
          _G.child_callbacks = _G.child_callbacks or {}
          _G.child_callbacks[args.child_bufnr] = args.callbacks
          return 1
        end,
        cleanup_listeners = function() end,
      },
      messages = {
        extract_result = function(_chat)
          return "Sage advice: do X"
        end,
      },
    }

    package.loaded["hive.tools.subagent.models"] = {
      detect_suspicious_fast_completion = function()
        return false, nil
      end,
    }

    package.loaded["hive.agents.hierarchy"] = {
      clear = function() end,
      set_status = function() end,
      start_timer = function() end,
      tool_started = function() end,
      tool_finished = function() end,
    }
  ]=])
end

--- Install a capture spy as the delivery module (dispatch/completion paths).
--- The spy records the tag_prefix so the consult tag can be asserted.
local function install_delivery_spy()
  child.lua([=[
    package.loaded["hive.tools.consult"] = nil
    local spy = {
      calls = {},
      request_delivery = function(chat, id, result_text, is_error, opts)
        table.insert(_G._delivery_spy.calls, {
          chat = chat,
          id = id,
          result_text = result_text,
          is_error = is_error,
          tag_prefix = opts and opts.tag_prefix,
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

T["tools"]["async dispatch releases output_cb immediately with the consult marker"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    local cmd_ret = consult.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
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
      child_bufnr = _G.last_child_bufnr,
    }
  ]=])

  expect.equality(result.cmd_ret, nil, "async cmds must use the async pattern (return nil)")
  expect.equality(result.call_count, 1, "output_cb must be released exactly once, at dispatch")
  expect.equality(result.first.status, "success", "dispatch marker must report success")
  local id = result.first.data:match("id=(consult_[%d_]+)")
  expect.equality(true, id ~= nil, "dispatch marker must contain id=consult_...")
  expect.equality(
    true,
    result.first.data:find("Consultation with Sage started in the background (id=" .. id .. ")", 1, true) ~= nil,
    "dispatch marker text must match the spec"
  )
  expect.equality(
    true,
    result.first.data:find("[consult_result id=" .. id .. "]", 1, true) ~= nil,
    "dispatch marker must name the delivery tag"
  )
  expect.equality(
    true,
    result.first.data:find("follow_up=true and consultation_id=" .. id, 1, true) ~= nil,
    "dispatch marker must explain the follow-up protocol"
  )
  expect.equality(result.deliveries, 0, "nothing may be delivered before the consultation completes")
  expect.equality(true, result.child_bufnr ~= nil, "the child chat must have been captured")
end

T["tools"]["async completion enqueues delivery with the consult tag"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })

    return {
      id = calls[1].data:match("id=(consult_[%d_]+)"),
      delivery_count = #_G.deliveries,
      delivery = _G.deliveries[1],
    }
  ]=])

  expect.equality(true, result.id ~= nil, "consultation id must be present in the marker")
  expect.equality(result.delivery_count, 1, "completion must enqueue exactly one delivery")
  expect.equality(result.delivery.id, result.id, "delivery must use the consultation id from the marker")
  expect.equality(
    true,
    result.delivery.result_text:find('<consultation_result id="' .. result.id, 1, true) ~= nil,
    "delivery must carry the consolidated result with the consultation id"
  )
  expect.equality(
    true,
    result.delivery.result_text:find("Sage advice: do X", 1, true) ~= nil,
    "delivery must carry the extracted advice"
  )
  expect.equality(result.delivery.is_error, false, "a successful consultation must not be flagged as error")
  expect.equality(result.delivery.tag_prefix, "[consult_result id=%s]", "delivery must use the consult tag pattern")
end

T["tools"]["real delivery module delivers the consult result when the parent is idle"] = function()
  inject_mocked_runtime()
  make_parent()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({ chat = _G.test_parent }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })
    require("codecompanion.utils").fire("ChatDone", { bufnr = _G.test_parent.bufnr })
    vim.wait(300) -- let the scheduled delivery callback run

    return {
      id = id,
      msg_count = #_G.test_parent.messages,
      msg0 = _G.test_parent.messages[1] and _G.test_parent.messages[1].content,
    }
  ]=])

  expect.equality(result.msg_count, 1, "one chat message must be delivered to the idle parent")
  expect.equality(
    true,
    result.msg0:find("[consult_result id=" .. result.id .. "]\n<consultation_result", 1, true) ~= nil,
    "delivered content must be the consult tag followed by the consolidated result"
  )
end

T["tools"]["consult delivery is queued while the parent is busy and delivered on ChatDone"] = function()
  inject_mocked_runtime()
  make_parent()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })

    -- Busy parent: the delivery must queue until ChatDone.
    _G.test_parent.current_request = {}
  ]])
  local result = child.lua([=[
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({ chat = _G.test_parent }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })
    _G.consultation_id = id
    return { id = id, queued = #_G.test_parent.messages }
  ]=])
  expect.equality(result.queued, 0, "nothing may be delivered while the parent is busy")

  child.lua([[
    _G.test_parent.current_request = nil
  ]])
  fire_chat_done()

  wait_for(function()
    return parent_msgs() == 1
  end, "ChatDone on an idle parent must deliver the queued consult result")
  expect.equality(
    true,
    child.lua_get(
      string.format(
        "(_G.test_parent.messages[1] ~= nil) and (_G.test_parent.messages[1].content:find('%s', 1, true) ~= nil)",
        "[consult_result id=" .. result.id
      )
    ) == true,
    "delivered message must carry the consult tag"
  )
  expect.equality(
    child.lua_get("require('hive.tools.subagent.delivery')._pending[_G.test_parent] == nil"),
    true,
    "the queue entry must be cleaned up after delivery"
  )
end

T["tools"]["follow-up after async delivery reuses the consultation id"] = function()
  inject_mocked_runtime()
  make_parent()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({ chat = _G.test_parent }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })
    require("codecompanion.utils").fire("ChatDone", { bufnr = _G.test_parent.bufnr })
    vim.wait(300)

    _G.first_messages = #_G.test_parent.messages
    return { id = id }
  ]=])
  expect.equality(child.lua_get("_G.first_messages"), 1, "the first result must have been delivered")

  local follow = child.lua(string.format(
    [=[
    local consult = require("hive.tools.consult")
    local calls = {}

    local cmd_ret = consult.cmds[1]({ chat = _G.test_parent }, {
      follow_up = true,
      consultation_id = "%s",
      question = "Follow-up question?",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    local rec = _G.child_calls and _G.child_calls[_G.last_child_bufnr]
    return {
      cmd_ret = cmd_ret,
      call_count = #calls,
      first = calls[1],
      child_added = rec and rec.added or -1,
      child_submitted = rec and rec.submitted or -1,
    }
  ]=],
    result.id
  ))

  expect.equality(follow.cmd_ret, nil, "async follow-up must use the async pattern (return nil)")
  expect.equality(follow.call_count, 1, "the follow-up must release the orchestrator once, at dispatch")
  expect.equality(follow.first.status, "success", "the follow-up dispatch marker must report success")
  expect.equality(
    true,
    follow.first.data:find("Follow-up with Sage started in the background (id=" .. result.id, 1, true) ~= nil,
    "follow-up marker must name the same consultation id"
  )
  expect.equality(follow.child_added, 1, "the follow-up must reach the child chat via add_message")
  expect.equality(follow.child_submitted, 1, "the follow-up must submit the child chat")

  local second = child.lua([=[
    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })
    require("codecompanion.utils").fire("ChatDone", { bufnr = _G.test_parent.bufnr })
    vim.wait(300)

    return {
      total = #_G.test_parent.messages,
      msg2 = _G.test_parent.messages[2] and _G.test_parent.messages[2].content,
    }
  ]=])

  expect.equality(second.total, 2, "the follow-up completion must be delivered as the second message")
  expect.equality(
    true,
    second.msg2:find("[consult_result id=" .. result.id .. "]", 1, true) ~= nil,
    "the second delivery must reuse the same consultation id"
  )
end

T["tools"]["follow-up during an in-progress async consultation is rejected"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    -- The orchestrator re-invokes the tool on the SAME chat buffer.
    local parent = { bufnr = api.nvim_create_buf(false, true) }

    consult.cmds[1]({ chat = parent }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    -- The consultation is still running: a follow-up must be rejected.
    local ret = consult.cmds[1]({ chat = parent }, {
      follow_up = true,
      consultation_id = id,
      question = "Too soon?",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    return {
      id = id,
      ret = ret,
      call_count = #calls,
      deliveries = #_G.deliveries,
    }
  ]=])

  expect.equality(true, type(result.ret) == "table", "an in-progress follow-up must return an error table")
  expect.equality(result.ret.status, "error", "an in-progress follow-up must be an error")
  expect.equality(
    true,
    result.ret.data:find("still in progress", 1, true) ~= nil,
    "the error message must say the consultation is still in progress"
  )
  expect.equality(result.call_count, 1, "the rejected follow-up must not trigger another output_cb call")
  expect.equality(result.deliveries, 0, "no delivery must happen while the consultation is in progress")
  expect.equality(
    child.lua_get(
      "_G.child_calls and _G.child_calls[_G.last_child_bufnr] and _G.child_calls[_G.last_child_bufnr].added or 0"
    ),
    0,
    "the rejected follow-up must not message the child chat"
  )
end

T["tools"]["async error completion is delivered with is_error"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    -- Simulate a failed child turn: consult's on_done reads child_chat.status.
    _G.last_child_chat.status = "error"
    local cbs = _G.child_callbacks[_G.last_child_bufnr]
    cbs.on_done({ data = { bufnr = _G.last_child_bufnr } })

    return {
      id = calls[1].data:match("id=(consult_[%d_]+)"),
      delivery_count = #_G.deliveries,
      delivery = _G.deliveries[1],
    }
  ]=])

  expect.equality(result.delivery_count, 1, "a failed consultation must still enqueue a delivery")
  expect.equality(result.delivery.is_error == true, true, "the delivery must be flagged as an error")
end

T["tools"]["a closed parent buffer drops the consult delivery cleanly"] = function()
  inject_mocked_runtime()
  make_parent()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })

    -- Busy parent: the delivery must queue (arming the augroup) before the
    -- buffer is closed.
    _G.test_parent.current_request = {}
  ]])
  local result = child.lua([=[
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({ chat = _G.test_parent }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })
    vim.wait(200)
    local delivery = require("hive.tools.subagent.delivery")
    _G.armed = #vim.api.nvim_get_autocmds({ group = "HiveTaskDelivery:" .. _G.test_parent.bufnr })
    return { id = id }
  ]=])
  expect.equality(
    child.lua_get([[_G.armed]]),
    2,
    "BufWipeout and ChatDone listeners must be armed while a result is pending"
  )

  child.lua([[
    local bufnr = _G.test_parent.bufnr
    vim.api.nvim_buf_delete(bufnr, { force = true })
    vim.wait(300) -- allow the scheduled augroup cleanup to run
    local delivery = require("hive.tools.subagent.delivery")
    local ok, acmds = pcall(function()
      return vim.api.nvim_get_autocmds({ group = "HiveTaskDelivery:" .. bufnr })
    end)
    -- A deleted augroup is invalid to query -> treat as "0 remaining".
    _G.group_left = (ok and #acmds) or 0
    _G.pending_left = delivery._pending[_G.test_parent] == nil
    _G.drop_ok = pcall(function()
      delivery.request_delivery(_G.test_parent, "consult_after", "LATE BODY", false)
    end)
  ]])
  expect.equality(child.lua_get([[_G.group_left]]), 0, "the delivery augroup must self-clean on BufWipeout")
  expect.equality(child.lua_get([[_G.pending_left]]), true, "queued results must be dropped")
  expect.equality(child.lua_get([[_G.drop_ok]]), true, "delivery for a dead buffer must not error")
  expect.equality(parent_msgs(), 0, "nothing may be delivered to a dead buffer")
end

T["tools"]["blocking mode (async_delivery off) keeps the 1:1 blocking behavior"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = false } })
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })

    local at_dispatch = #calls

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })

    return {
      at_dispatch = at_dispatch,
      call_count = #calls,
      first = calls[1],
      deliveries = #_G.deliveries,
    }
  ]=])

  expect.equality(result.at_dispatch, 0, "blocking mode must NOT release output_cb at dispatch")
  expect.equality(result.call_count, 1, "blocking mode must call output_cb exactly once (at completion)")
  expect.equality(result.first.status, "success")
  expect.equality(
    true,
    result.first.data:find('<consultation_result id="', 1, true) ~= nil,
    "blocking mode must deliver the consolidated result via output_cb"
  )
  expect.equality(
    true,
    result.first.data:find("started in the background", 1, true) == nil,
    "blocking mode must not produce a dispatch marker"
  )
  expect.equality(result.deliveries, 0, "blocking mode must never use the delivery queue")
end

T["tools"]["status/timers are untouched in async mode"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })

    -- Flags on the mocked status module: the dispatch marker must not clear
    -- the status, and completion must clear it (after delay) as before.
    local sub = require("hive.tools.subagent")
    _G.status_flags = { rendered = false, cleared = false, cleared_after_delay = false }
    sub.status.render = function()
      _G.status_flags.rendered = true
    end
    sub.status.clear = function()
      _G.status_flags.cleared = true
    end
    sub.status.clear_after_delay = function()
      _G.status_flags.cleared_after_delay = true
    end
  ]])
  local result = child.lua([=[
    local api = vim.api
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({
      chat = { bufnr = api.nvim_create_buf(false, true) },
    }, {
      advisor_type = "sage",
      question = "Q?",
      description = "D",
    }, {
      output_cb = function(res)
        calls[#calls + 1] = res
      end,
    })
    local id = calls[1].data:match("id=(consult_[%d_]+)")

    _G.after_dispatch = {
      cleared = _G.status_flags.cleared,
      cleared_after_delay = _G.status_flags.cleared_after_delay,
    }

    _G.child_callbacks[_G.last_child_bufnr].on_done({ data = { bufnr = _G.last_child_bufnr } })

    return {
      id = id,
      after_dispatch = _G.after_dispatch,
      cleared = _G.status_flags.cleared,
      cleared_after_delay = _G.status_flags.cleared_after_delay,
    }
  ]=])

  expect.equality(result.after_dispatch.cleared, false, "the dispatch marker must not clear the status")
  expect.equality(result.after_dispatch.cleared_after_delay, false, "the dispatch marker must not clear-after-delay")
  expect.equality(result.cleared_after_delay == true, true, "completion must still clear the status (after delay)")
end

return T
