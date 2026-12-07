-- Tests for T-05:
--   * per-child async result delivery (each completed child delivers its own
--     [task_result batch=X agent=N] message; the last one closes the batch)
--   * interrupt grace window on manual stop / API error, with user resume via
--     CodeCompanionChatSubmitted on the child chat, and — as the reliable
--     fallback — via CodeCompanionRequestStarted (any real request of the child)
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

    -- Faithful-enough child chat: the real Chat exposes add_callback /
    -- remove_callback (hive uses on_completed to capture the pre-reset
    -- status, because the core resets chat.status to "" before ChatDone).
    local function make_child_chat(bufnr)
      -- The grace re-arm autocmds are registered with `buffer = child_bufnr`,
      -- which requires a VALID buffer — the mock's fixed 501/502 ids are not
      -- real buffers. Top the sequential allocation up to bufnr so the
      -- registration succeeds (the tests fire the callbacks directly via the
      -- child_state.*_cb hooks, the real buffer is never edited).
      while not vim.api.nvim_buf_is_valid(bufnr) do
        vim.api.nvim_create_buf(false, true)
      end
      local chat = {
        bufnr = bufnr,
        status = "success",
        current_request = nil,
        callbacks = {},
        stop = function() end,
        add_callback = function(self, event, callback)
          self.callbacks[event] = self.callbacks[event] or {}
          table.insert(self.callbacks[event], callback)
          return self
        end,
        remove_callback = function(self, event, callback)
          local list = self.callbacks[event]
          if list then
            for i = #list, 1, -1 do
              if list[i] == callback then table.remove(list, i) end
            end
          end
          return self
        end,
      }
      return chat
    end

    lifecycle.spawn_child = function(args)
      next_bufnr = next_bufnr + 1
      local child_chat = make_child_chat(next_bufnr)
      _G.mock_chats = _G.mock_chats or {}
      _G.mock_chats[next_bufnr] = child_chat
      -- Mirror production: a spawned child has a running hierarchy session.
      hierarchy.create_session({
        bufnr = next_bufnr,
        parent_bufnr = args.parent_chat and args.parent_chat.bufnr,
        agent_name = args.agent_name,
        agent_type = "subagent",
        description = args.description or "",
        hidden = true,
      })
      hierarchy.start_timer(next_bufnr)
      return child_chat, next_bufnr
    end

    -- Capturing listener: children stay pending until the test fires
    -- callbacks. _G.spawned[<child_bufnr>] holds the callback table plus the
    -- owning batch (recovered via the _all_active test hook: setup runs
    -- right after the batch stored the child chat). The task module is
    -- resolved at call time because the dispatch may load a fresh task
    -- instance whose _active_batches the batch is stored in.
    lifecycle.setup_listeners = function(args)
      local batch
      local all_active = require("hive.tools.task")._all_active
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
        KEYMAP_HINTS = "]s next · [s prev · ]p parent",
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

T["tools"]["interrupt_grace_ms defaults to 120000 and is overridable via setup"] = function()
  local result = child.lua([[
    local config = require("hive.config")
    local def = config.get().tools.interrupt_grace_ms
    config.setup({ tools = { interrupt_grace_ms = 250 } })
    local ovr = config.get().tools.interrupt_grace_ms
    config.setup({ tools = { interrupt_grace_ms = 0 } })
    local off = config.get().tools.interrupt_grace_ms
    return { def = def, ovr = ovr, off = off }
  ]])
  expect.equality(result.def, 120000, "default interrupt_grace_ms must be 120000")
  expect.equality(result.ovr, 250, "setup must override interrupt_grace_ms")
  expect.equality(result.off, 0, "setup must allow 0 (grace disabled)")
end

T["tools"]["grace_rearm_debounce_ms defaults to 10000 and is overridable via setup"] = function()
  local result = child.lua([[
    local config = require("hive.config")
    local def = config.get().tools.grace_rearm_debounce_ms
    config.setup({ tools = { grace_rearm_debounce_ms = 100 } })
    local ovr = config.get().tools.grace_rearm_debounce_ms
    config.setup({ tools = { grace_rearm_debounce_ms = 0 } })
    local off = config.get().tools.grace_rearm_debounce_ms
    return { def = def, ovr = ovr, off = off }
  ]])
  expect.equality(result.def, 10000, "default grace_rearm_debounce_ms must be 10000")
  expect.equality(result.ovr, 100, "setup must override grace_rearm_debounce_ms")
  expect.equality(result.off, 0, "setup must allow 0 (no debounce)")
end

