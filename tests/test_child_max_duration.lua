-- Tests for T-07: tools.child_max_duration_ms — hard cap for ONE working
-- session of a task/consult child.
--
-- Not an idle detector: the timer starts at spawn, is only restarted on a
-- user resume (out of the grace window), and is NEVER reset by tool
-- activity. 0/nil = no timer at all.
--
-- Mirrors tests/test_async_task_delivery_grace.lua (child neovim, mock
-- runtime with capturing setup_listeners, dispatch_batch, fire_child,
-- install_delivery_spy, make_parent, _all_active). The ONLY difference in
-- the mock runtime: create_timeout_timer builds a REAL uv timer (in the
-- grace file it is a no-op), so the max-duration timer actually fires.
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
              is_advisor = name:sub(1, 1) == "s",
              type = "subagent",
              display_name = name:sub(1, 1):upper() .. name:sub(2),
              icon = "",
            }
          end,
          get_advisor_names = function()
            return { "sage", "security", "performance" }
          end,
          get_task_subagent_names = function()
            return { "explorer", "analyzer", "general" }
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

--- Inject the mocked subagent runtime. Children stay PENDING: the mock
--- lifecycle captures the callback table per child so tests can fire
--- on_done / on_stopped / on_resumed manually. create_timeout_timer is a
--- REAL uv timer (stop/close/is_closing compatible with safe_close_timer)
--- — the max-duration timer must be able to fire for real.
local function inject_mocked_runtime()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.consult"] = nil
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

    local function make_spinner_timer()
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
    -- owning batch (recovered via the _all_active test hook).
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
          return make_spinner_timer()
        end,
        -- The REAL uv timer: the max-session-duration timeout must fire.
        create_timeout_timer = function(args)
          local t = vim.uv.new_timer()
          t:start(args.delay_ms, 0, function() args.on_timeout() end)
          return t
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
        extract_result = function(_chat)
          return "Sage advice: do X"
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

