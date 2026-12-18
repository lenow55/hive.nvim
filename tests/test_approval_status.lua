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

    vim.wait(500, function()
      return vim.tbl_contains(refreshed, parent_buf)
        and vim.tbl_contains(refreshed, child_buf)
        and vim.tbl_contains(rendered, parent_buf)
    end, 10)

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

T["approval_status"]["status.detect_highlight highlights approval lines with DiagnosticWarn"] = function()
  local res = child.lua([[
    local status = require("hive.tools.subagent.status")
    return {
      task_hl = status.detect_highlight("    ⚠ Approval required: `run_command` | ToolCalls: 2"),
      team_hl = status.detect_highlight("    dev ⚠ approval (`edit_file`) [gpt-5] -> task_1"),
      plain_hl = status.detect_highlight("    ⚠ Approval required"),
    }
  ]])

  expect.equality(res.task_hl, "DiagnosticWarn")
  expect.equality(res.team_hl, "DiagnosticWarn")
  expect.equality(res.plain_hl, "DiagnosticWarn")
end

T["approval_status"]["task status board renders approval required for named and nil tools"] = function()
  local res = child.lua([=[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end, info = function() end, warn = function() end, error = function() end, trace = function() end,
    }
    package.loaded["codecompanion.config"] = { constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" } }
    local hierarchy = require("hive.agents.hierarchy")
    local status_board = require("hive.tools.subagent.status_board")
    local subagent = require("hive.tools.subagent")

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })

    subagent.lifecycle.spawn_child = function(args)
      hierarchy.create_session({
        bufnr = child_buf,
        parent_bufnr = args.parent_chat.bufnr,
        agent_name = args.agent_name,
        agent_type = "subagent",
        description = args.description,
      })
      hierarchy.set_status(child_buf, "running")
      return { bufnr = child_buf, messages = {}, ui = {} }, child_buf
    end
    subagent.lifecycle.setup_listeners = function() return 1 end
    subagent.lifecycle.cleanup_listeners = function() end

    require("hive.config").setup({ tools = { async_delivery = true } })
    local task_tool = require("hive.tools.task")
    task_tool.cmds[1](
      { chat = { bufnr = parent_buf } },
      { tasks = { { subagent_type = "explore", description = "Inspect code", prompt = "Inspect" } } },
      { output_cb = function() end }
    )

    hierarchy.set_awaiting_approval(child_buf, "run_command")
    local board = status_board._boards[parent_buf]
    local named_lines = table.concat(board.providers[1].build_lines("⠋"), "\n")

    hierarchy.set_awaiting_approval(child_buf, nil)
    local nil_lines = table.concat(board.providers[1].build_lines("⠋"), "\n")

    -- Stop board timer cleanly
    for _, key in ipairs(vim.deepcopy(board.keys)) do
      status_board.unregister(key, parent_buf)
    end

    return {
      named_lines = named_lines,
      nil_lines = nil_lines,
    }
  ]=])

  expect.equality(res.named_lines:find("⚠ Approval required: `run_command`", 1, true) ~= nil, true)
  expect.equality(res.nil_lines:find("⚠ Approval required", 1, true) ~= nil, true)
  expect.equality(res.nil_lines:find("nil", 1, true) == nil, true)
end

T["approval_status"]["consult status board renders approval required when child awaits approval"] = function()
  local res = child.lua([=[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end, info = function() end, warn = function() end, error = function() end, trace = function() end,
    }
    package.loaded["codecompanion.config"] = { constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" } }
    local hierarchy = require("hive.agents.hierarchy")
    local status_board = require("hive.tools.subagent.status_board")
    local subagent = require("hive.tools.subagent")

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })

    subagent.lifecycle.spawn_child = function(args)
      hierarchy.create_session({
        bufnr = child_buf,
        parent_bufnr = args.parent_chat.bufnr,
        agent_name = args.agent_name,
        agent_type = "subagent",
        description = args.description,
      })
      hierarchy.set_status(child_buf, "running")
      return { bufnr = child_buf, messages = {}, ui = {} }, child_buf
    end
    subagent.lifecycle.setup_listeners = function() return 1 end
    subagent.lifecycle.cleanup_listeners = function() end

    require("hive.config").setup({ tools = { async_delivery = true } })
    local consult = require("hive.tools.consult")
    consult.cmds[1](
      { chat = { bufnr = parent_buf } },
      { advisor_type = "sage", question = "Review?", description = "Arch check" },
      { output_cb = function() end }
    )

    hierarchy.set_awaiting_approval(child_buf, "edit_file")
    local board = status_board._boards[parent_buf]
    local lines = table.concat(board.providers[1].build_lines("⠋"), "\n")

    for _, key in ipairs(vim.deepcopy(board.keys)) do
      status_board.unregister(key, parent_buf)
    end

    return lines
  ]=])

  expect.equality(res:find("⚠ Approval required: `edit_file`", 1, true) ~= nil, true)
