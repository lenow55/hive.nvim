-- Tests for T-06: unified per-parent SubAgents status board.
--
-- The board merges all task batches and consultations of one parent chat
-- into a SINGLE block: one namespace, one spinner timer, one render per
-- tick, one merged "SubAgents (done/total)" header, one Total footer,
-- one KEYMAP_HINTS line. New batches/consults add a section.
--
-- The core cases run in a child neovim against the REAL runtime
-- (status_board.lua does not require codecompanion): a real parent buffer,
-- real hive.tools.subagent.status/utils, mocked hive.agents.navigation.
-- The snapshot case reuses the mocked-runtime pattern from
-- tests/test_async_task_delivery_grace.lua (fake child bufnrs, mocked hub),
-- because it drives the real task module end-to-end.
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
        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
        }

        -- Fake provider factory: lines/progress/active are plain values the
        -- test controls; the board never mutates providers.
        _G.make_provider = function(lines, opts)
          opts = opts or {}
          return {
            is_active = function()
              return opts.active ~= false
            end,
            build_lines = function(_spinner_char)
              return lines
            end,
            agent_icons = function()
              return opts.icons or { "I" }
            end,
            progress = function()
              return { done = opts.done or 0, total = opts.total or 1 }
            end,
          }
        end
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

--- Create a real (scratch) parent buffer in the child neovim.
---@return number parent_bufnr
local function new_parent()
  return child.lua("return vim.api.nvim_create_buf(false, true)")
end

--- Read the board's virt_lines as plain strings (nil when nothing is
--- rendered). The namespace comes from the _boards test hook. A nil child
--- result surfaces as vim.NIL across the RPC boundary, so normalize it.
---@param parent_bufnr number
---@return string[]|nil lines
local function board_lines(parent_bufnr)
  local res = child.lua(string.format(
    [[
    local api = vim.api
    local board = require("hive.tools.subagent.status_board")._boards[%d]
    if not board then return nil end
    local marks = api.nvim_buf_get_extmarks(%d, board.ns_id, 0, -1, { details = true })
    if not marks[1] then return nil end
    local out = {}
    for _, grp in ipairs(marks[1][4].virt_lines or {}) do
      local s = ""
      for _, seg in ipairs(grp) do s = s .. seg[1] end
      table.insert(out, s)
    end
    return out
  ]],
    parent_bufnr,
    parent_bufnr
  ))
  if res == vim.NIL then return nil end
  return res
end

local function join(lines)
  return table.concat(lines or {}, "\n")
end

local function render_now(parent_bufnr)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").render_now(%d) ]], parent_bufnr))
end

local function register(key, parent_bufnr, provider_code)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").register("%s", %d, %s) ]], key, parent_bufnr, provider_code))
end

local function unregister(key, parent_bufnr)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").unregister("%s", %d) ]], key, parent_bufnr))
end

T["board"] = new_set()