--- Delivery spy: delivers synchronously so tests can assert without event
--- timing (task per-child messages + consult consolidated messages).
--- NOTE: only hive.tools.task / hive.tools.consult are cleared here — the
--- mocked subagent runtime must survive.
local function install_delivery_spy()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.consult"] = nil
    package.loaded["hive.tools.subagent.delivery"] = {
      request_delivery = function(chat, id, result_text, is_error, opts)
        local tag = string.format(opts and opts.tag_prefix or "[task_result batch=%s]", id)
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

--- Dispatch one async consultation (advisor "sage") against the mock parent.
--- Returns the dispatch marker payload (with the consultation id).
local function dispatch_consult()
  make_parent()
  return child.lua([=[
    local consult = require("hive.tools.consult")
    local calls = {}

    consult.cmds[1]({
      chat = _G.test_parent,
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
      dispatch = calls[1],
      id = calls[1] and calls[1].data:match("id=(consult_[%d_]+)"),
    }
  ]=])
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

T["tools"]["child_max_duration_ms defaults to 0 and is overridable via setup"] = function()
  local result = child.lua([[
    local config = require("hive.config")
    local def = config.get().tools.child_max_duration_ms
    config.setup({ tools = { child_max_duration_ms = 250 } })
    local ovr = config.get().tools.child_max_duration_ms
    return { def = def, ovr = ovr }
  ]])
  expect.equality(result.def, 0, "default child_max_duration_ms must be 0 (disabled)")
  expect.equality(result.ovr, 250, "setup must override child_max_duration_ms")
end

T["tools"]["disabled (0): a tool-less, long-running child is NOT killed by any timer"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, child_max_duration_ms = 0 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Long working child with NO tool events (slow local LLM, or a tool
  -- waiting for approval while the user is away): the old idle crutch
  -- fired here because approval waits and tool-less generations emit no
  -- tool_start/tool_finish. With the cap disabled there is no timer at
  -- all — nothing may happen, no matter how long it runs.
  vim.wait(400)

  local state = child.lua([[
    local s = _G.spawned[501]
    return {
      pending = s.batch.pending,
      max_timer = s.batch.child_states[501].max_timer ~= nil,
    }
  ]])
  expect.equality(state.max_timer, false, "disabled cap must not create a timer")
  expect.equality(state.pending, 2, "a tool-less child must not be killed while disabled")
  expect.equality(parent_msgs(), 0, "no delivery may arrive while the child is simply working")

  -- The child still completes normally when it actually finishes.
  fire_child("on_done", 501)
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 2, "both children must deliver normally")
  expect.equality(
    true,
    parent_msg(2):find("Batch complete: 2 succeeded, 0 failed", 1, true) ~= nil,
    "the batch must close clean, got: " .. parent_msg(2)
  )
end

T["tools"]["cap fires: per-child [ERROR] delivery + batch close '1 succeeded, 1 failed'"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, child_max_duration_ms = 250 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Child 502 finishes cleanly right away (before any cap): this is the
  -- "succeeded" side of the 1/1 outcome. Both children arm the cap at
  -- spawn, so the non-target child must complete before its own cap fires.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 1, "the first-finished child must deliver its own result")

  -- Child 501 does nothing: it runs past the session cap (250ms -> 0s,
  -- honest second rounding, same as the grace tests). The completion itself
  -- runs in a vim.defer_fn(500) after the timer fires, so the total is ~750ms.
  vim.wait(800)

  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    0,
    "the cap must complete the over-budget (last) child with an error"
  )
  expect.equality(parent_msgs(), 2, "the cap must deliver a per-child error as the final child")
  local text = parent_msg(2)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "cap delivery must be flagged [ERROR]")
  expect.equality(
    true,
    text:find("exceeded the max duration for one working session (0s) and was stopped", 1, true) ~= nil,
    "cap text must state the bound and the stop, got: " .. text
  )
  expect.equality(
    true,
    text:find("Re-dispatch the task if the work is still needed", 1, true) ~= nil,
    "cap text must tell the orchestrator to re-dispatch"
  )
  expect.equality(
    true,
    text:find("Batch complete: 1 succeeded, 1 failed", 1, true) ~= nil,
    "the capped child is last: its delivery must close the batch 1/1, got: " .. text
  )
end

T["tools"]["tool activity does NOT reset the cap timer (key difference from the idle crutch)"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, child_max_duration_ms = 300 } })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Child 502 finishes cleanly right away (before its own cap): the
  -- "succeeded" side of the outcome.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 1, "the first-finished child must deliver its own result")

  -- Child 501 works right after spawn (tools at t~0): with the old crutch
  -- the timer would restart here and the child would survive. The cap must
  -- NOT: it measures the whole session, not idle time. (Completion is
  -- deferred 500ms after the timer fires, hence the 900ms wait.)
  fire_child("on_tool_started", 501)
  fire_child("on_tool_finished", 501)
  vim.wait(900)

  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    0,
    "a tool-active child must still hit the session cap"
  )
  expect.equality(parent_msgs(), 2, "the cap error must be delivered despite the tool activity")
  local text = parent_msg(2)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "cap delivery must be flagged [ERROR]")
  expect.equality(
    true,
    text:find("exceeded the max duration for one working session (0s)", 1, true) ~= nil,
    "cap text must name the session cap, got: " .. text
  )
end