end

T["approval_status"]["team status board renders approval status for running teammate awaiting approval"] = function()
  local res = child.lua([=[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end, info = function() end, warn = function() end, error = function() end, trace = function() end,
    }
    package.loaded["codecompanion.config"] = { constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" } }
    local hierarchy = require("hive.agents.hierarchy")
    local runtime_mod = require("hive.team.runtime")

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local mate_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = mate_buf, parent_bufnr = parent_buf, agent_name = "dev", agent_type = "subagent" })
    hierarchy.set_status(mate_buf, "running")
    hierarchy.set_awaiting_approval(mate_buf, "run_command")

    local team = runtime_mod.TeamRuntime.new({
      manager_chat = { bufnr = parent_buf, messages = {} },
      name = "alpha",
    })
    team.teammates["dev"] = {
      name = "dev",
      bufnr = mate_buf,
      status = "running",
      current_tool = "run_command",
      resolved_model_label = "gpt-5",
    }
    team.state.members["dev"] = { current_task_id = "task_1" }

    local lines_named = table.concat(team:_build_board_lines("⠋"), "\n")
    hierarchy.set_awaiting_approval(mate_buf, nil)
    -- clear current_tool so fallback is nil
    hierarchy.get_session(mate_buf).current_tool = nil
    hierarchy.set_awaiting_approval(mate_buf, nil)
    local lines_nil = table.concat(team:_build_board_lines("⠋"), "\n")

    team:_unregister_status_board()

    return {
      lines_named = lines_named,
      lines_nil = lines_nil,
    }
  ]=])

  expect.equality(res.lines_named:find("⚠ approval (`run_command`)", 1, true) ~= nil, true)
  expect.equality(res.lines_nil:find("⚠ approval", 1, true) ~= nil, true)
  expect.equality(res.lines_nil:find("nil", 1, true) == nil, true)
end

T["approval_status"]["winbar renders self and child approval badges including plain chats without named agents"] = function()
  local res = child.lua([=[
    local state = require("hive.state")
    local hierarchy = require("hive.agents.hierarchy")
    local navigation = require("hive.agents.navigation")
    local agents = require("hive.agents")

    state.setup({})
    agents._setup_chat_events()

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local c1 = vim.api.nvim_create_buf(false, true)
    local c2 = vim.api.nvim_create_buf(false, true)
    local plain_buf = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = c1, parent_bufnr = parent_buf, agent_name = "impl1", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = c2, parent_bufnr = parent_buf, agent_name = "impl2", agent_type = "subagent" })
    hierarchy.set_status(c1, "running")
    hierarchy.set_status(c2, "running")

    -- Open windows displaying parent_buf, c1, and plain_buf
    vim.api.nvim_set_current_buf(parent_buf)
    local parent_win = vim.api.nvim_get_current_win()
    vim.cmd("split")
    vim.api.nvim_set_current_buf(c1)
    local child_win = vim.api.nvim_get_current_win()
    vim.cmd("split")
    vim.api.nvim_set_current_buf(plain_buf)
    local plain_win = vim.api.nvim_get_current_win()

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = c1, name = "run_command" },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = c2, name = "edit_file" },
    })
    vim.wait(500, function()
      return vim.wo[child_win].winbar:find("run_command", 1, true) ~= nil
        and vim.wo[parent_win].winbar:find("2 approval", 1, true) ~= nil
    end)

    local child_wb = vim.wo[child_win].winbar
    local parent_wb = vim.wo[parent_win].winbar

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = plain_buf, name = "edit_file" },
    })
    vim.wait(500, function()
      return vim.wo[plain_win].winbar:find("edit_file", 1, true) ~= nil
    end)
    local plain_wb_before = vim.wo[plain_win].winbar

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalFinished",
      data = { bufnr = plain_buf, choice = "Accept" },
    })
    vim.wait(500, function()
      return vim.wo[plain_win].winbar == ""
    end)
    local plain_wb_after = vim.wo[plain_win].winbar

    return {
      child_wb = child_wb,
      parent_wb = parent_wb,
      plain_wb_before = plain_wb_before,
      plain_wb_after = plain_wb_after,
    }
  ]=])

  expect.equality(res.child_wb:find("⚠ approval: run_command", 1, true) ~= nil, true)
  expect.equality(res.parent_wb:find("⚠ 2 approval", 1, true) ~= nil, true)
  expect.equality(res.plain_wb_before:find("⚠ approval: edit_file", 1, true) ~= nil, true)
  expect.equality(res.plain_wb_after, "")
end

