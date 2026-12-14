-- Tests for approval mode inheritance: per-chat toggle (`gts`), live-sync on
-- parent mode changes, recursive propagation across all child subagents
-- (task, consult, team, swarm, builder), config default override, and lifecycle cleanup.
--
-- The REAL `codecompanion.interactions.chat.tools.approvals` module is used
-- against a mocked CC config. `hierarchy`, `hive.config`, and `registry` are real.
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

        package.loaded["codecompanion.config"] = {
          interactions = {
            chat = { tools = { opts = { approval_mode = "ask" } } },
            shared = { editor_context = { opts = {} } },
          },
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

---@return { parent: number, child: number }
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

---@return { mode?: string, has_override?: boolean, err?: string }
local function read_state(bufnr)
  return child.lua(string.format([[
    local cfg = package.loaded["codecompanion.config"]
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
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

-- Case 1: default OFF -----------------------------------------------------
T["approval_inherit"]["default OFF: is_enabled is false and on_child_spawned creates no override"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    require("hive.config").setup({ tools = { approval_inherit = false } })
    local approval = require("hive.tools.subagent.approval")
    local enabled = approval.is_enabled(%d)
    approval.on_child_spawned({ bufnr = %d }, %d)
    return { enabled = enabled }
  ]], pair.parent, pair.parent, pair.child))

  local state = read_state(pair.child)
  expect.equality(res.enabled, false)
  expect.equality(state.mode, "ask")
  expect.equality(state.has_override, false)
end

-- Case 2: toggle ON without children + spawn-time inheritance -------------
T["approval_inherit"]["toggle ON without children enables inheritance for subsequent spawns (unit + lifecycle.spawn_child)"] = function()
  local result = child.lua([[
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

    require("hive.config").setup({ tools = { approval_inherit = false } })
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local hierarchy = require("hive.agents.hierarchy")
    local approval = require("hive.tools.subagent.approval")

    local parent_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })

    local enabled, mode, count = approval.toggle(parent_buf)
    approvals:set_mode(parent_buf, { mode = "yolo" })

    local lifecycle = require("hive.tools.subagent.lifecycle")
    local child_chat, child_bufnr = lifecycle.spawn_child({
      parent_chat = { bufnr = parent_buf },
      agent_name = "explorer",
      prompt = "inspect",
      description = "spawn after toggle",
    })
    assert(child_chat and child_bufnr, "spawn_child must succeed")

    return {
      toggle_enabled = enabled,
      toggle_mode = mode,
      toggle_count = count,
      is_enabled = approval.is_enabled(parent_buf),
      child_mode = approvals:get_mode(child_bufnr),
      unrelated_mode = approvals:get_mode(parent_buf + 9000),
    }
  ]])

  expect.equality(result.toggle_enabled, true)
  expect.equality(result.toggle_mode, "ask")
  expect.equality(result.toggle_count, 0)
  expect.equality(result.is_enabled, true)
  expect.equality(result.child_mode, "yolo")
  expect.equality(result.unrelated_mode, "ask")
end

-- Case 3: toggle ON with existing children syncs immediately --------------
T["approval_inherit"]["toggle ON immediately syncs existing valid children and skips invalid buffers"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    local child2 = vim.api.nvim_create_buf(false, true)
    local ghost = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({
      bufnr = child2,
      parent_bufnr = %d,
      agent_name = "sage",
      agent_type = "subagent",
      hidden = true,
    })
    hierarchy.create_session({
      bufnr = ghost,
      parent_bufnr = %d,
      agent_name = "analyzer",
      agent_type = "subagent",
      hidden = true,
    })
    vim.api.nvim_buf_delete(ghost, { force = true })

    approvals:set_mode(%d, { mode = "auto" })
    local enabled, mode, count = approval.toggle(%d)

    return {
      enabled = enabled,
      mode = mode,
      count = count,
      child1 = approvals:get_mode(%d),
      child2 = approvals:get_mode(child2),
    }
  ]], pair.parent, pair.parent, pair.parent, pair.parent, pair.child))

  expect.equality(res.enabled, true)
  expect.equality(res.mode, "auto")
  expect.equality(res.count, 2)
  expect.equality(res.child1, "auto")
  expect.equality(res.child2, "auto")
end

