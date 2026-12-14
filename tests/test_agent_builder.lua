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

        -- Hard trap: codecompanion.skills MUST NEVER be required or loaded.
        package.loaded["codecompanion.skills"] = nil
        package.preload["codecompanion.skills"] = function()
          error("FORBIDDEN: codecompanion.skills must never be loaded")
        end

        package.loaded["hive.builder.skills"] = nil
        package.loaded["hive.builder.catalog"] = nil
        package.loaded["hive.builder.blueprints"] = nil
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["builder_core"] = new_set()

T["builder_core"]["skills: reads exclusively from codecompanion._extensions.agentskills and never loads codecompanion.skills"] = function()
  local res = child.lua([[
    local raw_skills = {
      zebra = {
        name = function() return "zebra" end,
        description = function() return "Zebra skill" end,
        read_content = function() return "Zebra content" end,
        opts = { scripts_require_approval = true },
      },
      tdd = {
        name = function() return "tdd" end,
        description = function() return "Test-driven development" end,
        read_content = function() return "Write failing test first." end,
        opts = { scripts_require_approval = false },
      },
      alpha = {
        name = function() return "alpha" end,
        description = function() return "Alpha skill" end,
        read_content = function() return "Alpha content" end,
        opts = { scripts_require_approval = true },
      },
    }

    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function()
        return raw_skills
      end,
      get_skill = function(name)
        return raw_skills[name]
      end,
    }

    local skills = require("hive.builder.skills")
    local listed = skills.list_skills()
    local fetched = skills.get_skill("tdd")

    local chat = {
      bufnr = vim.api.nvim_create_buf(false, true),
      messages = {},
      context_items = {
        { id = "<file>foo.lua</file>" },
      },
    }
    function chat:add_message(data, opts)
      table.insert(self.messages, {
        role = data.role,
        content = data.content,
        opts = opts,
      })
    end

    local injected_first = skills.inject_into_chat(chat, { "tdd", "tdd" })
    -- Second call with existing context item must not duplicate context_items entry
    local injected_second = skills.inject_into_chat(chat, { "tdd" })

    return {
      listed = listed,
      fetched_name = fetched and fetched:name() or nil,
      injected_first = injected_first,
      injected_second = injected_second,
      messages = chat.messages,
      context_items = chat.context_items,
      builtin_skills_loaded = package.loaded["codecompanion.skills"] ~= nil,
    }
  ]])

  expect.equality(res.builtin_skills_loaded, false)
  expect.equality(#res.listed, 3)
  expect.equality(res.listed[1], {
    name = "alpha",
    description = "Alpha skill",
    scripts_require_approval = true,
  })
  expect.equality(res.listed[2], {
    name = "tdd",
    description = "Test-driven development",
    scripts_require_approval = false,
  })
  expect.equality(res.listed[3], {
    name = "zebra",
    description = "Zebra skill",
    scripts_require_approval = true,
  })
  expect.equality(res.fetched_name, "tdd")
  expect.equality(res.injected_first, { "tdd" })
  expect.equality(res.injected_second, { "tdd" })
  expect.equality(res.messages[1], {
    role = "system",
    content = '<agent-skill name="tdd">\nWrite failing test first.\n</agent-skill>',
    opts = { visible = false },
  })
  expect.equality(res.context_items, {
    { id = "<file>foo.lua</file>" },
    { id = "<editor_context>skill:tdd</editor_context>" },
  })
end

T["builder_core"]["skills: handles absent agentskills extension and missing skill at spawn time cleanly"] = function()
  local res = child.lua([[
    local warnings = {}
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function(_, fmt_str, ...)
        table.insert(warnings, string.format(fmt_str, ...))
      end,
      error = function() end,
      trace = function() end,
    }

    package.loaded["codecompanion._extensions.agentskills"] = nil
    package.preload["codecompanion._extensions.agentskills"] = function()
      error("module 'codecompanion._extensions.agentskills' not found")
    end

    local skills = require("hive.builder.skills")
    local empty_list = skills.list_skills()
    local absent_skill = skills.get_skill("tdd")

    local chat_absent = {
      messages = {},
      context_items = {},
      add_message = function(self, data, opts)
        table.insert(self.messages, { role = data.role, content = data.content, opts = opts })
      end,
    }
    local injected_when_absent = skills.inject_into_chat(chat_absent, { "tdd" })

    -- Now extension exists, but one approved skill disappeared before spawn
    local live_skills = {
      tdd = {
        name = function() return "tdd" end,
        description = function() return "TDD" end,
        read_content = function() return "TDD rules" end,
        opts = { scripts_require_approval = false },
      },
    }
    package.preload["codecompanion._extensions.agentskills"] = nil
    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function() return live_skills end,
      get_skill = function(name) return live_skills[name] end,
    }

    local chat_partial = {
      messages = {},
      context_items = {},
      add_message = function(self, data, opts)
        table.insert(self.messages, { role = data.role, content = data.content, opts = opts })
      end,
    }
    local injected_partial = skills.inject_into_chat(chat_partial, { "tdd", "deleted_skill" })

    return {
      empty_list = empty_list,
      absent_skill = absent_skill,
      injected_when_absent = injected_when_absent,
      absent_msg_count = #chat_absent.messages,
      injected_partial = injected_partial,
      partial_messages = chat_partial.messages,
      partial_context = chat_partial.context_items,
      warnings = warnings,
      builtin_skills_loaded = package.loaded["codecompanion.skills"] ~= nil,
    }
  ]])

  expect.equality(res.builtin_skills_loaded, false)
  expect.equality(res.empty_list, {})
  expect.equality(res.absent_skill == nil or res.absent_skill == vim.NIL, true)
  expect.equality(res.injected_when_absent, {})
  expect.equality(res.absent_msg_count, 0)
  expect.equality(res.injected_partial, { "tdd" })
  expect.equality(#res.partial_messages, 1)
  expect.equality(res.partial_context, {
    { id = "<editor_context>skill:tdd</editor_context>" },
  })
  expect.equality(#res.warnings >= 2, true)
  expect.equality(res.warnings[#res.warnings]:find("deleted_skill", 1, true) ~= nil, true)
end

T["builder_core"]["catalog: discovers tools/MCP groups, excludes forbidden manager tools, validates specs, and couples load_skill_file without run_skill_script"] = function()
  local res = child.lua([[
    local raw_skills = {
      tdd = {
        name = function() return "tdd" end,
        description = function() return "TDD workflow" end,
        read_content = function() return "TDD" end,
        opts = { scripts_require_approval = true },
      },
      sql = {
        name = function() return "sql" end,
        description = function() return "Postgres query patterns" end,
        read_content = function() return "SQL" end,
        opts = { scripts_require_approval = false },
      },
    }
    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function() return raw_skills end,
      get_skill = function(name) return raw_skills[name] end,
    }

    local chat_config = require("hive.agents.chat_config")
    chat_config.clear_all()

    local bufnr = vim.api.nvim_create_buf(false, true)
    chat_config.set_allowed_agents(bufnr, { "implementer", "tester" })

    local refreshed_tools_cfg = {
      read_file = { description = "Read a file" },
      edit_file = { description = "Edit a file" },
      create_file = { description = "Create a file" },
      delete_file = { description = "Delete a file" },
      run_command = { description = "Run shell commands" },
      activate_skill = { description = "Activate an agent skill", visible = false },
      load_skill_file = { description = "Read a file inside a skill", visible = false },
      run_skill_script = { description = "Run a script inside a skill", visible = false },
      postgres_query = {
        description = "Execute read-only SQL",
        visible = false,
        opts = { _mcp_info = { server = "postgres" } },
      },
      -- Forbidden manager / worker / interactive tools that must be excluded
      swarm = { description = "Swarm manager" },
      team = { description = "Team manager" },
      build_agent = { description = "Build agent" },
      propose_agents = { description = "Propose agents" },
      enter_plan_mode = { description = "Enter plan" },
      exit_plan_mode = { description = "Exit plan" },
      ask_questions = { description = "Ask questions", visible = false },
      claim_task = { description = "Claim task" },
      complete_task = { description = "Complete task" },
      block_task = { description = "Block task" },
      release_task = { description = "Release task" },
      send_message = { description = "Send message" },
      get_team_status = { description = "Get status" },
      lock_file = { description = "Lock file" },
      unlock_file = { description = "Unlock file" },
      groups = {
        postgres = {
          description = "Tools from MCP Server `postgres`",
          tools = { "postgres_query" },
        },
        agent_build = {
          description = "Agent: build",
          tools = { "read_file", "team" },
          hide_in_help_window = true,
        },
        agent_explorer = {
          description = "Agent: explorer",
          tools = { "read_file" },
          hide_in_help_window = true,
        },
        agent_skills = {
          description = "Agent skills group",
          tools = { "activate_skill", "load_skill_file", "run_skill_script" },
        },
      },
      opts = { approval_mode = "ask" },
    }

    local parent_chat = {
      bufnr = bufnr,
      adapter = {
        name = "openai",
        schema = { model = { default = "gpt-5-mini" } },
      },
      tools = {
        refresh = function(self, _opts)
          self.tools_config = refreshed_tools_cfg
          return self
        end,
      },
    }

    local catalog = require("hive.builder.catalog")
    local snap = catalog.build_snapshot(parent_chat)
    local prompt = catalog.format_for_prompt(snap)

    local _, err_unknown_tool = catalog.validate_spec({
      name = "bad_tool_agent",
      base_preset = "implementer",
      tools = { "fake_tool" },
      skills = {},
    }, snap)

    local _, err_excluded_tool = catalog.validate_spec({
      name = "evil_agent",
      base_preset = "implementer",
      tools = { "read_file", "team" },
      skills = {},
    }, snap)

    local _, err_unknown_skill = catalog.validate_spec({
      name = "bad_skill_agent",
      base_preset = "implementer",
      tools = { "read_file" },
      skills = { "nonexistent_skill" },
    }, snap)

    local _, err_disabled_preset = catalog.validate_spec({
      name = "disabled_preset_agent",
      base_preset = "team_worker",
      tools = { "read_file" },
      skills = {},
    }, snap)

    local valid_coupled, err_valid_coupled = catalog.validate_spec({
      name = "tdd_coder",
      base_preset = "implementer",
      tools = { "read_file", "postgres" },
      skills = { "tdd" },
      system_prompt = "You are a TDD specialist.",
    }, snap)

    local valid_with_script, err_with_script = catalog.validate_spec({
      name = "script_runner",
      base_preset = "tester",
      tools = { "read_file", "run_skill_script" },
      skills = { "tdd" },
    }, snap)

    return {
      excluded_has_swarm = catalog.EXCLUDED_TOOLS.swarm == true,
      excluded_has_team = catalog.EXCLUDED_TOOLS.team == true,
      excluded_has_build_agent = catalog.EXCLUDED_TOOLS.build_agent == true,
      excluded_has_propose_agents = catalog.EXCLUDED_TOOLS.propose_agents == true,
      excluded_has_enter_plan = catalog.EXCLUDED_TOOLS.enter_plan_mode == true,
      excluded_has_exit_plan = catalog.EXCLUDED_TOOLS.exit_plan_mode == true,
      excluded_has_ask_questions = catalog.EXCLUDED_TOOLS.ask_questions == true,
      excluded_has_complete_task = catalog.EXCLUDED_TOOLS.complete_task == true,

      tool_swarm = snap.tool_index["swarm"],
      tool_team = snap.tool_index["team"],
      tool_build_agent = snap.tool_index["build_agent"],
      tool_propose_agents = snap.tool_index["propose_agents"],
      tool_complete_task = snap.tool_index["complete_task"],
      tool_ask_questions = snap.tool_index["ask_questions"],
      group_agent_build = snap.group_index["agent_build"],
      group_agent_explorer = snap.group_index["agent_explorer"],
      group_agent_skills = snap.group_index["agent_skills"],

      group_postgres = snap.group_index["postgres"],
      tool_postgres_query = snap.tool_index["postgres_query"],
      tool_run_command = snap.tool_index["run_command"],
      tool_delete_file = snap.tool_index["delete_file"],
      tool_activate_skill = snap.tool_index["activate_skill"],
      tool_load_skill_file = snap.tool_index["load_skill_file"],
      tool_run_skill_script = snap.tool_index["run_skill_script"],
      tool_list_directory = snap.tool_index["list_directory"],

      preset_implementer = snap.preset_index["implementer"] ~= nil,
      preset_tester = snap.preset_index["tester"] ~= nil,
      preset_team_worker = snap.preset_index["team_worker"] ~= nil,
      skill_tdd = snap.skill_index["tdd"] ~= nil,

      prompt = prompt,
      err_unknown_tool = err_unknown_tool,
      err_excluded_tool = err_excluded_tool,
      err_unknown_skill = err_unknown_skill,
      err_disabled_preset = err_disabled_preset,
      valid_coupled = valid_coupled,
      err_valid_coupled = err_valid_coupled,
      valid_with_script = valid_with_script,
      err_with_script = err_with_script,
    }
  ]])

  expect.equality(res.excluded_has_swarm, true)
  expect.equality(res.excluded_has_team, true)
  expect.equality(res.excluded_has_build_agent, true)
  expect.equality(res.excluded_has_propose_agents, true)
  expect.equality(res.excluded_has_enter_plan, true)
  expect.equality(res.excluded_has_exit_plan, true)
  expect.equality(res.excluded_has_ask_questions, true)
  expect.equality(res.excluded_has_complete_task, true)

  expect.equality(res.tool_swarm == nil or res.tool_swarm == vim.NIL, true)
  expect.equality(res.tool_team == nil or res.tool_team == vim.NIL, true)
  expect.equality(res.tool_build_agent == nil or res.tool_build_agent == vim.NIL, true)
  expect.equality(res.tool_propose_agents == nil or res.tool_propose_agents == vim.NIL, true)
  expect.equality(res.tool_complete_task == nil or res.tool_complete_task == vim.NIL, true)
  expect.equality(res.tool_ask_questions == nil or res.tool_ask_questions == vim.NIL, true)
  expect.equality(res.group_agent_build == nil or res.group_agent_build == vim.NIL, true)
  expect.equality(res.group_agent_explorer == nil or res.group_agent_explorer == vim.NIL, true)
  expect.equality(res.group_agent_skills == nil or res.group_agent_skills == vim.NIL, true)

  expect.equality(vim.tbl_contains(res.group_postgres.tags, "mcp"), true)
  expect.equality(vim.tbl_contains(res.tool_postgres_query.tags, "mcp"), true)
  expect.equality(vim.tbl_contains(res.tool_run_command.tags, "shell"), true)
  expect.equality(vim.tbl_contains(res.tool_delete_file.tags, "danger"), true)
  expect.equality(vim.tbl_contains(res.tool_activate_skill.tags, "skills"), true)
  expect.equality(vim.tbl_contains(res.tool_load_skill_file.tags, "skills"), true)
  expect.equality(vim.tbl_contains(res.tool_run_skill_script.tags, "skills"), true)
  expect.equality(vim.tbl_contains(res.tool_run_skill_script.tags, "shell"), true)
  expect.equality(res.tool_list_directory ~= nil and res.tool_list_directory ~= vim.NIL, true)
  expect.equality(vim.tbl_contains(res.tool_list_directory.tags, "read"), true)

  expect.equality(res.preset_implementer, true)
  expect.equality(res.preset_tester, true)
  expect.equality(res.preset_team_worker, false)
  expect.equality(res.skill_tdd, true)

  expect.equality(res.prompt:find("[shell]", 1, true) ~= nil, true)
  expect.equality(res.prompt:find("[danger]", 1, true) ~= nil, true)
  expect.equality(res.prompt:find("[mcp]", 1, true) ~= nil, true)
  expect.equality(res.prompt:find("[skills]", 1, true) ~= nil, true)

  expect.equality(type(res.err_unknown_tool), "string")
  expect.equality(res.err_unknown_tool:find("fake_tool", 1, true) ~= nil, true)
  expect.equality(type(res.err_excluded_tool), "string")
  expect.equality(res.err_excluded_tool:find("team", 1, true) ~= nil, true)
  expect.equality(type(res.err_unknown_skill), "string")
  expect.equality(res.err_unknown_skill:find("nonexistent_skill", 1, true) ~= nil, true)
  expect.equality(type(res.err_disabled_preset), "string")
  expect.equality(res.err_disabled_preset:find("team_worker", 1, true) ~= nil, true)

  expect.equality(res.err_valid_coupled == nil or res.err_valid_coupled == vim.NIL, true)
  expect.equality(vim.tbl_contains(res.valid_coupled.tools, "read_file"), true)
  expect.equality(vim.tbl_contains(res.valid_coupled.tools, "postgres"), true)
  expect.equality(vim.tbl_contains(res.valid_coupled.tools, "load_skill_file"), true)
  expect.equality(vim.tbl_contains(res.valid_coupled.tools, "run_skill_script"), false)

  expect.equality(res.err_with_script == nil or res.err_with_script == vim.NIL, true)
  expect.equality(vim.tbl_contains(res.valid_with_script.tools, "load_skill_file"), true)
  expect.equality(vim.tbl_contains(res.valid_with_script.tools, "run_skill_script"), true)
end

T["builder_core"]["blueprints: enqueue -> approve freezes immutable bp_N, delivers on batch settle, and clear(bufnr) purges on chat close"] = function()
  local res = child.lua([[
    local raw_skills = {
      tdd = {
        name = function() return "tdd" end,
        description = function() return "TDD workflow" end,
        read_content = function() return "TDD" end,
        opts = { scripts_require_approval = false },
      },
    }
    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function() return raw_skills end,
      get_skill = function(name) return raw_skills[name] end,
    }

    local bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = {
      bufnr = bufnr,
      current_request = nil,
      _compacting = false,
      tool_orchestrator = nil,
      submits = 0,
      buf_messages = {},
      messages = {},
      adapter = {
        name = "openai",
        schema = { model = { default = "gpt-5" } },
      },
      tools = {
        refresh = function(self)
          self.tools_config = {
            read_file = { description = "Read file" },
            edit_file = { description = "Edit file" },
            run_command = { description = "Run command" },
            load_skill_file = { description = "Load skill file", visible = false },
            groups = {},
          }
          return self
        end,
      },
      add_buf_message = function(self, data) table.insert(self.buf_messages, data) end,
      add_message = function(self, data) table.insert(self.messages, data) end,
      submit = function(self) self.submits = self.submits + 1 end,
    }

    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b)
        if b == bufnr then return parent_chat end
      end,
    }

    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    blueprints.clear_all()

    local snap = catalog.build_snapshot(parent_chat)
    local batch_info, batch_err = blueprints.enqueue_batch(parent_chat, {
      {
        name = "pg_dev",
        role = "Database Migration Developer",
        description = "Builds Postgres migrations",
        base_preset = "implementer",
        tools = { "read_file", "edit_file", "run_command" },
        skills = { "tdd" },
        system_prompt = "Write migrations carefully.",
      },
      {
        name = "extra_reviewer",
        role = "Extra Reviewer",
        description = "Optional reviewer",
        base_preset = "validator",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Review migrations.",
      },
    }, snap)

    local pending_before = blueprints.get_pending(bufnr)
    local pending_count_before = blueprints.pending_count(bufnr)
    local first_pending = blueprints.get_pending_by_id(bufnr, batch_info.pending_ids[1])

    -- Attempt invalid edit with excluded tool must fail cleanly without dropping pending
    local bad_bp, bad_edit_err = blueprints.approve(bufnr, batch_info.pending_ids[1], {
      tools = { "read_file", "swarm" },
    })

    local edits = {
      tools = { "read_file", "edit_file", "load_skill_file" },
      skills = { "tdd" },
      model_spec = { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" },
    }
    local bp1, approve_err = blueprints.approve(bufnr, batch_info.pending_ids[1], edits)

    -- Mutate caller edits AND returned blueprint table to test immutability
    edits.tools[1] = "MUTATED"
    edits.skills[1] = "MUTATED"
    edits.model_spec.model = "MUTATED"
    bp1.tools[1] = "MUTATED_RETURN"
    bp1.model_spec.model = "MUTATED_RETURN"

    local stored_bp1 = blueprints.get_approved(bufnr, bp1.id)
    stored_bp1.tools[2] = "MUTATED_GET"
    local stored_bp1_again = blueprints.get_approved(bufnr, bp1.id)

    local submits_mid_batch = parent_chat.submits
    local pending_count_mid = blueprints.pending_count(bufnr)

    local rejected_ok = blueprints.reject(bufnr, batch_info.pending_ids[2], "redundant role")
    local submits_after_settle = parent_chat.submits
    local pending_count_settled = blueprints.pending_count(bufnr)
    local approved_list = blueprints.list_approved(bufnr)

    -- Enqueue a second batch and wipe parent buffer before decision
    local batch2_info = blueprints.enqueue_batch(parent_chat, {
      {
        name = "late_worker",
        role = "Late Worker",
        base_preset = "team_worker",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Late work.",
      },
    }, snap)
    local pending_before_wipe = blueprints.pending_count(bufnr)

    vim.v.errmsg = ""
    vim.api.nvim_buf_delete(bufnr, { force = true })
    vim.wait(30)
    local errmsg_after_wipe = vim.v.errmsg

    local pending_after_wipe = blueprints.pending_count(bufnr)
    local approved_after_wipe = blueprints.get_approved(bufnr, bp1.id)
    local list_after_wipe = blueprints.list_approved(bufnr)
    local reject_after_wipe = blueprints.reject(bufnr, batch2_info.pending_ids[1], "too late")

    -- Second chat cleaned via CodeCompanionChatClosed
    local bufnr2 = vim.api.nvim_create_buf(false, true)
    local chat2 = {
      bufnr = bufnr2,
      submits = 0,
      buf_messages = {},
      messages = {},
      add_buf_message = function() end,
      add_message = function() end,
      submit = function(self) self.submits = self.submits + 1 end,
    }
    local batch3 = blueprints.enqueue_batch(chat2, {
      {
        name = "c2_worker",
        role = "Worker",
        base_preset = "team_worker",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work.",
      },
    }, snap)
    local pending_c2_before = blueprints.pending_count(bufnr2)
    vim.v.errmsg = ""
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatClosed",
      data = { bufnr = bufnr2 },
    })
    local errmsg_after_close = vim.v.errmsg
    local pending_c2_after = blueprints.pending_count(bufnr2)
    local reject_c2_after = blueprints.reject(bufnr2, batch3.pending_ids[1], "closed")

    return {
      batch_err = batch_err,
      batch_id = batch_info.batch_id,
      pending_ids_count = #batch_info.pending_ids,
      pending_before_count = #pending_before,
      pending_count_before = pending_count_before,
      first_pending_name = first_pending and first_pending.name or nil,
      bad_bp = bad_bp,
      bad_edit_err = bad_edit_err,
      approve_err = approve_err,
      bp1_id = bp1.id,
      stored_tools = stored_bp1_again.tools,
      stored_skills = stored_bp1_again.skills,
      stored_model = stored_bp1_again.model_spec,
      submits_mid_batch = submits_mid_batch,
      pending_count_mid = pending_count_mid,
      rejected_ok = rejected_ok,
      submits_after_settle = submits_after_settle,
      pending_count_settled = pending_count_settled,
      approved_list_len = #approved_list,
      delivery_tag = parent_chat.buf_messages[1] and parent_chat.buf_messages[1].content or "",
      delivery_content = parent_chat.messages[1] and parent_chat.messages[1].content or "",
      pending_before_wipe = pending_before_wipe,
      pending_after_wipe = pending_after_wipe,
      approved_after_wipe = approved_after_wipe,
      list_after_wipe = list_after_wipe,
      reject_after_wipe = reject_after_wipe,
      pending_c2_before = pending_c2_before,
      pending_c2_after = pending_c2_after,
      reject_c2_after = reject_c2_after,
      errmsg = errmsg_after_wipe .. errmsg_after_close,
    }
  ]])

  expect.equality(res.batch_err == nil or res.batch_err == vim.NIL, true)
  expect.equality(res.pending_ids_count, 2)
  expect.equality(res.pending_before_count, 2)
  expect.equality(res.pending_count_before, 2)
  expect.equality(res.first_pending_name, "pg_dev")
  expect.equality(res.bad_bp == nil or res.bad_bp == vim.NIL, true)
  expect.equality(type(res.bad_edit_err), "string")
  expect.equality(res.approve_err == nil or res.approve_err == vim.NIL, true)
  expect.equality(res.bp1_id, "bp_1")
  expect.equality(res.stored_tools, { "read_file", "edit_file", "load_skill_file" })
  expect.equality(res.stored_skills, { "tdd" })
  expect.equality(res.stored_model, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(res.submits_mid_batch, 0)
  expect.equality(res.pending_count_mid, 1)
  expect.equality(res.rejected_ok, true)
  expect.equality(res.submits_after_settle, 1)
  expect.equality(res.pending_count_settled, 0)
  expect.equality(res.approved_list_len, 1)
  expect.equality(res.delivery_tag, string.format("[agent_blueprint batch=%s]", res.batch_id))
  expect.equality(res.delivery_content:find("bp_1", 1, true) ~= nil, true)
  expect.equality(res.delivery_content:find("pg_dev", 1, true) ~= nil, true)
  expect.equality(res.delivery_content:find("redundant role", 1, true) ~= nil, true)
  expect.equality(res.pending_before_wipe, 1)
  expect.equality(res.pending_after_wipe, 0)
  expect.equality(res.approved_after_wipe == nil or res.approved_after_wipe == vim.NIL, true)
  expect.equality(res.list_after_wipe, {})
  expect.equality(res.reject_after_wipe, false)
  expect.equality(res.pending_c2_before, 1)
  expect.equality(res.pending_c2_after, 0)
  expect.equality(res.reject_c2_after, false)
  expect.equality(res.errmsg, "")
end

return T
