-- Tests for T-08: approval mode inheritance for hive subagents.
--
-- Spawn-time inheritance (tools.approval_inherit, default false): at spawn
-- time the child's approval mode is copied from the parent chat
-- (cases 1/2), and manual child overrides remain possible (case 6).
--
-- The REAL `codecompanion.interactions.chat.tools.approvals` module is used
-- (it is pure: only codecompanion.config + codecompanion.utils.log), so the
-- tests exercise real get_mode/set_mode semantics against a mocked CC
-- config. hierarchy and hive.config are real (pure lua).
--
-- NOTE: every child.lua call uses string.format with ONE long-string
-- template (no `]] .. var .. "` string-concat splicing — that produced a
-- source error in the child neovim and hung the headless run).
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

        -- Mock CC config BEFORE the real approvals module is first
        -- required (it captures `config` at module load and reads
        -- config.interactions.chat.tools.opts.approval_mode in get_mode).
        package.loaded["codecompanion.config"] = {
          interactions = { chat = { tools = { opts = { approval_mode = "ask" } } } },
          constants = { USER_ROLE = "user", SYSTEM_ROLE = "system" },
        }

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

T["approval_inherit"] = new_set()

--- Create a parent + child hierarchy pair in fresh buffers (the child
--- neovim restarts per case, so no stale state exists). The child session
--- is created manually (not through spawn_child) so approval state can be
--- controlled independently.
---@return { parent: number, child: number } bufnrs
local function make_pair()
  return child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({
      bufnr = parent_buf,
      agent_name = "build",
      agent_type = "agent",
      description = "Parent chat",
    })
    hierarchy.create_session({
      bufnr = child_buf,
      parent_bufnr = parent_buf,
      agent_name = "explorer",
      agent_type = "subagent",
      description = "Child",
      hidden = true,
    })
    return { parent = parent_buf, child = child_buf }
  ]])
end

--- Effective mode + whether a per-bufnr override exists. The override is
--- detected behaviorally: get_mode falls back to the (mocked) global when
--- no override is set, so probing with the global flipped to "yolo"
--- distinguishes override from fallback.
---@return { mode?: string, has_override?: boolean, err?: string }
local function read_state(bufnr)
  return child.lua(string.format([[
    local cfg = package.loaded["codecompanion.config"]
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local ok, approval = pcall(require, "hive.tools.subagent.approval")
    if not ok then
      return { err = tostring(approval) }
    end
    local orig = cfg.interactions.chat.tools.opts.approval_mode
    local mode = approvals:get_mode(%d)
    cfg.interactions.chat.tools.opts.approval_mode = "yolo"
    local probe = approvals:get_mode(%d)
    cfg.interactions.chat.tools.opts.approval_mode = orig
    return {
      mode = mode,
      has_override = probe ~= "yolo",
    }
  ]], bufnr, bufnr))
end

-- Case 1 ------------------------------------------------------------------
T["approval_inherit"]["on_child_spawned with approval_inherit=false does NOT create a per-bufnr override"] = function()
  local pair = make_pair()

  child.lua(string.format([[
    require("hive.config").setup({ tools = { approval_inherit = false } })
    local approval = require("hive.tools.subagent.approval")
    approval.on_child_spawned({ bufnr = %d }, %d)
  ]], pair.parent, pair.child))

  local state = read_state(pair.child)
  expect.equality(state.err, nil, "on_child_spawned must not error, got: " .. tostring(state.err))
  expect.equality(state.mode, "ask", "child must keep the global default")
  expect.equality(state.has_override, false, "no per-bufnr override must be created")
end

-- Case 2 ------------------------------------------------------------------
T["approval_inherit"]["on_child_spawned with approval_inherit=true copies the parent mode (incl. parent override)"] = function()
  local pair = make_pair()

  -- The parent has a per-bufnr override "auto" (the global default is
  -- "ask"), so a passing copy proves the EFFECTIVE parent mode is read.
  child.lua(string.format([[
    require("hive.config").setup({ tools = { approval_inherit = true } })
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    approvals:set_mode(%d, { mode = "auto" })
    local approval = require("hive.tools.subagent.approval")
    approval.on_child_spawned({ bufnr = %d }, %d)
  ]], pair.parent, pair.parent, pair.child))

  local state = read_state(pair.child)
  expect.equality(state.err, nil, "on_child_spawned must not error, got: " .. tostring(state.err))
  expect.equality(state.mode, "auto", "child must inherit the parent's effective mode")
  expect.equality(state.has_override, true, "the copied mode must be a per-bufnr override")
end

-- Case 6 ------------------------------------------------------------------
T["approval_inherit"]["manual override after inheritance works, and a re-push overwrites it (push semantics)"] = function()
  local pair = make_pair()

  local result = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")
    require("hive.config").setup({ tools = { approval_inherit = true } })
    approvals:set_mode(%d, { mode = "auto" })

    approval.on_child_spawned({ bufnr = %d }, %d)
    local after_inherit = approvals:get_mode(%d)

    -- The user manually switches the child (CC gty in the child buffer).
    approvals:set_mode(%d, { mode = "yolo" })
    local after_manual = approvals:get_mode(%d)

    -- Re-push from the parent overwrites the manual override.
    local count = approval.push_to_children(%d)
    local after_push = approvals:get_mode(%d)

    return {
      after_inherit = after_inherit,
      after_manual = after_manual,
      count = count,
      after_push = after_push,
    }
  ]], pair.parent, pair.parent, pair.child, pair.child, pair.child, pair.child, pair.parent, pair.child))

  expect.equality(result.after_inherit, "auto", "inheritance must set the parent's mode")
  expect.equality(result.after_manual, "yolo", "manual override must not be blocked")
  expect.equality(result.count, 1)
  expect.equality(result.after_push, "auto", "re-push must overwrite the manual override (push semantics)")
end

return T
