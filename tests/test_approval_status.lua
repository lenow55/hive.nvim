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
        package.loaded["hive.debug"] = { log = function() end }
      ]])
    end,
    post_once = child.stop,
  },
})

T["approval_status"] = new_set()

T["approval_status"]["hierarchy tracks awaiting_approval with current_tool fallback and terminal clear"] = function()
  local res = child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({
      bufnr = child_buf,
      parent_bufnr = parent_buf,
      agent_name = "implementer",
      agent_type = "subagent",
    })
    hierarchy.set_status(child_buf, "running")
    hierarchy.tool_started(child_buf, "t1", "edit_file")

    -- nil tool_name (diff.lua case) falls back to session.current_tool
    hierarchy.set_awaiting_approval(child_buf, nil)
    local after_req = vim.deepcopy(hierarchy.get_session(child_buf))

    -- Explicit tool name overrides current_tool
    hierarchy.set_awaiting_approval(child_buf, "run_command")
    local after_explicit = vim.deepcopy(hierarchy.get_session(child_buf))

    -- clear_awaiting_approval removes flag while keeping running status
    hierarchy.clear_awaiting_approval(child_buf)
    local after_clear = vim.deepcopy(hierarchy.get_session(child_buf))

    -- Terminal status auto-clears awaiting_approval
    hierarchy.set_awaiting_approval(child_buf, "run_command")
    hierarchy.set_status(child_buf, "completed")
    local after_done = vim.deepcopy(hierarchy.get_session(child_buf))

    return {
      status_preserved = after_req.status,
      fallback_tool = after_req.awaiting_approval and after_req.awaiting_approval.tool,
      has_since = after_req.awaiting_approval and type(after_req.awaiting_approval.since) == "number",
      explicit_tool = after_explicit.awaiting_approval and after_explicit.awaiting_approval.tool,
      cleared = after_clear.awaiting_approval == nil and after_clear.status == "running",
      cleared_on_done = after_done.awaiting_approval == nil and after_done.status == "completed",
    }
  ]])

  expect.equality(res.status_preserved, "running")
  expect.equality(res.fallback_tool, "edit_file")
  expect.equality(res.has_since, true)
  expect.equality(res.explicit_tool, "run_command")
  expect.equality(res.cleared, true)
  expect.equality(res.cleared_on_done, true)
end

T["approval_status"]["hierarchy.get_awaiting_approval_children filters wiped buffers"] = function()
  local res = child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local parent_buf = vim.api.nvim_create_buf(false, true)
    local live_child = vim.api.nvim_create_buf(false, true)
    local dead_child = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = live_child, parent_bufnr = parent_buf, agent_name = "impl1", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = dead_child, parent_bufnr = parent_buf, agent_name = "impl2", agent_type = "subagent" })

    hierarchy.set_awaiting_approval(live_child, "run_command")
    hierarchy.set_awaiting_approval(dead_child, "edit_file")
    vim.api.nvim_buf_delete(dead_child, { force = true })

    local awaiting = hierarchy.get_awaiting_approval_children(parent_buf)
    return {
      count = #awaiting,
      bufnr = awaiting[1] and awaiting[1].bufnr,
      expected = live_child,
    }
  ]])

  expect.equality(res.count, 1)
  expect.equality(res.bufnr, res.expected)
end