T["board"]["register: two providers merge into one block — one header (0/2), one Total, one KEYMAP_HINTS"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  register("B", parent, "_G.make_provider({ 'beta running' })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("SubAgents (0/2)", 1, true) ~= nil, "merged header must sum progress of both providers, got: " .. text)
  expect.equality(true, text:find("alpha running", 1, true) ~= nil, "provider A section must render, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "provider B section must render, got: " .. text)
  expect.equality(
    true,
    text:find("alpha running\n\nbeta running", 1, true) ~= nil,
    "sections must be separated by exactly one blank line, got: " .. text
  )
  -- gsub returns (string, count): a reliable occurrence counter.
  local _, total_count = text:gsub("Total: ", "")
  expect.equality(1, total_count, "exactly one Total line in the merged block, got: " .. text)
  local _, hints_count = text:gsub("s prev", "")
  expect.equality(1, hints_count, "exactly one KEYMAP_HINTS line in the merged block, got: " .. text)

  local info = child.lua(string.format([[
    local sb = require("hive.tools.subagent.status_board")
    local b = sb._boards[%d]
    return {
      board_count = vim.tbl_count(sb._boards),
      provider_count = #b.providers,
      timer_alive = b.timer ~= nil and not b.timer:is_closing(),
    }
  ]], parent))
  expect.equality(1, info.board_count, "exactly one board per parent buffer")
  expect.equality(2, info.provider_count, "both providers must be registered on the single board")
  expect.equality(true, info.timer_alive, "the board's spinner timer must be running")
end

T["board"]["unregister(A): section A disappears, header re-counts (0/1)"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  register("B", parent, "_G.make_provider({ 'beta running' })")
  unregister("A", parent)

  -- unregister does not re-render while other providers remain (production
  -- relies on the spinner tick); simulate that tick to observe the new block.
  render_now(parent)
  local text = join(board_lines(parent))
  expect.equality(true, text:find("alpha", 1, true) == nil, "provider A section must be gone, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "provider B must keep rendering, got: " .. text)
  expect.equality(true, text:find("SubAgents (0/1)", 1, true) ~= nil, "header must reflect the remaining provider, got: " .. text)
end

T["board"]["unregister(last): namespace cleared and the board is dropped"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  unregister("A", parent)

  local bl3 = board_lines(parent)
  expect.equality(true, bl3 == nil, "extmarks must be empty after the last unregister")
  expect.equality(
    true,
    child.lua_get(string.format("require('hive.tools.subagent.status_board')._boards[%d] == nil", parent)),
    "the board entry must be removed once no providers remain"
  )
end

T["board"]["regression: unregistering a first/middle provider keeps the others and tears down on the last one"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  register("B", parent, "_G.make_provider({ 'beta running' })")
  register("C", parent, "_G.make_provider({ 'gamma running' })")

  -- Unregister the FIRST provider: B and C must survive with their sections.
  unregister("A", parent)
  render_now(parent)
  local text = join(board_lines(parent))
  expect.equality(true, text:find("alpha", 1, true) == nil, "provider A must be gone, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "provider B must survive a first-provider removal, got: " .. text)
  expect.equality(true, text:find("gamma running", 1, true) ~= nil, "provider C must survive a first-provider removal, got: " .. text)

  -- Unregister a MIDDLE provider: the last one must NOT be evicted (a
  -- stale key->pos map would remove C here).
  unregister("B", parent)
  render_now(parent)
  text = join(board_lines(parent))
  expect.equality(true, text:find("beta", 1, true) == nil, "provider B must be gone, got: " .. text)
  expect.equality(
    true,
    text:find("gamma running", 1, true) ~= nil,
    "removing a middle provider must not evict the following one, got: " .. text
  )

  -- Unregister the last one: the board must tear down (timer + namespace).
  unregister("C", parent)
  local bl = board_lines(parent)
  expect.equality(true, bl == nil, "extmarks must be empty after the last unregister")
  expect.equality(
    true,
    child.lua_get(string.format("require('hive.tools.subagent.status_board')._boards[%d] == nil", parent)),
    "the board must be removed once no providers remain"
  )
end

T["board"]["inactive provider: no lines rendered and its progress excluded from the header"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha finished' }, { active = false, done = 1, total = 1 })")
  register("B", parent, "_G.make_provider({ 'beta running' })")

  local lines = board_lines(parent)
  local text = join(lines)
  expect.equality(true, text:find("alpha finished", 1, true) == nil, "an inactive provider must not render lines, got: " .. text)
  expect.equality(true, text:find("SubAgents (0/1)", 1, true) ~= nil, "inactive provider progress must be excluded from the header, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "the active provider must still render, got: " .. text)
end

T["board"]["register with the same key is idempotent: one section, replaced lines"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha v1' })")
  register("A", parent, "_G.make_provider({ 'alpha v2' })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("alpha v2", 1, true) ~= nil, "the re-registered provider must render its new lines, got: " .. text)
  expect.equality(true, text:find("alpha v1", 1, true) == nil, "the old section lines must be gone, got: " .. text)
  local _, alpha_count = text:gsub("alpha", "")
  expect.equality(1, alpha_count, "only one section for the same key, got: " .. text)

  local provider_count = child.lua(string.format([[
    return #require("hive.tools.subagent.status_board")._boards[%d].providers
  ]], parent))
  expect.equality(1, provider_count, "re-registering a key must replace, not duplicate, the provider")
end

T["board"]["progress: header shows the summed done/total (1/2)"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha done' }, { done = 1, total = 1 })")
  register("B", parent, "_G.make_provider({ 'beta running' }, { done = 0, total = 1 })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("SubAgents (1/2)", 1, true) ~= nil, "header must sum done/total across providers, got: " .. text)
end

T["board"]["parent buffer deleted: render_now does not error and the board is dropped"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  -- Neovim 0.12+ requires the opts argument.
  child.lua(string.format([[ vim.api.nvim_buf_delete(%d, {}) ]], parent))

  local ok, err = pcall(render_now, parent)
  expect.equality(true, ok, "render_now after the parent buffer is deleted must not error: " .. tostring(err))
  expect.equality(
    true,
    child.lua_get(string.format("require('hive.tools.subagent.status_board')._boards[%d] == nil", parent)),
    "the board must be dropped once the parent buffer is gone"
  )
end

-- ============================================================================
-- Snapshot: completed children keep a stable line after hierarchy.remove
-- ============================================================================
--
-- Drives the REAL task module with the mocked subagent runtime (same
-- pattern as tests/test_async_task_delivery_grace.lua): fake child bufnrs
-- 501/502, a real TaskBatch, manual on_done firing.

T["snapshot"] = new_set()

--- Inject the mocked subagent runtime (verbatim pattern from
--- test_async_task_delivery_grace.lua: mocked hub, real hierarchy on fake
--- bufnrs, capturing listeners).
local function inject_mocked_runtime()
  child.lua([=[
    package.loaded["hive.tools.task"] = nil
    package.loaded["hive.tools.subagent"] = nil
    package.loaded["hive.tools.subagent.models"] = nil

    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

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

    local function make_child_chat(bufnr)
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
        IDLE_TIMEOUT_MS = 120000,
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

--- Dispatch a two-task batch (agent_a + agent_b) against the mock parent.
local function dispatch_batch(agent_a, agent_b)
  make_parent()
  local code = string.format(
    [[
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

--- Fire a child listener callback by child bufnr.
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
  return child.lua(code)
end

local function batch_status_text(child_bufnr)
  return child.lua(string.format([[
    return _G.spawned[%d].batch:build_status_text("-")
  ]], child_bufnr))
end

T["snapshot"]["completed child keeps its snapshot line after hierarchy.remove (no false Starting)"] = function()
  inject_mocked_runtime()
  install_delivery_spy()
  child.lua([[
    local config = require("hive.config")
    config.setup({ tools = { async_delivery = true } })
  ]])
  local result = dispatch_batch("explorer", "analyzer")
  expect.equality(result.child_count, 2, "two children must spawn")

  -- Child 501 completes while child 502 is still running.
  expect.equality(true, fire_child("on_done", 501), "on_done must fire for 501")
  local before = batch_status_text(501)
  expect.equality(
    true,
    before:find("Done", 1, true) ~= nil,
    "a completed child must show a Done line while its session exists, got: " .. before
  )

  -- Simulate ChatClosed on the finished child: the core removes its
  -- hierarchy session. The status block must keep a stable snapshot line
  -- (completed/failed) instead of falling back to a false "Starting...".
  child.lua([[
    require("hive.agents.hierarchy").remove(501)
  ]])
  local after = batch_status_text(501)
  expect.equality(
    true,
    after:find("Done", 1, true) ~= nil,
    "the finished child must keep its snapshot Done line after hierarchy.remove, got: " .. after
  )
  expect.equality(
    true,
    after:find("Starting...", 1, true) == nil,
    "a finished child must not regress to Starting... after its session is removed, got: " .. after
  )
end

return T