-- Case 4: team, swarm, and builder children participate in inheritance ------
T["approval_inherit"]["team, swarm, and builder children inherit parent mode on on_child_spawned and receive live updates on push_to_children"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    local team_backend = vim.api.nvim_create_buf(false, true)
    local implementer = vim.api.nvim_create_buf(false, true)
    local agent_builder = vim.api.nvim_create_buf(false, true)
    local swarm_pref = vim.api.nvim_create_buf(false, true)
    local team_w = vim.api.nvim_create_buf(false, true)
    local swarm_w = vim.api.nvim_create_buf(false, true)
    local tester = vim.api.nvim_create_buf(false, true)
    local validator = vim.api.nvim_create_buf(false, true)
    local team_grandchild = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = team_backend, parent_bufnr = %d, agent_name = "team:backend", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = implementer, parent_bufnr = %d, agent_name = "implementer", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = agent_builder, parent_bufnr = %d, agent_name = "agent_builder", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = swarm_pref, parent_bufnr = %d, agent_name = "swarm:fe", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = team_w, parent_bufnr = %d, agent_name = "team_worker", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = swarm_w, parent_bufnr = %d, agent_name = "swarm_worker", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = tester, parent_bufnr = %d, agent_name = "tester", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = validator, parent_bufnr = %d, agent_name = "validator", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = team_grandchild, parent_bufnr = team_backend, agent_name = "explorer", agent_type = "subagent" })

    approvals:set_mode(%d, { mode = "auto" })
    local _enabled, _mode, count_on = approval.toggle(%d)

    local after_toggle = {
      team_backend = approvals:get_mode(team_backend),
      implementer = approvals:get_mode(implementer),
      agent_builder = approvals:get_mode(agent_builder),
    }

    -- Live-sync via parent set_mode
    approvals:set_mode(%d, { mode = "yolo" })
    -- Override one child locally and verify push_to_children re-syncs all descendants
    approvals:set_mode(team_backend, { mode = "ask" })
    local count_push = approval.push_to_children(%d)

    -- Verify on_child_spawned propagates to freshly spawned team:backend, implementer, and agent_builder children
    local spawned_team = vim.api.nvim_create_buf(false, true)
    local spawned_impl = vim.api.nvim_create_buf(false, true)
    local spawned_builder = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = spawned_team, parent_bufnr = %d, agent_name = "team:backend", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = spawned_impl, parent_bufnr = %d, agent_name = "implementer", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = spawned_builder, parent_bufnr = %d, agent_name = "agent_builder", agent_type = "subagent" })
    approval.on_child_spawned({ bufnr = %d }, spawned_team)
    approval.on_child_spawned({ bufnr = %d }, spawned_impl)
    approval.on_child_spawned({ bufnr = %d }, spawned_builder)

    return {
      count_on = count_on,
      count_push = count_push,
      after_toggle = after_toggle,
      task_child = approvals:get_mode(%d),
      team_backend = approvals:get_mode(team_backend),
      implementer = approvals:get_mode(implementer),
      agent_builder = approvals:get_mode(agent_builder),
      swarm_pref = approvals:get_mode(swarm_pref),
      team_w = approvals:get_mode(team_w),
      swarm_w = approvals:get_mode(swarm_w),
      tester = approvals:get_mode(tester),
      validator = approvals:get_mode(validator),
      team_grandchild = approvals:get_mode(team_grandchild),
      spawned_team = approvals:get_mode(spawned_team),
      spawned_impl = approvals:get_mode(spawned_impl),
      spawned_builder = approvals:get_mode(spawned_builder),
    }
  ]],
    pair.parent, pair.parent, pair.parent, pair.parent, pair.parent, pair.parent, pair.parent, pair.parent,
    pair.parent, pair.parent, pair.parent, pair.parent,
    pair.parent, pair.parent, pair.parent, pair.parent, pair.parent, pair.parent,
    pair.child
  ))

  expect.equality(res.count_on, 10)
  expect.equality(res.count_push, 10)
  expect.equality(res.after_toggle.team_backend, "auto")
  expect.equality(res.after_toggle.implementer, "auto")
  expect.equality(res.after_toggle.agent_builder, "auto")
  expect.equality(res.task_child, "yolo")
  expect.equality(res.team_backend, "yolo")
  expect.equality(res.implementer, "yolo")
  expect.equality(res.agent_builder, "yolo")
  expect.equality(res.swarm_pref, "yolo")
  expect.equality(res.team_w, "yolo")
  expect.equality(res.swarm_w, "yolo")
  expect.equality(res.tester, "yolo")
  expect.equality(res.validator, "yolo")
  expect.equality(res.team_grandchild, "yolo")
  expect.equality(res.spawned_team, "yolo")
  expect.equality(res.spawned_impl, "yolo")
  expect.equality(res.spawned_builder, "yolo")