T["tools"]["resume restarts the cap with a full budget; the timer does not run during grace"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({
      tools = {
        async_delivery = true,
        child_max_duration_ms = 250,
        interrupt_grace_ms = 500,
      },
    })
  ]])
  dispatch_batch("explorer", "analyzer")

  -- Child 502 finishes cleanly right away (before its own cap): the
  -- "succeeded" side of the outcome.
  fire_child("on_done", 502)
  expect.equality(parent_msgs(), 1, "the first-finished child must deliver its own result")

  -- Stop child 501: the grace window (500ms) decides; the max-duration
  -- timer must be stopped for the whole grace.
  fire_child("on_stopped", 501)
  local in_grace = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      in_grace = st.in_grace,
      max_timer = st.max_timer ~= nil,
    }
  ]])
  expect.equality(in_grace.in_grace, true, "stop must arm the grace window")
  expect.equality(in_grace.max_timer, false, "the max-duration timer must be stopped while grace runs")

  -- 400ms < grace (500ms): the (stopped) cap must not fire and the grace
  -- has not expired — no new delivery beyond 502's result.
  vim.wait(400)
  expect.equality(parent_msgs(), 1, "neither the cap nor the grace may fire before the grace expires")

  -- The user resumes: grace lifted, fresh FULL session budget.
  fire_child("on_resumed", 501)
  local resumed = child.lua([[
    local st = _G.spawned[501].batch.child_states[501]
    return {
      in_grace = st.in_grace,
      max_timer = st.max_timer ~= nil,
    }
  ]])
  expect.equality(resumed.in_grace, false, "resume must lift the grace")
  expect.equality(true, resumed.max_timer ~= nil, "resume must restart the max-duration timer")

  -- The resumed session gets its own full 250ms — no more, no less.
  -- (Completion is deferred 500ms after the timer fires, hence the 800ms wait.)
  vim.wait(800)
  expect.equality(
    child.lua_get("_G.spawned[501].batch.pending"),
    0,
    "the resumed session must hit the cap after its own full budget and close the batch"
  )
  expect.equality(parent_msgs(), 2, "the cap error must be the second (final) delivery")
  local text = parent_msg(2)
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "cap delivery must be flagged [ERROR]")
  expect.equality(
    true,
    text:find("exceeded the max duration for one working session (0s)", 1, true) ~= nil,
    "cap text must name the session cap, got: " .. text
  )
end

T["tools"]['consult: cap fires -> [consult_result ... status="error"] delivery'] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, child_max_duration_ms = 250 } })
  ]])
  local result = dispatch_consult()
  expect.equality(true, result.id ~= nil, "the consult dispatch marker must carry the consultation id")

  -- The advisor simply runs past the cap (no tool activity, no done).
  -- (Completion is deferred 500ms after the timer fires, hence the 800ms wait.)
  vim.wait(800)

  expect.equality(parent_msgs(), 1, "the cap must deliver exactly one consult result")
  local text = parent_msg(1)
  expect.equality(
    true,
    text:find("[consult_result id=" .. result.id .. "]", 1, true) ~= nil,
    "the delivery must carry the consult tag, got: " .. text
  )
  expect.equality(true, text:find("[ERROR]", 1, true) ~= nil, "a capped consult must be flagged [ERROR]")
  expect.equality(
    true,
    text:find('<consultation_result id="' .. result.id .. '" advisor="sage" status="error"', 1, true) ~= nil,
    "the consolidated block must be an error, got: " .. text
  )
  expect.equality(
    true,
    text:find("exceeded the max duration for one working session (0s) and was stopped", 1, true) ~= nil,
    "cap text must state the bound and the stop, got: " .. text
  )
end

T["tools"]["consult: tool activity does NOT reset the cap timer"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true, child_max_duration_ms = 300 } })
  ]])
  local result = dispatch_consult()
  expect.equality(true, result.id ~= nil, "the consult dispatch marker must carry the consultation id")

  -- The advisor works right after spawn (tools at t~0).
  fire_child("on_tool_started", 501)
  fire_child("on_tool_finished", 501)
  vim.wait(900)

  expect.equality(parent_msgs(), 1, "the cap error must be delivered despite the tool activity")
  local text = parent_msg(1)
  expect.equality(
    true,
    text:find("exceeded the max duration for one working session (0s)", 1, true) ~= nil,
    "cap text must name the session cap, got: " .. text
  )
end

return T