T["tools"]["async: grace on manual stop — batch stays pending, grace armed, expiry delivers error"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local armed = child.lua([[
    local s = _G.spawned[501]
    local st = s.batch.child_states[501]
    return {
      pending = s.batch.pending,
      in_grace = st.in_grace,
      deadline_set = st.grace_deadline ~= nil,
    }
  ]])
  expect.equality(armed.pending, 2, "stopped child must NOT complete the batch (pending unchanged)")
  expect.equality(armed.in_grace, true, "ChatStopped must arm the grace window (async mode)")
  expect.equality(armed.deadline_set, true, "grace_deadline must be set when grace is armed")
  expect.equality(parent_msgs(), 0, "nothing may be delivered while grace is running")

  -- The scheduled ChatDone(stopped) from Chat:stop() arrives next. In the
  -- core, stop() clears current_request and keeps status "cancelling"
  -- (read before the ChatDone reset): on_done must ABSORB it — no completion,
  -- no second grace.
  child.lua([[
    _G.spawned[501].chat.status = "cancelling"
  ]])
  fire_child("on_done", 501)
  local absorbed = child.lua([[
    local s = _G.spawned[501]
    return {
      pending = s.batch.pending,
      in_grace = s.batch.child_states[501].in_grace,
    }
  ]])
  expect.equality(absorbed.pending, 2, "stale ChatDone(stopped) after stop must not complete the child")
  expect.equality(absorbed.in_grace, true, "grace must survive the scheduled ChatDone(stopped)")
  expect.equality(parent_msgs(), 0, "the absorbed ChatDone must not deliver anything")

  -- Without a resume, the grace window (250ms) expires -> per-child error.
  vim.wait(600)
  local expired = child.lua([[
    local s = _G.spawned[501]
    return {
      pending = s.batch.pending,
      in_grace = s.batch.child_states[501].in_grace,
    }
  ]])
  expect.equality(expired.pending, 1, "grace expiry must complete the interrupted child with an error")
  expect.equality(expired.in_grace, false, "grace must be cleared after expiry")
  expect.equality(parent_msgs(), 1, "grace expiry must deliver the per-child error")
  local text = parent_msg(1)
  expect.equality(
    true,
    text:find("was interrupted (stopped or API error) and not resumed within 0s", 1, true) ~= nil,
    "grace-expiry text must state the interrupt and the actual grace bound (250ms -> 0s), got: " .. text
  )
  expect.equality(true, text:find("Re-dispatch the task if needed", 1, true) ~= nil)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "grace-expiry delivery must be flagged [ERROR]")
  expect.equality(
    true,
    text:find("Batch complete", 1, true) == nil,
    "the other child is still running: no batch-complete line yet"
  )

  -- The second child still completes normally and closes the batch.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "second child must deliver its own result")
  expect.equality(child.lua_get("_G.spawned[502].batch.pending"), 0, "the batch must close on the last child")
  local last = parent_msg(2)
  expect.equality(
    true,
    last:find("Batch complete: 1 succeeded, 1 failed", 1, true) ~= nil,
    "batch-complete line must reflect one success and one interrupted failure, got: " .. last
  )
end

T["tools"]["async: resume (ChatSubmitted) cancels the grace and the child finishes normally"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "grace must be armed after stop"
  )

  -- The user re-submits the child chat: CodeCompanionChatSubmitted fires.
  fire_child("on_resumed", 501)
  local resumed = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline = st.grace_deadline,
      pending = _G.spawned[501].batch.pending,
    }
  ]])
  expect.equality(resumed.in_grace, false, "ChatSubmitted must cancel the grace window")
  expect.equality(resumed.deadline, nil, "grace_deadline must be cleared on resume")
  expect.equality(resumed.pending, 2, "resume must not complete the batch")
  expect.equality(parent_msgs(), 0, "resume must not deliver anything")

  -- A second interrupt on the same still-running child must arm a fresh
  -- grace (repeatable, no counter), and resume must cancel it again.
  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "a later stop on a running child must arm a fresh grace window (repeatable)"
  )
  fire_child("on_resumed", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    false,
    "the second resume must cancel the second grace window"
  )

  -- The child now finishes normally (the resumed request's ChatDone).
  fire_child("on_done", 501)
  expect.equality(child.lua_get("_G.spawned[501].batch.pending"), 1, "resumed child must complete with its result")
  expect.equality(parent_msgs(), 1, "the resumed child must deliver its per-child result")
  local text = parent_msg(1)
  expect.equality(true, text:find("Result from 501", 1, true) ~= nil, "delivery must carry the child's result")
  expect.equality(true, text:find("<subagent_result", 1, true) ~= nil)
  expect.equality(true, text:find("[ERROR]", 1, true) == nil, "a resumed + completed child is a success")
  expect.equality(true, text:find("Batch complete", 1, true) == nil, "not the last child: no batch-close line")
end

T["tools"]["async: RequestStarted during grace cancels the window (the reliable resume signal)"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "grace must be armed after stop"
  )

  -- The child chat puts a REAL request on the wire: the user's re-submit, or
  -- the agent loop's auto-continuation of a tool that survived the stop.
  -- ChatSubmitted is not guaranteed on that path (submit's early returns), so
  -- CodeCompanionRequestStarted — which carries the child bufnr and fires on
  -- every real request — must close the window.
  fire_child("on_request_started", 501)
  local after = child.lua([[
    local s = _G.spawned[501]
    local st = s.batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline = st.grace_deadline,
      timer_gone = st.grace_timer == nil,
      was_stopped = st.was_stopped,
      pending = s.batch.pending,
    }
  ]])
  expect.equality(after.in_grace, false, "RequestStarted must cancel the grace window")
  expect.equality(after.deadline, nil, "grace_deadline must be cleared on a RequestStarted resume")
  expect.equality(after.timer_gone, true, "the grace timer must be stopped")
  expect.equality(after.was_stopped, false, "the interrupt bookkeeping must be closed")
  expect.equality(after.pending, 2, "a resume must not complete the batch")
  expect.equality(parent_msgs(), 0, "a resume must not deliver anything")

  -- The in-flight request finishes: the child delivers its own result, not the
  -- grace-expiry [ERROR] and not a late delivery (the T-12 symptom).
  fire_child("on_done", 501)
  expect.equality(child.lua_get("_G.spawned[501].batch.pending"), 1, "the resumed child must complete")
  expect.equality(parent_msgs(), 1, "exactly one delivery")
  local text = parent_msg(1)
  expect.equality(true, text:find("Result from 501", 1, true) ~= nil, "delivery must carry the child's result")
  expect.equality(true, text:find("[ERROR]", 1, true) == nil, "a resumed child must not be an error delivery")
end

T["tools"]["async: RequestStarted outside grace is a no-op"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- RequestStarted also arrives on the initial spawn submit and on every
  -- agent-loop turn while the child runs normally: none of that may touch the
  -- (closed) interrupt state or deliver anything.
  fire_child("on_request_started", 501)
  fire_child("on_request_started", 501)
  local state = child.lua([[
    local s = _G.spawned[501]
    local st = s.batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline = st.grace_deadline,
      pending = s.batch.pending,
    }
  ]])
  expect.equality(state.in_grace, false, "RequestStarted outside grace must not open a window")
  expect.equality(state.deadline, nil, "no grace deadline may exist outside a window")
  expect.equality(state.pending, 2, "the batch must stay untouched")
  expect.equality(parent_msgs(), 0, "nothing may be delivered")

  -- A later stop still arms a fresh window, which RequestStarted then closes.
  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "the window must arm after a normal stop"
  )
  fire_child("on_request_started", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    false,
    "RequestStarted must close the window armed by the stop"
  )