end

-- Case 5: live-sync on approvals:set_mode ---------------------------------
T["approval_inherit"]["live-sync propagates ask -> auto -> yolo -> ask via approvals:set_mode"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")
    local unrelated = vim.api.nvim_create_buf(false, true)

    approval.toggle(%d)

    approvals:set_mode(%d, { mode = "auto" })
    local m1 = approvals:get_mode(%d)

    approvals:set_mode(%d, { mode = "yolo" })
    local m2 = approvals:get_mode(%d)

    approvals:set_mode(%d, { mode = "ask" })
    local m3 = approvals:get_mode(%d)

    return {
      m1 = m1,
      m2 = m2,
      m3 = m3,
      unrelated = approvals:get_mode(unrelated),
    }
  ]], pair.parent, pair.parent, pair.child, pair.parent, pair.child, pair.parent, pair.child))

  expect.equality(res.m1, "auto")
  expect.equality(res.m2, "yolo")
  expect.equality(res.m3, "ask")
  expect.equality(res.unrelated, "ask")
end

-- Case 6: live-sync on toggle_yolo_mode and reset -------------------------
T["approval_inherit"]["live-sync propagates toggle_yolo_mode and reset (gtx) to children"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approval.toggle(%d)

    approvals:toggle_yolo_mode(%d)
    local after_toggle_yolo = approvals:get_mode(%d)

    approvals:set_mode(%d, { mode = "yolo" })
    local after_yolo = approvals:get_mode(%d)

    approvals:reset(%d)
    local after_reset = approvals:get_mode(%d)

    return {
      after_toggle_yolo = after_toggle_yolo,
      after_yolo = after_yolo,
      after_reset = after_reset,
    }
  ]], pair.parent, pair.parent, pair.child, pair.parent, pair.child, pair.parent, pair.child))

  expect.equality(res.after_toggle_yolo, "auto")
  expect.equality(res.after_yolo, "yolo")
  expect.equality(res.after_reset, "ask")
end

-- Case 7: toggle OFF keeps existing child mode and stops sync/spawn -------
T["approval_inherit"]["toggle OFF leaves existing child mode untouched and stops further spawn/live-sync"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approvals:set_mode(%d, { mode = "yolo" })
    approval.toggle(%d) -- ON -> syncs child1 to yolo

    local enabled_off, _mode_off, count_off = approval.toggle(%d) -- OFF
    local child1_after_off = approvals:get_mode(%d)

    -- Parent switches back to ask: child1 must NOT change
    approvals:set_mode(%d, { mode = "ask" })
    local child1_after_parent_change = approvals:get_mode(%d)

    -- Parent switches to auto and spawns child2: child2 must NOT inherit
    approvals:set_mode(%d, { mode = "auto" })
    local child2 = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({
      bufnr = child2,
      parent_bufnr = %d,
      agent_name = "explorer",
      agent_type = "subagent",
    })
    approval.on_child_spawned({ bufnr = %d }, child2)

    return {
      enabled_off = enabled_off,
      count_off = count_off,
      is_enabled = approval.is_enabled(%d),
      child1_after_off = child1_after_off,
      child1_after_parent_change = child1_after_parent_change,
      child2_mode = approvals:get_mode(child2),
    }
  ]], pair.parent, pair.parent, pair.parent, pair.child, pair.parent, pair.child, pair.parent, pair.parent, pair.parent, pair.parent))

  expect.equality(res.enabled_off, false)
  expect.equality(res.count_off, 0)
  expect.equality(res.is_enabled, false)
  expect.equality(res.child1_after_off, "yolo")
  expect.equality(res.child1_after_parent_change, "yolo")
  expect.equality(res.child2_mode, "ask")
end

