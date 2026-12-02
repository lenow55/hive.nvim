-- Tests for T-08: approval mode inheritance for hive subagents.
--
-- Two features are covered:
--   1. tools.approval_inherit (default false) — at spawn time the child's
--      approval mode is copied from the parent chat (cases 1/2 unit, case 3
--      integration through the real lifecycle.spawn_child).
--   2. The `gts` keymap (inherit_approval) — pushes the CURRENT mode of the
--      chat buffer to all hierarchy children (push semantics: overwrites
--      manual child overrides; cases 4/5/6 and the keymap wrapper case 7).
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

-- Case 3 (integration) ----------------------------------------------------
T["approval_inherit"]["lifecycle.spawn_child with approval_inherit=true copies the parent mode onto the child"] = function()
  local result = child.lua([[
    -- Mocks for the real spawn_child path (real lifecycle, real approval,
    -- real hierarchy; CC chat creation + agent activation are faked).
    package.loaded["codecompanion"] = {
      chat = function(_opts)
        return {
          bufnr = vim.api.nvim_create_buf(false, true),
          hidden = false,
          add_message = function() end,
          submit = function() end,
        }
      end,
    }
    package.loaded["hive.agents"] = {
      activate = function() return true end,
      get = function() return nil end,
    }
    package.loaded["hive.tools.subagent.models"] = {
      get_model = function() return nil end,
      is_expensive_model = function() return false end,
    }
    package.loaded["hive.tools.subagent.utils"] = { safe_hide_child_ui = function() end }
    package.loaded["hive.agents.navigation"] = { refresh_winbar = function() end }

    require("hive.config").setup({ tools = { approval_inherit = true } })
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local hierarchy = require("hive.agents.hierarchy")
    local parent_buf = vim.api.nvim_create_buf(false, true)
    -- Real spawn flow: the parent already has a hierarchy session.
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    local parent = { bufnr = parent_buf }
    approvals:set_mode(parent.bufnr, { mode = "yolo" })

    local lifecycle = require("hive.tools.subagent.lifecycle")
    local child_chat, child_bufnr = lifecycle.spawn_child({
      parent_chat = parent,
      agent_name = "explorer",
      prompt = "do it",
      description = "integration spawn",
    })
    assert(child_chat and child_bufnr, "spawn_child must succeed")

    return {
      child = child_bufnr,
      child_mode = approvals:get_mode(child_bufnr),
      global_mode = approvals:get_mode(parent.bufnr + 9000),
      parent_mode = approvals:get_mode(parent.bufnr),
      is_hier_child = hierarchy.is_child(child_bufnr),
      is_valid_buf = vim.api.nvim_buf_is_valid(child_bufnr),
    }
  ]])

  expect.equality(result.is_valid_buf, true, "spawned child buffer must be valid")
  expect.equality(result.is_hier_child, true, "the child must be wired into the hierarchy")
  expect.equality(result.child_mode, "yolo", "the child must inherit the parent's effective mode")
  expect.equality(result.global_mode, "ask", "an unrelated buffer must keep the global default")
end

-- Case 4 ------------------------------------------------------------------
T["approval_inherit"]["push_to_children pushes the parent mode to all children and returns the count"] = function()
  local pair = make_pair()
  local extra = child.lua(string.format([[
    local hierarchy = require("hive.agents.hierarchy")
    local buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({
      bufnr = buf,
      parent_bufnr = %d,
      agent_name = "analyzer",
      agent_type = "subagent",
      description = "Second child",
      hidden = true,
    })
    return buf
  ]], pair.parent))

  local result = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    approvals:set_mode(%d, { mode = "auto" })
    local approval = require("hive.tools.subagent.approval")
    local count = approval.push_to_children(%d)
    return {
      count = count,
      child1 = approvals:get_mode(%d),
      child2 = approvals:get_mode(%d),
    }
  ]], pair.parent, pair.parent, pair.child, extra))

  expect.equality(result.count, 2, "both children must receive the mode")
  expect.equality(result.child1, "auto")
  expect.equality(result.child2, "auto")
end

-- Case 5 ------------------------------------------------------------------
T["approval_inherit"]["push_to_children on a buffer without children returns 0 without error"] = function()
  local solo = child.lua("return vim.api.nvim_create_buf(false, true)")

  local result = child.lua(string.format([[
    local ok, approval = pcall(require, "hive.tools.subagent.approval")
    assert(ok, "approval module must load: " .. tostring(approval))
    return { count = approval.push_to_children(%d) }
  ]], solo))
  expect.equality(result.count, 0, "no children -> 0")

  -- A child session whose buffer is gone (session left behind by a closed
  -- chat) must be skipped by the buffer-validity filter.
  local res = child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local parent = vim.api.nvim_create_buf(false, true)
    local ghost = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({
      bufnr = ghost,
      parent_bufnr = parent,
      agent_name = "explorer",
      agent_type = "subagent",
      hidden = true,
    })
    vim.api.nvim_buf_delete(ghost, { force = true })
    return { parent = parent }
  ]])

  local filtered = child.lua(string.format([[
    local approval = require("hive.tools.subagent.approval")
    return approval.push_to_children(%d)
  ]], res.parent))
  expect.equality(filtered, 0, "a session whose buffer is invalid must be filtered out")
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

-- Case 7 (bonus: keymap wrapper) ------------------------------------------
T["approval_inherit"]["the inherit_approval keymap entry is registered and its callback pushes the mode to children"] = function()
  local result = child.lua([[
    -- The pre_case cc.config mock has no chat keymaps table — add one so
    -- _setup_approval_keymap registers into the same table the callback
    -- phase below reads.
    package.loaded["codecompanion.config"].interactions.chat.keymaps = {}

    local agents = require("hive.agents")
    agents._setup_approval_keymap()

    local entry = package.loaded["codecompanion.config"].interactions.chat.keymaps["inherit_approval"]
    assert(entry, "inherit_approval keymap must be registered")
    assert(entry.modes and entry.modes.n, "keymap must carry resolved modes")
    local has_gts = false
    for _, k in ipairs(entry.modes.n) do
      if k == "gts" then has_gts = true end
    end
    return {
      has_gts = has_gts,
      description = entry.description,
      index = entry.index,
    }
  ]])

  expect.equality(result.has_gts, true, "the default gts binding must be present")
  expect.equality(type(result.index), "number", "keymap must carry an action-palette index")

  -- Now drive the callback against a real parent/child pair.
  local pair = make_pair()
  local notified = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    approvals:set_mode(%d, { mode = "auto" })
    local cc_config = package.loaded["codecompanion.config"]
    local notify_log = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, _level) table.insert(notify_log, msg) end
    local ok, err = pcall(cc_config.interactions.chat.keymaps["inherit_approval"].callback, { bufnr = %d })
    vim.notify = orig_notify
    return {
      ok = ok,
      err = ok and nil or tostring(err),
      notified = notify_log,
      child_mode = approvals:get_mode(%d),
    }
  ]], pair.parent, pair.parent, pair.child))

  expect.equality(notified.ok, true, "the keymap callback must not error, got: " .. tostring(notified.err))
  expect.equality(notified.child_mode, "auto", "the callback must push the parent's mode to the child")
  expect.equality(
    true,
    notified.notified[1] and notified.notified[1]:find("1 subagent", 1, true) ~= nil,
    "the callback must notify about the pushed subagent count"
  )
end

return T