end

T["tools"]["async: a second stop while the grace window is open keeps the window"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "grace must be armed after the first stop"
  )

  -- The window is still OPEN and the user stops the same child again (W2 of the
  -- T-12 run: three stops in a row). enter_grace reports "this interrupt is
  -- covered by a grace window" and must NOT be read as "grace disabled": the
  -- on_stopped fallback would fail a child that is still inside its window.
  fire_child("on_stopped", 501)
  local state = child.lua([[
    local s = _G.spawned[501]
    local st = s.batch.child_states[501]
    return {
      in_grace = st.in_grace,
      pending = s.batch.pending,
      session_status = require("hive.agents.hierarchy").get_session(501).status,
    }
  ]])
  expect.equality(state.in_grace, true, "the live window must survive a repeated stop")
  expect.equality(state.pending, 2, "a repeated stop must not complete the task")
  expect.equality(state.session_status, "running", "a repeated stop must not fail the child")
  expect.equality(parent_msgs(), 0, "a repeated stop must not deliver anything")

  -- The window still behaves normally afterwards: a resume closes it.
  fire_child("on_resumed", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    false,
    "the resume after a repeated stop must still cancel the window"
  )
end

T["tools"]["async: grace on API error — pre-reset on_completed(status=error) arms grace; expiry delivers error"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- VPN-style failure, modeled with the REAL core sequence (init.lua):
  -- on_error sets status="error"; done() -> finish() captures the status,
  -- dispatches on_completed {status="error"} (pre-reset), THEN
  -- ready_for_input() resets status to "", THEN fires ChatDone. So by the
  -- time on_done runs, chat.status is already "" — hive must rely on the
  -- on_completed capture, not on chat.status.
  child.lua([[
    local chat = _G.spawned[501].chat
    chat.status = "error"
    for _, cb in ipairs(chat.callbacks.on_completed or {}) do
      cb(chat, { status = "error", error = "network down" })
    end
    chat.status = ""
  ]])
  fire_child("on_done", 501)
  local armed = child.lua([[
    local s = _G.spawned[501]
    local st = s.batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline_set = st.grace_deadline ~= nil,
      pending = s.batch.pending,
    }
  ]])
  expect.equality(armed.in_grace, true, "API-error ChatDone must arm the grace window (async mode)")
  expect.equality(armed.deadline_set, true, "grace_deadline must be set on API error")
  expect.equality(armed.pending, 2, "API error must not complete the batch immediately")
  expect.equality(parent_msgs(), 0, "nothing may be delivered while grace is running")

  -- No resume: grace expires -> per-child error delivery.
  vim.wait(600)
  expect.equality(child.lua_get("_G.spawned[501].batch.pending"), 1, "grace expiry must complete the errored child")
  expect.equality(parent_msgs(), 1, "grace expiry must deliver the per-child error")
  local text = parent_msg(1)
  expect.equality(
    true,
    text:find("was interrupted (stopped or API error) and not resumed within 0s", 1, true) ~= nil,
    "grace-expiry text must cover the API-error case too, got: " .. text
  )
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil)

  -- The batch still closes when the other child finishes.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "the second child must deliver its own result")
  expect.equality(child.lua_get("_G.spawned[502].batch.pending"), 0, "the batch must close on the last child")
  expect.equality(
    true,
    parent_msg(2):find("Batch complete: 1 succeeded, 1 failed", 1, true) ~= nil,
    "batch-complete line must reflect the mixed outcome"
  )
end