-- Case 8: per-chat isolation ----------------------------------------------
T["approval_inherit"]["per-chat isolation: parent A (ON) and parent B (OFF) do not affect each other"] = function()
  local res = child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    local parent_a = vim.api.nvim_create_buf(false, true)
    local child_a = vim.api.nvim_create_buf(false, true)
    local parent_b = vim.api.nvim_create_buf(false, true)
    local child_b = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = parent_a, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_a, parent_bufnr = parent_a, agent_name = "explorer", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = parent_b, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_b, parent_bufnr = parent_b, agent_name = "explorer", agent_type = "subagent" })

    approval.toggle(parent_a) -- A ON, B stays OFF
    approvals:set_mode(parent_a, { mode = "yolo" })
    approvals:set_mode(parent_b, { mode = "auto" })

    local child_b2 = vim.api.nvim_create_buf(false, true)
    approval.on_child_spawned({ bufnr = parent_b }, child_b2)

    return {
      a_enabled = approval.is_enabled(parent_a),
      b_enabled = approval.is_enabled(parent_b),
      child_a = approvals:get_mode(child_a),
      child_b = approvals:get_mode(child_b),
      child_b2 = approvals:get_mode(child_b2),
    }
  ]])

  expect.equality(res.a_enabled, true)
  expect.equality(res.b_enabled, false)
  expect.equality(res.child_a, "yolo")
  expect.equality(res.child_b, "ask")
  expect.equality(res.child_b2, "ask")
end

-- Case 9: manual child override (last-write-wins) -------------------------
T["approval_inherit"]["manual child override works independently and is overwritten by next parent mode change"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approvals:set_mode(%d, { mode = "auto" })
    approval.toggle(%d) -- ON -> child becomes auto

    -- Manual gty inside child buffer
    approvals:set_mode(%d, { mode = "yolo" })
    local parent_after_child = approvals:get_mode(%d)
    local child_after_manual = approvals:get_mode(%d)

    -- Next parent mode change overwrites child
    approvals:set_mode(%d, { mode = "ask" })
    local child_after_parent = approvals:get_mode(%d)

    return {
      parent_after_child = parent_after_child,
      child_after_manual = child_after_manual,
      child_after_parent = child_after_parent,
    }
  ]], pair.parent, pair.parent, pair.child, pair.parent, pair.child, pair.parent, pair.child))

  expect.equality(res.parent_after_child, "auto")
  expect.equality(res.child_after_manual, "yolo")
  expect.equality(res.child_after_parent, "ask")
end

-- Case 10: nested descendants (parent -> child -> grandchild) -------------
T["approval_inherit"]["nested descendants: live-sync and spawn inheritance propagate through parent -> child -> grandchild"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approvals:set_mode(%d, { mode = "auto" })
    approval.toggle(%d)

    -- Child spawns grandchild while parent has inheritance ON
    local grandchild = vim.api.nvim_create_buf(false, true)
    approval.on_child_spawned({ bufnr = %d }, grandchild)
    local grandchild_on_spawn = approvals:get_mode(grandchild)

    hierarchy.create_session({
      bufnr = grandchild,
      parent_bufnr = %d,
      agent_name = "analyzer",
      agent_type = "subagent",
    })

    -- Parent switches to yolo -> both child and grandchild update
    approvals:set_mode(%d, { mode = "yolo" })

    return {
      grandchild_on_spawn = grandchild_on_spawn,
      child_after = approvals:get_mode(%d),
      grandchild_after = approvals:get_mode(grandchild),
    }
  ]], pair.parent, pair.parent, pair.child, pair.child, pair.parent, pair.child))

  expect.equality(res.grandchild_on_spawn, "auto")
  expect.equality(res.child_after, "yolo")
  expect.equality(res.grandchild_after, "yolo")
end