T["approval_status"]["state manager tracks parent and child awaiting_approval and clears on terminal events"] = function()
  local res = child.lua([[
    local state = require("hive.state")
    local hierarchy = require("hive.agents.hierarchy")
    state.setup({})
    local mgr = state.instance()

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_buf, parent_bufnr = parent_buf, agent_name = "impl", agent_type = "subagent" })

    local updates = 0
    mgr:on("parent_updated", function() updates = updates + 1 end)

    -- Parent approval with fallback to parent.current_tool
    mgr:on_tool_started(parent_buf, "create_file")
    mgr:on_tool_approval_requested(parent_buf, nil)
    local p_tool = mgr:get_parent(parent_buf).awaiting_approval and mgr:get_parent(parent_buf).awaiting_approval.tool
    mgr:on_tool_approval_finished(parent_buf)
    local p_after_fin = mgr:get_parent(parent_buf).awaiting_approval

    -- Parent approval cleared on chat_stopped
    mgr:on_tool_approval_requested(parent_buf, "run_command")
    mgr:on_chat_submitted(parent_buf)
    mgr:on_chat_stopped(parent_buf)
    local p_after_stop = mgr:get_parent(parent_buf).awaiting_approval

    -- Child approval tracked on parent.subagents[child_buf] and cleared on completion
    mgr:on_subagent_started(parent_buf, child_buf, { agent_name = "impl" })
    mgr:on_tool_approval_requested(child_buf, "run_command")
    local c_tool = mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval
      and mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval.tool
    mgr:on_subagent_completed(parent_buf, child_buf, "success", 100, 1)
    local c_after_done = mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval

    return {
      p_tool = p_tool,
      p_after_fin = p_after_fin,
      p_after_stop = p_after_stop,
      c_tool = c_tool,
      c_after_done = c_after_done,
      updates_ok = updates >= 4,
    }
  ]])

  expect.equality(res.p_tool, "create_file")
  expect.equality(res.p_after_fin, nil)
  expect.equality(res.p_after_stop, nil)
  expect.equality(res.c_tool, "run_command")
  expect.equality(res.c_after_done, nil)
  expect.equality(res.updates_ok, true)
end

T["approval_status"]["agents._setup_chat_events wires CodeCompanion approval and terminal safety-clear events"] = function()
  local res = child.lua([[
    local state = require("hive.state")
    local hierarchy = require("hive.agents.hierarchy")
    local agents = require("hive.agents")
    local navigation = require("hive.agents.navigation")
    local status_board = require("hive.tools.subagent.status_board")

    state.setup({})
    local mgr = state.instance()
    agents._setup_chat_events()

    local refreshed = {}
    local orig_refresh = navigation.refresh_winbar
    navigation.refresh_winbar = function(b)
      table.insert(refreshed, b)
      return orig_refresh(b)
    end

    local rendered = {}
    local orig_render_now = status_board.render_now
    status_board.render_now = function(b)
      table.insert(rendered, b)
      return orig_render_now(b)
    end

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_buf, parent_bufnr = parent_buf, agent_name = "impl", agent_type = "subagent" })
    hierarchy.set_status(child_buf, "running")
    hierarchy.tool_started(child_buf, "t1", "edit_file")
    mgr:on_subagent_started(parent_buf, child_buf, { agent_name = "impl" })

    -- 1. Diff approval (name = nil) falls back to current_tool
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = child_buf },
    })
    local diff_tool = hierarchy.get_session(child_buf).awaiting_approval
      and hierarchy.get_session(child_buf).awaiting_approval.tool
    local state_diff_tool = mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval
      and mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval.tool

    -- 2. Explicit tool name
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = child_buf, name = "run_command" },
    })
    local explicit_tool = hierarchy.get_session(child_buf).awaiting_approval
      and hierarchy.get_session(child_buf).awaiting_approval.tool

    -- 3. ToolApprovalFinished clears it
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalFinished",
      data = { bufnr = child_buf, choice = "Accept" },
    })
    local after_fin = hierarchy.get_session(child_buf).awaiting_approval

    -- 4. Stopped without ToolApprovalFinished safety-clears it
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = child_buf, name = "run_command" },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatStopped",
      data = { bufnr = child_buf },
    })
    local after_stop = hierarchy.get_session(child_buf).awaiting_approval
    local state_after_stop = mgr:get_parent(parent_buf).subagents[child_buf].awaiting_approval

    navigation.refresh_winbar = orig_refresh
    status_board.render_now = orig_render_now

    return {
      diff_tool = diff_tool,
      state_diff_tool = state_diff_tool,
      explicit_tool = explicit_tool,
      after_fin = after_fin,
      after_stop = after_stop,
      state_after_stop = state_after_stop,
      refreshed_parent = vim.tbl_contains(refreshed, parent_buf),
      refreshed_child = vim.tbl_contains(refreshed, child_buf),
      rendered_parent = vim.tbl_contains(rendered, parent_buf),
    }
  ]])

  expect.equality(res.diff_tool, "edit_file")
  expect.equality(res.state_diff_tool, "edit_file")
  expect.equality(res.explicit_tool, "run_command")
  expect.equality(res.after_fin, nil)
  expect.equality(res.after_stop, nil)
  expect.equality(res.state_after_stop, nil)
  expect.equality(res.refreshed_parent, true)
  expect.equality(res.refreshed_child, true)
  expect.equality(res.rendered_parent, true)
end

return T