T["tools"]["async: ChatDone(status=success) during grace delivers the real result"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  local result = dispatch_batch("explorer", "analyzer")
  local batch_id = result.dispatch.data:match("batch=(task_[%d_]+)")
  expect.equality(true, batch_id ~= nil, "dispatch marker must contain batch=<id>")

  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace"),
    true,
    "grace must be armed after stop"
  )

  -- The user's resumed request GENUINELY finishes while the window runs:
  -- the core captures the pre-reset status via on_completed, resets
  -- chat.status to "", then fires ChatDone. The real result must not be
  -- lost to the grace window.
  child.lua([[
    local chat = _G.spawned[501].chat
    chat.status = "success"
    for _, cb in ipairs(chat.callbacks.on_completed or {}) do
      cb(chat, { status = "success" })
    end
    chat.status = ""
  ]])
  fire_child("on_done", 501)
  local delivered = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      pending = _G.spawned[501].batch.pending,
      in_grace = st.in_grace,
      rearm_aug = st.rearm_aug,
    }
  ]])
  expect.equality(delivered.pending, 1, "a success ChatDone during grace must complete the child")
  expect.equality(delivered.in_grace, false, "a real result must cancel the grace window")
  expect.equality(delivered.rearm_aug, nil, "cancelling the grace must remove the re-arm augroup")
  expect.equality(parent_msgs(), 1, "the real result must be delivered as its own per-child message")
  local text = parent_msg(1)
  expect.equality(
    true,
    text:find("Result from 501", 1, true) ~= nil,
    "the delivery must carry the child's real result, got: " .. text
  )
  expect.equality(
    #{ text:gmatch("<subagent_result") },
    1,
    "the delivery must carry exactly one <subagent_result> block"
  )
  expect.equality(
    true,
    text:find("[task_result batch=" .. batch_id .. " agent=explorer]", 1, true) ~= nil,
    "the delivery must carry the per-child tag, got: " .. text
  )
  expect.equality(true, text:find("[ERROR]", 1, true) == nil, "a success during grace is not [ERROR]")
  expect.equality(
    true,
    text:find("late — the child finished after the grace expiry", 1, true) == nil,
    "an in-grace delivery must NOT be flagged late, got: " .. text
  )
  expect.equality(true, text:find("Batch complete", 1, true) == nil, "not the last child: no batch-close line")

  -- The other child finishes normally: the batch closes all-success.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "the last child must deliver its own result")
  expect.equality(child.lua_get("_G.spawned[502].batch.pending"), 0, "the batch must close on the last child")
  expect.equality(
    true,
    parent_msg(2):find("Batch complete: 2 succeeded, 0 failed", 1, true) ~= nil,
    "the batch must close with both children succeeded, got: " .. parent_msg(2)
  )
end

T["tools"]["async: ChatDone(status=error) during grace re-arms the window (repeatable grace)"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local deadline_after_stop = child.lua_get("_G.spawned[501].batch.child_states[501].grace_deadline")
  expect.equality(true, deadline_after_stop ~= nil, "grace_deadline must be set after the stop")

  -- A NEW API error lands while the window runs (the network drops again
  -- mid-resume): the window must be RE-ARMED — repeatable grace.
  child.lua([[
    local chat = _G.spawned[501].chat
    chat.status = "error"
    for _, cb in ipairs(chat.callbacks.on_completed or {}) do
      cb(chat, { status = "error", error = "network down again" })
    end
    chat.status = ""
  ]])
  fire_child("on_done", 501)
  local rearmed = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline = st.grace_deadline,
      pending = _G.spawned[501].batch.pending,
    }
  ]])
  expect.equality(rearmed.in_grace, true, "a new error during grace must keep the window armed")
  expect.equality(true, rearmed.deadline > deadline_after_stop, "a new error during grace must extend grace_deadline")
  expect.equality(rearmed.pending, 2, "the error during grace must not complete the child")
  expect.equality(parent_msgs(), 0, "the error during grace must not deliver anything")

  -- No resume: the RE-ARMED window expires -> the expiry error is
  -- delivered exactly once.
  vim.wait(600)
  local expired = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      pending = _G.spawned[501].batch.pending,
      in_grace = st.in_grace,
    }
  ]])
  expect.equality(expired.pending, 1, "the re-armed window must still expire and fail the child")
  expect.equality(expired.in_grace, false, "grace must be cleared after the re-armed window expires")
  expect.equality(parent_msgs(), 1, "the expiry error must be delivered exactly once")
  local text = parent_msg(1)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "the expiry error must be flagged [ERROR]")
  expect.equality(
    true,
    text:find("was interrupted (stopped or API error) and not resumed within 0s", 1, true) ~= nil,
    "the expiry text must state the interrupt, got: " .. text
  )

  -- The batch still closes via the other child.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "the second child must deliver its own result")
  expect.equality(child.lua_get("_G.spawned[502].batch.pending"), 0, "the batch must close on the last child")
  expect.equality(
    true,
    parent_msg(2):find("Batch complete: 1 succeeded, 1 failed", 1, true) ~= nil,
    "the batch must close with one success and one failure"
  )
end