-- Case 11: config default tools.approval_inherit = true -------------------
T["approval_inherit"]["config tools.approval_inherit=true defaults root chats ON (not children) and remains toggleable per chat"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    require("hive.config").setup({ tools = { approval_inherit = true } })
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")
    approval.setup()

    local root_default = approval.is_enabled(%d)
    local child_default = approval.is_enabled(%d)

    approvals:set_mode(%d, { mode = "auto" })
    local child_synced = approvals:get_mode(%d)

    -- Toggle OFF for this root chat only
    local enabled_after_toggle = approval.toggle(%d)
    approvals:set_mode(%d, { mode = "yolo" })
    local child_after_off = approvals:get_mode(%d)

    local other_root = vim.api.nvim_create_buf(false, true)
    local other_root_enabled = approval.is_enabled(other_root)

    return {
      root_default = root_default,
      child_default = child_default,
      child_synced = child_synced,
      enabled_after_toggle = enabled_after_toggle,
      child_after_off = child_after_off,
      other_root_enabled = other_root_enabled,
    }
  ]], pair.parent, pair.child, pair.parent, pair.child, pair.parent, pair.parent, pair.child))

  expect.equality(res.root_default, true)
  expect.equality(res.child_default, false)
  expect.equality(res.child_synced, "auto")
  expect.equality(res.enabled_after_toggle, false)
  expect.equality(res.child_after_off, "auto")
  expect.equality(res.other_root_enabled, true)
end

-- Case 12: BufWipeout cleanup ---------------------------------------------
T["approval_inherit"]["BufWipeout cleans up per-chat override state"] = function()
  local res = child.lua([[
    local approval = require("hive.tools.subagent.approval")
    local buf = vim.api.nvim_create_buf(false, true)

    approval.toggle(buf)
    local before_wipe = approval._overrides[buf]
    local has_autocmd_before = approval._wipeout_autocmds[buf] ~= nil

    vim.api.nvim_buf_delete(buf, { force = true })

    return {
      before_wipe = before_wipe,
      has_autocmd_before = has_autocmd_before,
      after_wipe = approval._overrides[buf],
      has_autocmd_after = approval._wipeout_autocmds[buf] ~= nil,
    }
  ]])

  expect.equality(res.before_wipe, true)
  expect.equality(res.has_autocmd_before, true)
  expect.equality(res.after_wipe, nil)
  expect.equality(res.has_autocmd_after, false)
end

-- Case 13: setup() hook idempotency ---------------------------------------
T["approval_inherit"]["approval.setup() is idempotent and does not double-wrap set_mode"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approval.setup()
    local fn1 = approvals.set_mode
    approval.setup()
    approval.setup()
    local fn2 = approvals.set_mode

    approval.toggle(%d)

    local notify_count = 0
    local orig_notify = vim.notify
    vim.notify = function(_msg, _level) notify_count = notify_count + 1 end
    approvals:set_mode(%d, { mode = "yolo" })
    vim.notify = orig_notify

    return {
      same_fn = fn1 == fn2,
      notify_count = notify_count,
      child_mode = approvals:get_mode(%d),
    }
  ]], pair.parent, pair.parent, pair.child))

  expect.equality(res.same_fn, true)
  expect.equality(res.notify_count, 1)
  expect.equality(res.child_mode, "yolo")
end

-- Case 14: inherit_approval keymap toggles ON -> OFF -> ON ----------------
T["approval_inherit"]["inherit_approval keymap (gts) registers with index 53 and toggles ON -> OFF -> ON with notifications"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    package.loaded["codecompanion.config"].interactions.chat.keymaps = {}
    local agents = require("hive.agents")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    agents._setup_approval_keymap()
    local entry = package.loaded["codecompanion.config"].interactions.chat.keymaps["inherit_approval"]
    assert(entry, "inherit_approval keymap must be registered")

    local has_gts = false
    for _, k in ipairs(entry.modes.n) do
      if k == "gts" then has_gts = true end
    end

    approvals:set_mode(%d, { mode = "auto" })

    local notify_log = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, _level) table.insert(notify_log, msg) end

    -- 1. Toggle ON with 1 existing child
    entry.callback({ bufnr = %d })
    local enabled1 = approval.is_enabled(%d)
    local child_after_on = approvals:get_mode(%d)

    -- 2. Toggle OFF: child keeps auto
    entry.callback({ bufnr = %d })
    local enabled2 = approval.is_enabled(%d)
    local child_after_off = approvals:get_mode(%d)

    -- 3. Toggle ON on a solo buffer with 0 children
    local solo = vim.api.nvim_create_buf(false, true)
    approvals:set_mode(solo, { mode = "auto" })
    entry.callback({ bufnr = solo })
    local enabled3 = approval.is_enabled(solo)

    vim.notify = orig_notify

    return {
      has_gts = has_gts,
      index = entry.index,
      description = entry.description,
      enabled1 = enabled1,
      child_after_on = child_after_on,
      enabled2 = enabled2,
      child_after_off = child_after_off,
      enabled3 = enabled3,
      n1 = notify_log[1],
      n2 = notify_log[2],
      n3 = notify_log[3],
    }
  ]], pair.parent, pair.parent, pair.parent, pair.child, pair.parent, pair.parent, pair.child))

  expect.equality(res.has_gts, true)
  expect.equality(res.index, 53)
  expect.equality(res.description, "[Agent] Toggle approval mode inheritance for subagents")
  expect.equality(res.enabled1, true)
  expect.equality(res.child_after_on, "auto")
  expect.equality(res.enabled2, false)
  expect.equality(res.child_after_off, "auto")
  expect.equality(res.enabled3, true)
  expect.equality(res.n1, "Hive: approval inheritance ON (mode: auto, synced 1 subagent(s))")
  expect.equality(res.n2, "Hive: approval inheritance OFF")
  expect.equality(res.n3, "Hive: approval inheritance ON (mode: auto)")