T["approval_status"]["plain chat winbar clears on ChatStopped with spinner active, tears down auto-attached winbar, and escapes percent"] = function()
  local res = child.lua([=[
    local state = require("hive.state")
    local spinner = require("hive.spinner")
    local agents = require("hive.agents")
    local navigation = require("hive.agents.navigation")

    -- Real startup order: spinner.setup() BEFORE agents._setup_chat_events()
    spinner.setup({ window = { enabled = false }, winbar = { enabled = false } })
    agents._setup_chat_events()

    local plain_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_option_value("filetype", "codecompanion", { buf = plain_buf })
    vim.api.nvim_set_current_buf(plain_buf)
    local win = vim.api.nvim_get_current_win()

    -- Tool name containing '%' must be escaped so winbar never errors
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionToolApprovalRequested",
      data = { bufnr = plain_buf, name = "mcp%tool" },
    })
    vim.wait(500, function()
      return vim.wo[win].winbar:find("approval:", 1, true) ~= nil
    end)
    local wb_during = vim.wo[win].winbar

    -- Stop chat WITHOUT firing ToolApprovalFinished (even with no prior ChatSubmitted)
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatStopped",
      data = { bufnr = plain_buf },
    })
    vim.wait(500, function()
      return vim.wo[win].winbar == "" and navigation._winbar_state[plain_buf] == nil
    end)
    local wb_after_stop = vim.wo[win].winbar
    local state_torn_down = navigation._winbar_state[plain_buf] == nil

    -- Third-party winbar must NOT be clobbered on WinEnter after auto-teardown
    vim.wo[win].winbar = "custom-winbar"
    vim.api.nvim_exec_autocmds("WinEnter", { buffer = plain_buf })
    vim.wait(50)
    local wb_after_winenter = vim.wo[win].winbar

    return {
      wb_during = wb_during,
      wb_after_stop = wb_after_stop,
      state_torn_down = state_torn_down,
      wb_after_winenter = wb_after_winenter,
      state_approval_after = state.instance():get_parent(plain_buf) and state.instance():get_parent(plain_buf).awaiting_approval,
    }
  ]=])

  expect.equality(res.wb_during:find("mcp%%tool", 1, true) ~= nil, true)
  expect.equality(res.wb_after_stop, "")
  expect.equality(res.state_torn_down, true)
  expect.equality(res.wb_after_winenter, "custom-winbar")
  expect.equality(res.state_approval_after, nil)
end

T["approval_status"]["synthetic child approval entry is removed on finish and duplicate approval calls do not re-emit"] = function()
  local res = child.lua([=[
    local state = require("hive.state")
    local hierarchy = require("hive.agents.hierarchy")
    state.setup({})
    local mgr = state.instance()

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local mate_buf = vim.api.nvim_create_buf(false, true)
    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = mate_buf, parent_bufnr = parent_buf, agent_name = "dev", agent_type = "subagent" })
    hierarchy.set_status(mate_buf, "running")

    local emits = 0
    mgr:on("parent_updated", function() emits = emits + 1 end)

    -- Team teammate never fired on_subagent_started, so state creates a synthetic entry
    mgr:on_tool_approval_requested(mate_buf, "run_command")
    local emits_after_first = emits
    mgr:on_tool_approval_requested(mate_buf, "run_command")
    local emits_after_dup_req = emits

    local has_during = mgr:get_parent(parent_buf).subagents[mate_buf] ~= nil

    mgr:on_tool_approval_finished(mate_buf)
    local emits_after_fin = emits
    mgr:on_tool_approval_finished(mate_buf)
    local emits_after_dup_fin = emits

    local entry_after_fin = mgr:get_parent(parent_buf).subagents[mate_buf]

    return {
      has_during = has_during,
      entry_after_fin = entry_after_fin,
      dup_req_delta = emits_after_dup_req - emits_after_first,
      dup_fin_delta = emits_after_dup_fin - emits_after_fin,
    }
  ]=])

  expect.equality(res.has_during, true)
  expect.equality(res.entry_after_fin, nil)
  expect.equality(res.dup_req_delta, 0)
  expect.equality(res.dup_fin_delta, 0)
end

T["approval_status"]["status.detect_highlight does not mis-highlight normal lines containing the word approval"] = function()
  local res = child.lua([[
    local status = require("hive.tools.subagent.status")
    return {
      team_working = status.detect_highlight("    dev ⠋ working (`read_file`) [gpt-5] -> fix_approval"),
      swarm_working = status.detect_highlight("    dev: working -> fix_approval"),
      real_approval = status.detect_highlight("    dev ⚠ approval (`run_command`) [gpt-5] -> fix_approval"),
    }
  ]])

  expect.equality(res.team_working, "Comment")
  expect.equality(res.swarm_working, "WarningMsg")
  expect.equality(res.real_approval, "DiagnosticWarn")
end

return T