T["tools"]["async: stale ChatDone after resume (in-flight request) is dropped"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  fire_child("on_resumed", 501)
  -- The user's resume created a new in-flight request. The OLD request's
  -- ChatDone can still arrive: it must be dropped (current_request ~= nil),
  -- not delivered as a result for the interrupted turn.
  child.lua([[
    _G.spawned[501].chat.current_request = {}
  ]])
  fire_child("on_done", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    2,
    "a stale ChatDone from the interrupted request must not complete the child"
  )
  expect.equality(parent_msgs(), 0, "a stale ChatDone must not be delivered")

  -- The REAL completion of the resumed request arrives: normal delivery.
  child.lua([[
    _G.spawned[501].chat.current_request = nil
  ]])
  fire_child("on_done", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    1,
    "the resumed request's own ChatDone must complete the child"
  )
  expect.equality(parent_msgs(), 1, "exactly one delivery (the real one)")
  expect.equality(true, parent_msg(1):find("Result from 501", 1, true) ~= nil)
end

T["tools"]["async: status block shows 'Interrupted — resume within Ns' while in grace"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local status_text = child.lua([[
    local batch = _G.spawned[501].batch
    return batch:build_status_text("-")
  ]])
  expect.equality(
    true,
    status_text:find("Interrupted — resume within", 1, true) ~= nil,
    "grace child must show the interrupt countdown line, got: " .. status_text
  )
  expect.equality(
    true,
    status_text:match("Interrupted — resume within (%d+)s") ~= nil,
    "the countdown must carry a number of seconds"
  )

  -- Grace cleared (via resume) -> the line must be gone again.
  fire_child("on_resumed", 501)
  local after = child.lua([[
    local batch = _G.spawned[501].batch
    return batch:build_status_text("-")
  ]])
  expect.equality(
    true,
    after:find("Interrupted — resume within", 1, true) == nil,
    "after resume the interrupt line must disappear, got: " .. after
  )
end

T["tools"]["blocking mode: ChatStopped is an immediate error (no grace), consolidated callback unchanged"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = false } })
  ]])
  make_parent()
  -- Blocking dispatch: capture the final consolidated callback payload.
  local result = child.lua([[
    local api = vim.api
    local task = require("hive.tools.task")
    _G.blocking_cb = { called = false }

    task.cmds[1]({
      chat = _G.test_parent,
    }, {
      tasks = {
        { subagent_type = "explorer", description = "First task", prompt = "do a" },
        { subagent_type = "analyzer", description = "Second task", prompt = "do b" },
      },
    }, {
      output_cb = function(res)
        _G.blocking_cb.called = true
        _G.blocking_cb.res = res
      end,
    })
    return { child_count = vim.tbl_count(_G.spawned) }
  ]])
  expect.equality(result.child_count, 2, "two children must spawn")
  expect.equality(child.lua_get("_G.blocking_cb.called"), false, "blocking callback must not fire while children run")

  fire_child("on_stopped", 501)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].in_grace == false"),
    true,
    "blocking mode must not arm the grace window"
  )
  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    1,
    "blocking: the stopped child completes the batch slot immediately"
  )
  expect.equality(parent_msgs(), 0, "blocking mode must never use the delivery queue")

  -- The blocking callback fires when the last child completes.
  fire_child("on_done", 502)
  local final = child.lua([[
    return {
      called = _G.blocking_cb.called,
      status = _G.blocking_cb.res and _G.blocking_cb.res.status,
      data = _G.blocking_cb.res and _G.blocking_cb.res.data,
      pending = _G.spawned[502].batch.pending,
    }
  ]])
  expect.equality(final.pending, 0, "blocking batch must still close on the last child")
  expect.equality(final.called, true, "blocking output_cb must fire exactly once at the end")
  expect.equality(final.status, "error", "a stopped child must make the batch an error")
  expect.equality(true, final.data:find("was stopped before completion", 1, true) ~= nil, "legacy stop text kept")
  expect.equality(
    true,
    final.data:find("Batch completed: 1 succeeded, 1 failed", 1, true) ~= nil,
    "consolidated closing line unchanged"
  )
  expect.equality(true, final.data:find('<subagent_result agent="', 1, true) ~= nil, "consolidated blocks unchanged")
  expect.equality(parent_msgs(), 0, "blocking mode must never use the delivery queue")
end

T["tools"]["async: notify on grace arming and on expiry"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })

    -- Capture hive's notify: task.lua requires it at load time, and the
    -- delivery spy re-loads task.lua on dispatch, so the module cached here
    -- is the very upvalue task.lua will bind to.
    _G.notified = {}
    package.loaded["hive.utils.notify"] = function(msg, level)
      table.insert(_G.notified, { msg = msg, level = level })
    end
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local arm = child.lua([[
    return {
      count = #_G.notified,
      msg = _G.notified[1] and _G.notified[1].msg,
      level = _G.notified[1] and _G.notified[1].level,
    }
  ]])
  expect.equality(arm.count, 1, "arming the grace window must notify once")
  expect.equality(
    true,
    (arm.msg or ""):find("interrupted", 1, true) ~= nil,
    "arm notify must mention the interrupt, got: " .. tostring(arm.msg)
  )
  expect.equality(
    true,
    (arm.msg or ""):find("grace window", 1, true) ~= nil,
    "arm notify must mention the grace window, got: " .. tostring(arm.msg)
  )
  expect.equality(arm.level, vim.log.levels.WARN, "arm notify must be WARN")

  -- No resume: the grace window (250ms) expires -> one more notify.
  vim.wait(600)
  local exp = child.lua([[
    return {
      count = #_G.notified,
      msg = _G.notified[2] and _G.notified[2].msg,
      level = _G.notified[2] and _G.notified[2].level,
    }
  ]])
  expect.equality(exp.count, 2, "grace expiry must notify once (arm + expiry)")
  expect.equality(
    true,
    (exp.msg or ""):find("grace expired", 1, true) ~= nil,
    "expiry notify must say the grace expired, got: " .. tostring(exp.msg)
  )
  expect.equality(exp.level, vim.log.levels.WARN, "expiry notify must be WARN")
  expect.equality(parent_msgs(), 1, "grace expiry still delivers the per-child error")

  -- For cleanliness: the child neovim dies after the case, but reset anyway.
  child.lua([[
    package.loaded["hive.utils.notify"] = nil
  ]])