end

-- Case 15: CodeCompanionChatClosed clears state before CC reset -----------
T["approval_inherit"]["CodeCompanionChatClosed clears approval override and prevents reset from pushing to children"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    require("hive.config").setup({ tools = { approval_inherit = true } })
    local agents = require("hive.agents")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approval.setup()
    agents._setup_chat_events()

    approvals:set_mode(%d, { mode = "yolo" })
    approval.enable(%d)
    local child_before_close = approvals:get_mode(%d)

    -- Simulate CC Chat:close() sequence: CodeCompanionChatClosed fires BEFORE approvals:reset
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatClosed",
      data = { bufnr = %d },
    })
    approvals:reset(%d)

    return {
      override_after_close = approval._overrides[%d],
      child_before_close = child_before_close,
      child_after_close_reset = approvals:get_mode(%d),
    }
  ]], pair.parent, pair.parent, pair.child, pair.parent, pair.parent, pair.parent, pair.child))

  expect.equality(res.override_after_close, nil)
  expect.equality(res.child_before_close, "yolo")
  expect.equality(res.child_after_close_reset, "yolo")
end

-- Case 16: winbar indicator on agent chat ---------------------------------
T["approval_inherit"]["winbar shows mode-highlighted badge on agent chat when enabled and updates live"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.config"].interactions.chat.keymaps = {}
    local agents = require("hive.agents")
    local hierarchy = require("hive.agents.hierarchy")
    local navigation = require("hive.agents.navigation")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")

    agents._setup_approval_keymap()
    local entry = package.loaded["codecompanion.config"].interactions.chat.keymaps["inherit_approval"]

    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    hierarchy.create_session({ bufnr = buf, agent_name = "build", agent_type = "agent" })
    navigation.setup_winbar(buf, true)
    vim.wait(50, function() return vim.wo[win].winbar ~= "" end)
    local wb_off = vim.wo[win].winbar

    local orig_notify = vim.notify
    vim.notify = function() end

    -- Toggle ON in auto mode
    approvals:set_mode(buf, { mode = "auto" })
    entry.callback({ bufnr = buf })
    vim.wait(50, function() return vim.wo[win].winbar:find("⇄ auto", 1, true) ~= nil end)
    local wb_auto = vim.wo[win].winbar

    -- Live mode change to yolo
    approvals:set_mode(buf, { mode = "yolo" })
    vim.wait(50, function() return vim.wo[win].winbar:find("⇄ yolo", 1, true) ~= nil end)
    local wb_yolo = vim.wo[win].winbar

    -- Toggle OFF: badge disappears, Agent: build stays
    entry.callback({ bufnr = buf })
    vim.wait(50, function() return vim.wo[win].winbar:find("⇄", 1, true) == nil end)
    local wb_after_off = vim.wo[win].winbar

    vim.notify = orig_notify

    return {
      wb_off = wb_off,
      wb_auto = wb_auto,
      wb_yolo = wb_yolo,
      wb_after_off = wb_after_off,
    }
  ]])

  expect.equality(res.wb_off:find("⇄", 1, true), nil)
  expect.equality(res.wb_auto:find("%#DiagnosticWarn#⇄ auto%*", 1, true) ~= nil, true)
  expect.equality(res.wb_yolo:find("%#ErrorMsg#⇄ yolo%*", 1, true) ~= nil, true)
  expect.equality(res.wb_after_off:find("⇄", 1, true), nil)
  expect.equality(res.wb_after_off:find("build", 1, true) ~= nil, true)