end

T["tools"]["async: late delivery — child finishing after grace expiry is not lost"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  vim.wait(600)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].late_cb ~= nil"),
    true,
    "grace expiry must arm the one-shot late listener"
  )
  expect.equality(parent_msgs(), 1, "the grace-expiry error is the first delivery")
  expect.equality(true, parent_msg(1):find("[ERROR]", 1, true) ~= nil, "grace-expiry delivery is flagged [ERROR]")

  -- The child's interrupted request really finishes in its own chat AFTER
  -- the batch moved on: its (real) CodeCompanionChatDone reaches the
  -- late listener through the test hook.
  child.lua([[
    _G.mock_chats[501].status = "success"
    local st = _G.spawned[501].batch.child_states[501]
    st.late_cb({ data = { bufnr = 501 } })
  ]])
  expect.equality(parent_msgs(), 2, "the late completion must deliver a second message")
  local late = parent_msg(2)
  expect.equality(
    true,
    late:find("late — the child finished after the grace expiry", 1, true) ~= nil,
    "late delivery must carry the late marker, got: " .. late
  )
  expect.equality(
    true,
    late:find("<subagent_result", 1, true) ~= nil,
    "late delivery must carry a <subagent_result> block"
  )
  expect.equality(true, late:find("Result from 501", 1, true) ~= nil, "late delivery must carry the child's result")
  expect.equality(true, late:find("[ERROR]", 1, true) == nil, "a late completion is a success, not [ERROR]")
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].late_delivered"),
    true,
    "late delivery must be marked delivered"
  )
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].late_aug == nil"),
    true,
    "the one-shot late listener must remove its own augroup after firing"
  )

  -- A repeated ChatDone (resend/stop) must be a no-op: no second late delivery.
  child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    st.late_cb({ data = { bufnr = 501 } })
  ]])
  expect.equality(parent_msgs(), 2, "a repeated late_cb call must not deliver again (one-shot)")
end

T["tools"]["async: user activity in the child chat re-arms the grace window"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  -- Debounce is read at re-arm time (set right after dispatch, before
  -- on_stopped): 100ms so the test cadence stays fast.
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250, grace_rearm_debounce_ms = 100 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local armed = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return { in_grace = st.in_grace, rearm_cb = st.rearm_cb ~= nil }
  ]])
  expect.equality(armed.in_grace, true, "grace must be armed after stop")
  expect.equality(armed.rearm_cb, true, "grace arming must store the user-activity re-arm callback")

  -- A keystroke past the debounce (measured from the arm, which set
  -- last_rearm_at) must extend the deadline from now.
  local deadline = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    vim.wait(150)
    local before = st.grace_deadline
    st.rearm_cb({})
    return { before = before, after = st.grace_deadline }
  ]])
  expect.equality(true, deadline.after > deadline.before, "a keystroke past the debounce must extend grace_deadline")

  -- Typing within the debounce window must NOT re-arm (the debounce
  -- coalesces bursts; the LLM's streaming writes never re-arm at all).
  local debounced = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    local before = st.grace_deadline
    st.rearm_cb({})
    return { before = before, after = st.grace_deadline }
  ]])
  expect.equality(debounced.after, debounced.before, "typing within the debounce window must not re-arm")

  -- Past the debounce again: the next keystroke re-arms.
  local again = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    vim.wait(150)
    local before = st.grace_deadline
    st.rearm_cb({})
    return { before = before, after = st.grace_deadline }
  ]])
  expect.equality(true, again.after > again.before, "a keystroke past the debounce must extend the deadline again")

  -- Keep the user "active": with grace=250ms a single re-arm only extends
  -- the window by 250ms, so the user must keep typing. Re-arm on a cadence
  -- spaced > 150ms (the debounce here is 100ms) and shorter than the grace
  -- interval; the window must stay alive the whole time (no expiry, no
  -- delivery). The re-arms and the sample run inside one child chunk so the
  -- child clock is consistent.
  local after = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    for _ = 1, 4 do
      vim.wait(150)
      st.rearm_cb({})
    end
    return {
      pending = _G.spawned[501].batch.pending,
      in_grace = st.in_grace,
      deadline_ahead_ns = st.grace_deadline - vim.uv.hrtime(),
    }
  ]])
  expect.equality(after.pending, 2, "a re-armed grace must not expire while the user keeps typing")
  expect.equality(after.in_grace, true, "grace must still be running after repeated re-arms")
  expect.equality(true, after.deadline_ahead_ns > 0, "the re-armed deadline must be in the future")
  expect.equality(parent_msgs(), 0, "no delivery while the re-armed grace is running")

  -- The user submits: the grace cancels and the re-arm group is removed.
  fire_child("on_resumed", 501)
  local cancelled = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return { in_grace = st.in_grace, rearm_aug = st.rearm_aug, rearm_cb = st.rearm_cb }
  ]])
  expect.equality(cancelled.in_grace, false, "resume must cancel the grace")
  expect.equality(cancelled.rearm_aug, nil, "cancelling the grace must remove the re-arm augroup")
  expect.equality(cancelled.rearm_cb, nil, "cancelling the grace must clear the re-arm callback")
end

T["tools"]["async: streaming buffer changes do not re-arm the grace window"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250, grace_rearm_debounce_ms = 100 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  -- The LLM's own streaming writes fire TextChanged on the child buffer —
  -- and TextChanged must no longer be subscribed (the D1 regression). The
  -- registered autocmds are exactly the real-user-input signals:
  -- InsertEnter (immediate) + InsertCharPre (debounced).
  local events = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    local seen = {}
    for _, a in ipairs(vim.api.nvim_get_autocmds({ group = st.rearm_aug })) do
      seen[a.event] = true
    end
    return {
      in_grace = st.in_grace,
      insert_enter = seen["InsertEnter"] or false,
      insert_char_pre = seen["InsertCharPre"] or false,
      text_changed = seen["TextChanged"] or false,
    }
  ]])
  expect.equality(events.in_grace, true, "grace must be armed after stop")
  expect.equality(events.insert_enter, true, "InsertEnter (the user entered insert mode) must re-arm immediately")
  expect.equality(events.insert_char_pre, true, "InsertCharPre (the user typed a char) must re-arm (debounced)")
  expect.equality(events.text_changed, false, "TextChanged (fires on LLM streaming) must NOT be subscribed")
end

T["tools"]["async: late listener is a no-op for a child that never entered grace"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Child A is interrupted and its grace expires...
  fire_child("on_stopped", 501)
  vim.wait(600)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.child_states[501].late_cb ~= nil"),
    true,
    "grace expiry arms the late listener for child A"
  )

  -- ...while child B (never stopped) completes normally.
  fire_child("on_done", 502)
  local st2 = child.lua([[
    local st = _G.spawned[502].batch.child_states[502]
    return { late_aug = st.late_aug, late_cb = st.late_cb, late_delivered = st.late_delivered }
  ]])
  expect.equality(st2.late_aug, nil, "no late listener may be armed for a child that never entered grace")
  expect.equality(st2.late_cb, nil, "no late callback may be stored for a child that never entered grace")
  expect.equality(st2.late_delivered, false, "late_delivered stays false for a normally completed child")
  expect.equality(parent_msgs(), 2, "A: expiry error + B: normal result")
  local b = parent_msg(2)
  expect.equality(true, b:find("Result from 502", 1, true) ~= nil, "child B's normal delivery must carry its result")
  expect.equality(
    true,
    b:find("late — the child finished after the grace expiry", 1, true) == nil,
    "child B's delivery must NOT be flagged late"
  )
  expect.equality(
    true,
    b:find("Batch complete: 1 succeeded, 1 failed", 1, true) ~= nil,
    "the batch closes with one success and one expired failure"
  )

  -- Guard against a false late delivery: no late_cb exists for child B to
  -- invoke.
  expect.equality(
    child.lua_get("_G.spawned[502].batch.child_states[502].late_cb == nil"),
    true,
    "there is no late callback to accidentally fire for child B"
  )
end