end

-- Case 17: winbar indicator on plain CC chat without Hive agent -----------
T["approval_inherit"]["winbar renders badge on plain chat without Hive agent and clears on toggle OFF"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.config"].interactions.chat.keymaps = {}
    local agents = require("hive.agents")
    agents._setup_approval_keymap()
    local entry = package.loaded["codecompanion.config"].interactions.chat.keymaps["inherit_approval"]

    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)

    local orig_notify = vim.notify
    vim.notify = function() end

    entry.callback({ bufnr = buf })
    vim.wait(50, function() return vim.wo[win].winbar ~= "" end)
    local wb_on = vim.wo[win].winbar

    entry.callback({ bufnr = buf })
    vim.wait(50, function() return vim.wo[win].winbar == "" end)
    local wb_off = vim.wo[win].winbar

    vim.notify = orig_notify

    return {
      wb_on = wb_on,
      wb_off = wb_off,
    }
  ]])

  expect.equality(res.wb_on:find("%#DiagnosticInfo#⇄ ask%*", 1, true) ~= nil, true)
  expect.equality(res.wb_off, "")
end

-- Case 18: sessionless parent close + approvals:reset with approval_inherit=true --
T["approval_inherit"]["CodeCompanionChatClosed on sessionless parent with approval_inherit=true does not sync on reset"] = function()
  local res = child.lua([[
    require("hive.config").setup({ tools = { approval_inherit = true } })
    local agents = require("hive.agents")
    local hierarchy = require("hive.agents.hierarchy")
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approval.setup()
    agents._setup_chat_events()

    -- Plain CC parent chat WITHOUT a hierarchy session, with a task child pointing to it
    local parent = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({
      bufnr = child_buf,
      parent_bufnr = parent,
      agent_name = "explorer",
      agent_type = "subagent",
    })

    approvals:set_mode(parent, { mode = "yolo" })
    local child_before = approvals:get_mode(child_buf)

    local notify_log = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, _level) table.insert(notify_log, msg) end

    -- Simulate CC Chat:close() order: CodeCompanionChatClosed -> approvals:reset -> nvim_buf_delete
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatClosed",
      data = { bufnr = parent },
    })
    approvals:reset(parent)
    local child_after_reset = approvals:get_mode(child_buf)

    vim.api.nvim_buf_delete(parent, { force = true })
    vim.notify = orig_notify

    return {
      child_before = child_before,
      child_after_reset = child_after_reset,
      notify_count = #notify_log,
      closing_after_wipe = approval._closing and approval._closing[parent] or nil,
    }
  ]])

  expect.equality(res.child_before, "yolo")
  expect.equality(res.child_after_reset, "yolo")
  expect.equality(res.notify_count, 0)
  expect.equality(res.closing_after_wipe, nil)
end

-- Case 19: _syncing recovers if get_mode throws during wrapped set_mode ---
T["approval_inherit"]["live-sync recovers cleanly if get_mode throws during set_mode"] = function()
  local pair = make_pair()

  local res = child.lua(string.format([[
    local approvals = require("codecompanion.interactions.chat.tools.approvals")
    local approval = require("hive.tools.subagent.approval")

    approval.toggle(%d)

    local orig_get_mode = approvals.get_mode
    local should_throw = true
    approvals.get_mode = function(self, bufnr)
      if should_throw then
        should_throw = false
        error("simulated get_mode failure")
      end
      return orig_get_mode(self, bufnr)
    end

    local ok_first = pcall(approvals.set_mode, approvals, %d, { mode = "auto" })
    approvals.get_mode = orig_get_mode

    -- Subsequent set_mode must still live-sync (not wedged with _syncing=true)
    approvals:set_mode(%d, { mode = "yolo" })

    return {
      ok_first = ok_first,
      child_mode = approvals:get_mode(%d),
    }
  ]], pair.parent, pair.parent, pair.parent, pair.child))

  expect.equality(res.ok_first, true)
  expect.equality(res.child_mode, "yolo")
end

return T