-- The D3 path (stale grace-expiry callback racing a user-activity re-arm) is
-- reproduced WITHOUT a timer: st.grace_timeout_cb is the one closure every
-- timer start uses (initial arm + re-arm), so calling it directly simulates a
-- fire queued before the re-arm ran.
T["tools"]["async: a stale grace-expiry callback after a re-arm is a no-op"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250, grace_rearm_debounce_ms = 100 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  fire_child("on_stopped", 501)
  local armed = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      in_grace = st.in_grace,
      deadline_set = st.grace_deadline ~= nil,
      timeout_cb = st.grace_timeout_cb ~= nil,
      rearm_cb = st.rearm_cb ~= nil,
    }
  ]])
  expect.equality(armed.in_grace, true, "grace must be armed after stop")
  expect.equality(armed.deadline_set, true, "grace_deadline must be set when grace is armed")
  expect.equality(armed.timeout_cb, true, "enter_grace must store the (wrapped) expiry closure on the child state")
  expect.equality(armed.rearm_cb, true, "enter_grace must store the user-activity re-arm callback")

  -- Past the debounce (100ms, measured from the initial arm) but before the
  -- grace (250ms) expires: the keystroke re-arms. The timer is stopped +
  -- restarted in place, same object. (Timer identity is compared INSIDE the
  -- chunk — a uv timer is userdata and cannot cross the child boundary.)
  local rearm = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    vim.wait(130)
    local before_deadline = st.grace_deadline
    local before_timer = st.grace_timer
    st.rearm_cb({})
    return {
      before_deadline = before_deadline,
      after_deadline = st.grace_deadline,
      same_timer = (st.grace_timer == before_timer),
      pending = _G.spawned[501].batch.pending,
    }
  ]])
  expect.equality(true, rearm.after_deadline > rearm.before_deadline, "the keystroke must extend grace_deadline")
  expect.equality(true, rearm.same_timer, "re-arm reuses the SAME timer object (stop+start, no new timer)")
  expect.equality(rearm.pending, 2, "the re-arm must not complete the batch")
  expect.equality(parent_msgs(), 0, "no delivery while the grace is running")

  -- Simulate the stale callback: the pre-re-arm fire queued before the
  -- re-arm ran. Calling the stored closure (it is schedule_wrapped, so the
  -- body runs on a later event-loop turn — wait before asserting) must be a
  -- PURE no-op: it must not touch the re-armed window.
  child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    st.grace_timeout_cb()
  ]])
  local stale = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    vim.wait(100)
    return {
      in_grace = st.in_grace,
      deadline = st.grace_deadline,
      pending = _G.spawned[501].batch.pending,
    }
  ]])
  expect.equality(stale.in_grace, true, "a stale expiry after a re-arm must not end the grace")
  expect.equality(
    true,
    stale.deadline == rearm.after_deadline,
    "a stale expiry must not touch grace_deadline (the re-arm owns the new deadline)"
  )
  expect.equality(stale.pending, 2, "a stale expiry must not complete the child")
  expect.equality(parent_msgs(), 0, "a stale expiry must not deliver anything")

  -- Wait out the RE-ARMED window: the expiry fires exactly once.
  vim.wait(400)
  local expired = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      pending = _G.spawned[501].batch.pending,
      in_grace = st.in_grace,
    }
  ]])
  expect.equality(expired.pending, 1, "the re-armed window must still expire and fail the child")
  expect.equality(expired.in_grace, false, "grace must be cleared after the re-armed window expires")
  expect.equality(parent_msgs(), 1, "exactly ONE delivery (the re-armed expiry, not the stale callback)")
  local text = parent_msg(1)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "the re-armed expiry must deliver the [ERROR] result")
  expect.equality(
    true,
    text:find("was interrupted (stopped or API error) and not resumed within 0s", 1, true) ~= nil,
    "the re-armed expiry must carry the interrupt text, got: " .. text
  )
end

T["tools"]["async: a child can complete only once (idempotency through state)"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Child 501 is interrupted and its grace expires -> it completes once.
  fire_child("on_stopped", 501)
  vim.wait(600)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    1,
    "grace expiry must complete the interrupted child once"
  )
  expect.equality(parent_msgs(), 1, "the grace-expiry error is the one delivery for child 501")

  -- A late ChatDone (the interrupted request really finishing) arrives AFTER
  -- the child has completed: it must be a no-op (the completed flag guards it).
  fire_child("on_done", 502)
  local b = child.lua_get("_G.spawned[502].batch.pending")
  expect.equality(b, 0, "the batch closes on the last child")
  expect.equality(parent_msgs(), 2, "child 502's result is the second delivery")
  fire_child("on_done", 501)
  local after = child.lua_get("_G.spawned[501].batch.pending")
  expect.equality(after, 0, "a second on_done on an already-completed child must not change the pending count")
  expect.equality(parent_msgs(), 2, "a second on_done must not deliver anything extra")
end

T["tools"]["async: the batch closes and the board section is removed even when the final delivery fails"] = function()
  inject_mocked_runtime()
  -- The delivery module throws: request_delivery blows up. The batch-close
  -- path must survive it — pcall-guard the delivery and still run
  -- self:cleanup() so the batch (and its status-board section) is removed.
  child.lua([[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent.delivery"] = {
      request_delivery = function(...) error("boom") end,
    }
  ]])
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, interrupt_grace_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")
  local parent_bufnr = child.lua_get("_G.test_parent.bufnr")
  -- The board section is registered on dispatch (real status board, real
  -- parent buffer).
  local before = child.lua(string.format(
    [[
    local board = require("hive.tools.subagent.status_board")._boards
    return { registered = board[%d] ~= nil, closed = _G.spawned[501].batch._closed }
  ]],
    parent_bufnr
  ))
  expect.equality(before.registered, true, "the batch section must be on the parent board before completion")
  expect.equality(before.closed, false, "the batch must not be closed before its children finish")

  -- Both children complete; each delivery throws. The pcall must swallow it
  -- and the batch must still close (last child) — the board section removed.
  fire_child("on_done", 501)
  fire_child("on_done", 502)
  local after = child.lua(string.format(
    [[
    local board = require("hive.tools.subagent.status_board")._boards
    return {
      closed = _G.spawned[502].batch._closed,
      board_gone = board[%d] == nil,
    }
  ]],
    parent_bufnr
  ))
  expect.equality(after.closed, true, "a failed final delivery must not prevent batch cleanup")
  expect.equality(
    after.board_gone,
    true,
    "a failed final delivery must still remove the status-board section (the D3 symptom was it surviving forever)"
  )
end

return T
