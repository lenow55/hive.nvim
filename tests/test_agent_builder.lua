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
        package.loaded["hive.builder.approval_ui"] = nil
        package.loaded["hive.builder.runner"] = nil
        package.loaded["hive.builder"] = nil
        package.loaded["hive.tools.build_agent"] = nil
        package.loaded["hive.tools"] = nil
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

T["builder_core"]["catalog: never resurrects Hive tools disabled in cc_config (enabled=false, nil predicate, throwing predicate)"] = function()
  local res = child.lua([[
    local raw_cc_tools = {
      read_file = { description = "Read a file" },
      list_directory = { description = "List directory", enabled = false },
      todoread = {
        description = "Read todos",
        enabled = function()
          return nil
        end,
      },
      todowrite = {
        description = "Write todos",
        enabled = function()
          error("predicate failure")
        end,
      },
      consult = {
        description = "Consult advisor",
        enabled = function(ctx)
          return ctx and ctx.adapter and ctx.adapter.name == "openai"
        end,
      },
      nil_pred_tool = {
        description = "Nil predicate CC tool",
        enabled = function()
          return nil
        end,
      },
      err_pred_tool = {
        description = "Error predicate CC tool",
        enabled = function()
          error("boom")
        end,
      },
      groups = {
        nil_group = {
          description = "Disabled by nil predicate",
          tools = { "read_file" },
          enabled = function()
            return nil
          end,
        },
        err_group = {
          description = "Disabled by throwing predicate",
          tools = { "read_file" },
          enabled = function()
            error("group boom")
          end,
        },
      },
      opts = { approval_mode = "ask" },
    }

    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = {
        chat = {
          tools = raw_cc_tools,
        },
      },
    }

    local bufnr = vim.api.nvim_create_buf(false, true)
    -- Simulate CodeCompanion Tools:refresh() stripping disabled tools from tools_config
    local parent_chat = {
      bufnr = bufnr,
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
      tools = {
        refresh = function(self)
          self.tools_config = {
            read_file = raw_cc_tools.read_file,
            consult = raw_cc_tools.consult,
            groups = {},
          }
          return self
        end,
      },
    }

    local catalog = require("hive.builder.catalog")
    local snap_refreshed = catalog.build_snapshot(parent_chat)

    -- Also verify fallback path (without parent_chat.tools) evaluates predicates identically
    local snap_raw = catalog.build_snapshot({
      bufnr = bufnr,
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
    })

    return {
      refreshed_read_file = snap_refreshed.tool_index["read_file"] ~= nil,
      refreshed_consult = snap_refreshed.tool_index["consult"] ~= nil,
      refreshed_list_directory = snap_refreshed.tool_index["list_directory"] ~= nil,
      refreshed_todoread = snap_refreshed.tool_index["todoread"] ~= nil,
      refreshed_todowrite = snap_refreshed.tool_index["todowrite"] ~= nil,
      refreshed_nil_pred = snap_refreshed.tool_index["nil_pred_tool"] ~= nil,
      refreshed_err_pred = snap_refreshed.tool_index["err_pred_tool"] ~= nil,
      raw_read_file = snap_raw.tool_index["read_file"] ~= nil,
      raw_consult = snap_raw.tool_index["consult"] ~= nil,
      raw_list_directory = snap_raw.tool_index["list_directory"] ~= nil,
      raw_todoread = snap_raw.tool_index["todoread"] ~= nil,
      raw_todowrite = snap_raw.tool_index["todowrite"] ~= nil,
      raw_nil_pred = snap_raw.tool_index["nil_pred_tool"] ~= nil,
      raw_err_pred = snap_raw.tool_index["err_pred_tool"] ~= nil,
      raw_nil_group = snap_raw.group_index["nil_group"] ~= nil,
      raw_err_group = snap_raw.group_index["err_group"] ~= nil,
    }
  ]])

  expect.equality(res.refreshed_read_file, true)
  expect.equality(res.refreshed_consult, true)
  expect.equality(res.refreshed_list_directory, false)
  expect.equality(res.refreshed_todoread, false)
  expect.equality(res.refreshed_todowrite, false)
  expect.equality(res.refreshed_nil_pred, false)
  expect.equality(res.refreshed_err_pred, false)
  expect.equality(res.raw_read_file, true)
  expect.equality(res.raw_consult, true)
  expect.equality(res.raw_list_directory, false)
  expect.equality(res.raw_todoread, false)
  expect.equality(res.raw_todowrite, false)
  expect.equality(res.raw_nil_pred, false)
  expect.equality(res.raw_err_pred, false)
  expect.equality(res.raw_nil_group, false)
  expect.equality(res.raw_err_group, false)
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

T["builder_workflow"] = new_set()

T["builder_workflow"]["build_agent returns immediately without blocking parent and never auto-opens approval UI"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }

    local tools_cfg = {
      read_file = { description = "Read a file" },
      edit_file = { description = "Edit a file" },
      file_search = { description = "Search files" },
      list_directory = { description = "List directory" },
      grep_search = { description = "Grep search" },
      opts = { approval_mode = "ask" },
      groups = {},
    }

    package.loaded["codecompanion.config"] = {
      constants = {
        SYSTEM_ROLE = "system",
        USER_ROLE = "user",
        LLM_ROLE = "llm",
      },
      interactions = {
        chat = {
          keymaps = {},
          tools = tools_cfg,
        },
        shared = { editor_context = { opts = {} } },
      },
    }

    local spawned_chats = {}
    local function make_chat(bufnr)
      local added_single_tools = {}
      local chat = {
        bufnr = bufnr,
        id = bufnr,
        hidden = true,
        status = "ready",
        current_request = nil,
        _compacting = false,
        tool_orchestrator = nil,
        submits = 0,
        messages = {},
        buf_messages = {},
        context_items = {},
        adapter = {
          name = "openai",
          type = "http",
          schema = { model = { default = "gpt-5" } },
        },
        tools = {
          refresh = function(self)
            self.tools_config = tools_cfg
            return self
          end,
        },
        added_single_tools = added_single_tools,
        add_message = function(self, data, opts)
          table.insert(self.messages, { role = data.role, content = data.content, opts = opts })
        end,
        add_buf_message = function(self, data)
          table.insert(self.buf_messages, data)
        end,
        remove_tagged_message = function() end,
        submit = function(self)
          self.submits = self.submits + 1
        end,
      }
      chat.tool_registry = {
        in_use = {},
        schemas = {},
        groups = {},
        add_single_tool = function(self, name, opts)
          self.in_use[name] = true
          if opts and opts.config and type(opts.config.callback) == "function" then
            local resolved = opts.config.callback()
            if resolved and resolved.schema then self.schemas["<tool>" .. name .. "</tool>"] = resolved.schema end
          end
          table.insert(added_single_tools, { name = name, visible = opts and opts.visible })
          return self
        end,
        add_group = function(self, name)
          self.groups[name] = {}
          return self
        end,
        add_tool_system_prompt = function() end,
      }
      return chat
    end

    local parent_bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = make_chat(parent_bufnr)
    local chats_by_buf = { [parent_bufnr] = parent_chat }

    package.loaded["codecompanion"] = {
      chat = function()
        local b = vim.api.nvim_create_buf(false, true)
        local c = make_chat(b)
        chats_by_buf[b] = c
        table.insert(spawned_chats, c)
        return c
      end,
      buf_get_chat = function(b)
        return chats_by_buf[b]
      end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b)
        return chats_by_buf[b]
      end,
    }

    -- Spy on notify_controller
    local notify_calls = {}
    package.loaded["hive.notify_controller"] = {
      instance = function()
        return {
          notify = function(_self, status, message)
            table.insert(notify_calls, { status = status, message = message })
          end,
        }
      end,
    }

    -- Enable gts on parent so approval inheritance is verified on agent_builder child
    local approval = require("hive.tools.subagent.approval")
    local approvals_cc = require("codecompanion.interactions.chat.tools.approvals")
    approvals_cc:set_mode(parent_bufnr, { mode = "yolo" })
    approval.enable(parent_bufnr)

    local approval_ui = require("hive.builder.approval_ui")
    local open_calls = 0
    local orig_open = approval_ui.open
    approval_ui.open = function(...)
      open_calls = open_calls + 1
      return orig_open(...)
    end

    local blueprints = require("hive.builder.blueprints")
    blueprints.clear_all()
    local runner = require("hive.builder.runner")
    local build_agent = require("hive.tools.build_agent")
    local status_board = require("hive.tools.subagent.status_board")
    local tools_hub = require("hive.tools")

    local build_res = build_agent.cmds[1]({ chat = parent_chat }, {
      requests = {
        {
          purpose = "Build Postgres migrations",
          role = "pg_dev",
          suggested_preset = "implementer",
        },
      },
    }, { output_cb = function() end })

    local child1 = spawned_chats[1]
    local child1_approval_mode = child1 and approvals_cc:get_mode(child1.bufnr) or nil

    local propose_tool = tools_hub.get("propose_agents")
    local propose_res = propose_tool.cmds[1]({ chat = child1 }, {
      agents = {
        {
          name = "pg_dev",
          base_preset = "implementer",
          role = "Database Migration Developer",
          description = "Postgres migrations",
          tools = { "read_file", "edit_file" },
          skills = {},
          system_prompt = "Write safe SQL migrations.",
        },
      },
    }, {})

    local pending_after_propose = blueprints.pending_count(parent_bufnr)
    local board = status_board._boards[parent_bufnr]
    local board_lines = {}
    if board then
      for _, p in ipairs(board.providers) do
        if p.is_active() then
          for _, line in ipairs(p.build_lines("⠋")) do
            table.insert(board_lines, line)
          end
        end
      end
    end

    -- Child finishes turn after propose_agents succeeded: must NOT deliver duplicate failure
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = child1.bufnr },
    })
    vim.wait(20)
    local parent_submits_after_clean_done = parent_chat.submits

    -- Second job exits without calling propose_agents: MUST deliver error to parent_chat
    local build_res_2 = build_agent.cmds[1]({ chat = parent_chat }, {
      requests = {
        {
          purpose = "Broken run",
          role = "broken_dev",
        },
      },
    }, { output_cb = function() end })
    local child2 = spawned_chats[2]
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatDone",
      data = { bufnr = child2.bufnr },
    })
    vim.wait(20)
    local parent_submits_after_failed_done = parent_chat.submits
    local failed_delivery_msg = parent_chat.messages[#parent_chat.messages]
        and parent_chat.messages[#parent_chat.messages].content
      or ""

    local propose_visible = nil
    for _, entry in ipairs(child1.added_single_tools) do
      if entry.name == "propose_agents" then propose_visible = entry.visible end
    end

    local has_catalog_prompt = false
    for _, msg in ipairs(child1.messages) do
      if type(msg.content) == "string" and msg.content:find("<live_agent_catalog>", 1, true) then
        has_catalog_prompt = true
      end
    end

    return {
      build_status = build_res and build_res.status or nil,
      build_data = build_res and build_res.data or "",
      build_status_2 = build_res_2 and build_res_2.status or nil,
      open_calls = open_calls,
      propose_status = propose_res and propose_res.status or nil,
      pending_after_propose = pending_after_propose,
      board_text = table.concat(board_lines, "\n"),
      notify_calls = notify_calls,
      propose_visible = propose_visible,
      has_catalog_prompt = has_catalog_prompt,
      child1_submits = child1.submits,
      child1_approval_mode = child1_approval_mode,
      parent_submits_after_clean_done = parent_submits_after_clean_done,
      parent_submits_after_failed_done = parent_submits_after_failed_done,
      failed_delivery_msg = failed_delivery_msg,
      has_build_agent_registered = tools_hub.get("build_agent") ~= nil,
      has_propose_agents_registered = tools_hub.get("propose_agents") ~= nil,
    }
  ]])

  expect.equality(res.has_build_agent_registered, true)
  expect.equality(res.has_propose_agents_registered, true)
  expect.equality(res.build_status, "success")
  expect.equality(res.build_data:find("build_", 1, true) ~= nil, true)
  expect.equality(res.build_status_2, "success")
  expect.equality(res.open_calls, 0)
  expect.equality(res.propose_status, "success")
  expect.equality(res.pending_after_propose, 1)
  expect.equality(res.board_text:find("awaiting approval", 1, true) ~= nil, true)
  expect.equality(#res.notify_calls, 1)
  expect.equality(res.notify_calls[1].status, "approval")
  expect.equality(res.propose_visible, true)
  expect.equality(res.has_catalog_prompt, true)
  expect.equality(res.child1_submits, 1)
  expect.equality(res.child1_approval_mode, "yolo")
  expect.equality(res.parent_submits_after_clean_done, 0)
  expect.equality(res.parent_submits_after_failed_done, 1)
  expect.equality(res.failed_delivery_msg:find("propose_agents", 1, true) ~= nil, true)
end

T["builder_workflow"]["propose_agents rejects invalid tools and lets builder self-correct before enqueueing"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }

    local tools_cfg = {
      read_file = { description = "Read a file" },
      edit_file = { description = "Edit a file" },
      team = { description = "Team manager" },
      groups = {},
    }

    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = tools_cfg } },
    }

    local spawned = {}
    local function make_chat(bufnr)
      return {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        submits = 0,
        messages = {},
        buf_messages = {},
        context_items = {},
        adapter = { name = "openai", type = "http", schema = { model = { default = "gpt-5" } } },
        tools = {
          refresh = function(self)
            self.tools_config = tools_cfg
            return self
          end,
        },
        tool_registry = {
          in_use = {},
          schemas = {},
          add_single_tool = function(self, name) self.in_use[name] = true return self end,
          add_group = function() end,
          add_tool_system_prompt = function() end,
        },
        add_message = function(self, data) table.insert(self.messages, data) end,
        add_buf_message = function() end,
        remove_tagged_message = function() end,
        submit = function(self) self.submits = self.submits + 1 end,
      }
    end

    local parent_bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = make_chat(parent_bufnr)
    local chats = { [parent_bufnr] = parent_chat }

    package.loaded["codecompanion"] = {
      chat = function()
        local b = vim.api.nvim_create_buf(false, true)
        local c = make_chat(b)
        chats[b] = c
        table.insert(spawned, c)
        return c
      end,
      buf_get_chat = function(b) return chats[b] end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b) return chats[b] end,
    }

    local blueprints = require("hive.builder.blueprints")
    blueprints.clear_all()
    local runner = require("hive.builder.runner")

    local job = runner.start(parent_chat, {
      { purpose = "Handle migrations", role = "pg_dev" },
    })
    local builder_chat = spawned[1]
    local propose = runner.get_propose_tool()

    local err_unknown = propose.cmds[1]({ chat = builder_chat }, {
      agents = {
        {
          name = "pg_dev",
          base_preset = "implementer",
          role = "DB Dev",
          tools = { "read_file", "fake_tool" },
          skills = {},
          system_prompt = "Do DB.",
        },
      },
    }, {})
    local pending_after_1 = blueprints.pending_count(parent_bufnr)

    local err_forbidden = propose.cmds[1]({ chat = builder_chat }, {
      agents = {
        {
          name = "pg_dev",
          base_preset = "implementer",
          role = "DB Dev",
          tools = { "read_file", "team" },
          skills = {},
          system_prompt = "Do DB.",
        },
      },
    }, {})
    local pending_after_2 = blueprints.pending_count(parent_bufnr)

    local ok_res = propose.cmds[1]({ chat = builder_chat }, {
      agents = {
        {
          name = "pg_dev",
          base_preset = "implementer",
          role = "DB Dev",
          tools = { "read_file", "edit_file" },
          skills = {},
          system_prompt = "Do DB.",
        },
      },
    }, {})
    local pending_after_3 = blueprints.pending_count(parent_bufnr)

    return {
      job_id = job and job.job_id or nil,
      err_unknown = err_unknown,
      pending_after_1 = pending_after_1,
      err_forbidden = err_forbidden,
      pending_after_2 = pending_after_2,
      ok_res = ok_res,
      pending_after_3 = pending_after_3,
    }
  ]])

  expect.equality(type(res.job_id), "string")
  expect.equality(res.err_unknown.status, "error")
  expect.equality(res.err_unknown.data:find("fake_tool", 1, true) ~= nil, true)
  expect.equality(res.pending_after_1, 0)
  expect.equality(res.err_forbidden.status, "error")
  expect.equality(res.err_forbidden.data:find("team", 1, true) ~= nil, true)
  expect.equality(res.pending_after_2, 0)
  expect.equality(res.ok_res.status, "success")
  expect.equality(res.pending_after_3, 1)
end

T["builder_workflow"]["approval_ui snacks.picker toggles tools, overrides model, and handles partial approve + defer + later reject"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = { groups = {} } } },
    }
    package.loaded["hive.utils.notify"] = function() end

    local raw_skills = {
      tdd = {
        name = function() return "tdd" end,
        description = function() return "TDD workflow" end,
        read_content = function() return "TDD" end,
        opts = { scripts_require_approval = true },
      },
    }
    package.loaded["codecompanion._extensions.agentskills"] = {
      get_skills = function() return raw_skills end,
      get_skill = function(name) return raw_skills[name] end,
    }

    package.loaded["codecompanion.adapters.ui"] = {
      get_adapters_list = function() return { "openai" } end,
      list_http_models = function() return { { id = "gpt-5" }, { id = "gpt-5-mini" } } end,
    }
    package.loaded["codecompanion.adapters"] = {
      resolve = function(_name, opts)
        local m = opts and opts.model or "gpt-5"
        return {
          name = "openai",
          type = "http",
          schema = {
            model = { default = m },
            ["reasoning.effort"] = {
              enabled = function() return true end,
              choices = { "high", "medium", "low" },
            },
          },
        }
      end,
    }

    local bufnr = vim.api.nvim_create_buf(false, true)
    local chat = {
      bufnr = bufnr,
      current_request = nil,
      _compacting = false,
      tool_orchestrator = nil,
      submits = 0,
      buf_messages = {},
      messages = {},
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
      tools = {
        refresh = function(self)
          self.tools_config = {
            read_file = { description = "Read a file" },
            edit_file = { description = "Edit a file" },
            run_command = { description = "Run command" },
            delete_file = { description = "Delete file" },
            load_skill_file = { description = "Load skill file", visible = false },
            run_skill_script = { description = "Run skill script", visible = false },
            postgres_query = { description = "Run SQL", opts = { _mcp_info = { server = "postgres" } } },
            groups = {
              postgres = { description = "Postgres MCP", tools = { "postgres_query" } },
            },
          }
          return self
        end,
      },
      add_buf_message = function(self, d) table.insert(self.buf_messages, d) end,
      add_message = function(self, d) table.insert(self.messages, d) end,
      submit = function(self) self.submits = self.submits + 1 end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b) if b == bufnr then return chat end end,
    }

    local winbar_refreshes = 0
    package.loaded["hive.agents.navigation"] = {
      refresh_winbar = function(b)
        if b == bufnr then winbar_refreshes = winbar_refreshes + 1 end
      end,
    }

    local render_now_calls = 0
    local status_board = require("hive.tools.subagent.status_board")
    local orig_render_now = status_board.render_now
    status_board.render_now = function(b)
      if b == bufnr then render_now_calls = render_now_calls + 1 end
      return orig_render_now(b)
    end

    local captured_picks = {}
    local function make_mock_picker()
      return {
        _selected = {},
        _current = nil,
        closed = false,
        refreshes = 0,
        selected = function(self) return self._selected end,
        current = function(self) return self._current end,
        refresh = function(self) self.refreshes = self.refreshes + 1 end,
        close = function(self) self.closed = true end,
      }
    end
    package.loaded["snacks"] = {
      picker = {
        util = { align = function(s, w) return s .. string.rep(" ", math.max(0, w - #s)) end },
        pick = function(opts)
          local mp = make_mock_picker()
          table.insert(captured_picks, { opts = opts, picker = mp })
          return mp
        end,
      },
    }

    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    local approval_ui = require("hive.builder.approval_ui")
    blueprints.clear_all()

    local snap = catalog.build_snapshot(chat)
    blueprints.enqueue_batch(chat, {
      {
        name = "pg_dev",
        role = "Database Migration Developer",
        description = "Builds Postgres migrations",
        base_preset = "implementer",
        tools = { "read_file", "edit_file", "run_command" },
        skills = {},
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

    approval_ui.open(chat)

    local pick1 = captured_picks[#captured_picks]
    local initial_items = pick1.opts.finder()
    local formatted_rows = {}
    for _, it in ipairs(initial_items) do
      local chunks = pick1.opts.format(it)
      local parts = {}
      for _, c in ipairs(chunks) do table.insert(parts, c[1]) end
      table.insert(formatted_rows, { name = it.name, checked = it.checked, text = table.concat(parts, "") })
    end

    -- Capture preview content
    local preview_lines
    pick1.opts.preview({
      item = initial_items[1],
      preview = {
        reset = function() end,
        set_lines = function(_, l) preview_lines = l end,
        highlight = function() end,
      },
    })

    -- Toggle skill "tdd" ON via `s` (auto-checks load_skill_file, never run_skill_script)
    pick1.opts.actions.toggle_skills(pick1.picker)
    local skills_pick = captured_picks[#captured_picks]
    local skill_items = skills_pick.opts.finder()
    skills_pick.opts.actions.toggle_skill(skills_pick.picker, skill_items[1])
    skills_pick.opts.actions.done(skills_pick.picker)

    -- Override model via `m` -> openai / gpt-5-mini / low
    local pick_after_skill = captured_picks[#captured_picks]
    vim.ui.select = function(choices, _opts, cb)
      for _, c in ipairs(choices) do
        local label = type(c) == "table" and c.id or tostring(c)
        if label == "openai" or label == "gpt-5-mini" or label == "low" then
          cb(c)
          return
        end
      end
      cb(choices[1])
    end
    pick_after_skill.opts.actions.override_model(pick_after_skill.picker)

    -- Toggle run_command OFF, then approve blueprint 1
    local pick_after_model = captured_picks[#captured_picks]
    local preview_after_edits
    pick_after_model.opts.preview({
      item = pick_after_model.opts.finder()[1],
      preview = {
        reset = function() end,
        set_lines = function(_, l) preview_after_edits = l end,
        highlight = function() end,
      },
    })
    pick_after_model.opts.actions.toggle_tool(pick_after_model.picker, { name = "run_command" })
    pick_after_model.opts.actions.approve(pick_after_model.picker)

    -- Blueprint 2 picker opened automatically -> press `q` (defer)
    local pick2 = captured_picks[#captured_picks]
    pick2.opts.actions.defer(pick2.picker)

    local submits_after_defer = chat.submits
    local pending_after_defer = blueprints.pending_count(bufnr)
    local approved_mid = blueprints.list_approved(bufnr)

    -- Re-open ]c and reject blueprint 2 with reason "not needed"
    approval_ui.open(chat)
    local pick2_reopened = captured_picks[#captured_picks]
    vim.ui.input = function(_opts, cb)
      cb("not needed")
    end
    pick2_reopened.opts.actions.reject(pick2_reopened.picker)

    local submits_after_reject = chat.submits
    local pending_after_reject = blueprints.pending_count(bufnr)
    local delivery_msg = chat.messages[1] and chat.messages[1].content or ""

    local list_keys = pick1.opts.win and pick1.opts.win.list and pick1.opts.win.list.keys or {}
    return {
      focus = pick1.opts.focus,
      title = pick1.opts.title,
      has_space = list_keys["<Space>"] ~= nil,
      has_tab = list_keys["<Tab>"] ~= nil,
      has_s = list_keys["s"] ~= nil,
      has_m = list_keys["m"] ~= nil,
      has_cr = list_keys["<CR>"] ~= nil,
      has_a = list_keys["a"] ~= nil,
      has_x = list_keys["x"] ~= nil,
      has_R = list_keys["R"] ~= nil,
      has_q = list_keys["q"] ~= nil,
      has_esc = list_keys["<Esc>"] ~= nil,
      formatted_rows = formatted_rows,
      preview_text = table.concat(preview_lines or {}, "\n"),
      preview_after_edits = table.concat(preview_after_edits or {}, "\n"),
      submits_after_defer = submits_after_defer,
      pending_after_defer = pending_after_defer,
      bp1 = approved_mid[1],
      submits_after_reject = submits_after_reject,
      pending_after_reject = pending_after_reject,
      delivery_msg = delivery_msg,
      winbar_refreshes = winbar_refreshes,
      render_now_calls = render_now_calls,
    }
  ]])

  expect.equality(res.focus, "list")
  expect.equality(res.title:find("pg_dev", 1, true) ~= nil, true)
  expect.equality(res.has_space, true)
  expect.equality(res.has_tab, true)
  expect.equality(res.has_s, true)
  expect.equality(res.has_m, true)
  expect.equality(res.has_cr, true)
  expect.equality(res.has_a, true)
  expect.equality(res.has_x, true)
  expect.equality(res.has_R, true)
  expect.equality(res.has_q, true)
  expect.equality(res.has_esc, true)

  -- Proposed tools sorted first and checked, remaining catalog tools below unchecked
  expect.equality(res.formatted_rows[1].checked, true)
  expect.equality(res.formatted_rows[2].checked, true)
  expect.equality(res.formatted_rows[3].checked, true)
  expect.equality(res.formatted_rows[#res.formatted_rows].checked, false)

  local rows_blob = {}
  for _, r in ipairs(res.formatted_rows) do table.insert(rows_blob, r.text) end
  local joined_rows = table.concat(rows_blob, "\n")
  expect.equality(joined_rows:find("[shell]", 1, true) ~= nil, true)
  expect.equality(joined_rows:find("[danger]", 1, true) ~= nil, true)
  expect.equality(joined_rows:find("[mcp]", 1, true) ~= nil, true)
  expect.equality(joined_rows:find("[skills]", 1, true) ~= nil, true)

  expect.equality(res.preview_text:find("Write migrations carefully.", 1, true) ~= nil, true)
  expect.equality(res.preview_after_edits:find("tdd", 1, true) ~= nil, true)
  expect.equality(res.preview_after_edits:find("gpt-5-mini", 1, true) ~= nil, true)

  expect.equality(res.submits_after_defer, 0)
  expect.equality(res.pending_after_defer, 1)
  expect.equality(res.bp1.id, "bp_1")
  expect.equality(vim.tbl_contains(res.bp1.tools, "run_command"), false)
  expect.equality(vim.tbl_contains(res.bp1.tools, "load_skill_file"), true)
  expect.equality(vim.tbl_contains(res.bp1.tools, "run_skill_script"), false)
  expect.equality(res.bp1.skills, { "tdd" })
  expect.equality(res.bp1.model_spec, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })

  expect.equality(res.submits_after_reject, 1)
  expect.equality(res.pending_after_reject, 0)
  expect.equality(res.delivery_msg:find("bp_1", 1, true) ~= nil, true)
  expect.equality(res.delivery_msg:find("run_command", 1, true) == nil, true)
  expect.equality(res.delivery_msg:find("not needed", 1, true) ~= nil, true)
  expect.equality(res.winbar_refreshes >= 2, true)
  expect.equality(res.render_now_calls >= 2, true)
end

T["builder_workflow"]["approval_ui falls back to vim.ui.select when snacks is absent"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = { groups = {} } } },
    }
    package.loaded["hive.utils.notify"] = function() end
    package.loaded["snacks"] = nil
    package.preload["snacks"] = function()
      error("snacks not installed")
    end

    local bufnr = vim.api.nvim_create_buf(false, true)
    local chat = {
      bufnr = bufnr,
      current_request = nil,
      _compacting = false,
      tool_orchestrator = nil,
      submits = 0,
      buf_messages = {},
      messages = {},
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
      tools = {
        refresh = function(self)
          self.tools_config = { read_file = { description = "Read" }, groups = {} }
          return self
        end,
      },
      add_buf_message = function(self, d) table.insert(self.buf_messages, d) end,
      add_message = function(self, d) table.insert(self.messages, d) end,
      submit = function(self) self.submits = self.submits + 1 end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b) if b == bufnr then return chat end end,
    }

    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    local approval_ui = require("hive.builder.approval_ui")
    blueprints.clear_all()

    local snap = catalog.build_snapshot(chat)
    blueprints.enqueue_batch(chat, {
      {
        name = "fallback_worker",
        role = "Worker",
        base_preset = "implementer",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work.",
      },
    }, snap)

    local seen_labels = {}
    vim.ui.select = function(items, _opts, cb)
      for _, it in ipairs(items) do
        local label = type(it) == "table" and it.label or tostring(it)
        table.insert(seen_labels, label)
        if label == "Approve as proposed" then
          cb(it)
          return
        end
      end
      cb(nil)
    end

    approval_ui.open(chat)

    return {
      seen_labels = seen_labels,
      pending_after = blueprints.pending_count(bufnr),
      approved = blueprints.list_approved(bufnr),
      submits = chat.submits,
      delivery_msg = chat.messages[1] and chat.messages[1].content or "",
    }
  ]])

  expect.equality(vim.tbl_contains(res.seen_labels, "Approve as proposed"), true)
  expect.equality(res.pending_after, 0)
  expect.equality(#res.approved, 1)
  expect.equality(res.approved[1].id, "bp_1")
  expect.equality(res.submits, 1)
  expect.equality(res.delivery_msg:find("bp_1", 1, true) ~= nil, true)
end

T["builder_workflow"]["build_agent.build_schema(false, ...) emits valid schema without empty enum and rejects runtime calls when agent_builder is disabled in gm"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = { groups = {} } } },
    }

    local function has_empty_enum(tbl)
      if type(tbl) ~= "table" then return false end
      if type(tbl.enum) == "table" and #tbl.enum == 0 then return true end
      for _, v in pairs(tbl) do
        if type(v) == "table" and has_empty_enum(v) then return true end
      end
      return false
    end

    local build_agent = require("hive.tools.build_agent")
    local chat_config = require("hive.agents.chat_config")
    chat_config.clear_all()

    local schema_disabled = build_agent.build_schema(false, {})
    local schema_empty_presets = build_agent.build_schema(true, {})
    local schema_with_presets = build_agent.build_schema(true, { "implementer", "tester" })

    local bufnr = vim.api.nvim_create_buf(false, true)
    local chat = { bufnr = bufnr }
    chat_config.toggle_agent(bufnr, "agent_builder")

    local runtime_res = build_agent.cmds[1]({ chat = chat }, {
      requests = {
        { purpose = "Build DB specialist", role = "pg_dev" },
      },
    }, {})

    local preset_prop = schema_with_presets["function"].parameters.properties.requests.items.properties.suggested_preset
    return {
      empty_enum_disabled = has_empty_enum(schema_disabled),
      empty_enum_empty_presets = has_empty_enum(schema_empty_presets),
      empty_enum_with_presets = has_empty_enum(schema_with_presets),
      preset_enum = preset_prop and preset_prop.enum or nil,
      disabled_desc = schema_disabled["function"].description,
      runtime_res = runtime_res,
    }
  ]])

  expect.equality(res.empty_enum_disabled, false)
  expect.equality(res.empty_enum_empty_presets, false)
  expect.equality(res.empty_enum_with_presets, false)
  expect.equality(res.preset_enum, { "implementer", "tester" })
  expect.equality(res.disabled_desc:lower():find("disabled", 1, true) ~= nil, true)
  expect.equality(res.runtime_res.status, "error")
  expect.equality(res.runtime_res.data:lower():find("disabled", 1, true) ~= nil, true)
end

T["builder_workflow"]["hive.builder facade handles setup() safely and delegates open_approval, pending_count, and clear"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = {
        chat = {
          keymaps = {},
          tools = { groups = {} },
        },
      },
    }
    package.loaded["hive.utils.notify"] = function() end

    local hive_config = require("hive.config")
    -- When approve_blueprints is disabled/absent: setup() is a safe no-op
    hive_config.setup({
      agents = {
        keymap = {
          approve_blueprints = false,
        },
      },
    })

    local builder = require("hive.builder")
    builder.setup()
    local keymap_before = package.loaded["codecompanion.config"].interactions.chat.keymaps.approve_blueprints

    -- With default config: setup() registers ]c chat keymap
    hive_config.setup({})
    builder.setup()
    local keymap_after = package.loaded["codecompanion.config"].interactions.chat.keymaps.approve_blueprints

    local bufnr = vim.api.nvim_create_buf(false, true)
    local chat = {
      bufnr = bufnr,
      submits = 0,
      buf_messages = {},
      messages = {},
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
      tools = {
        refresh = function(self)
          self.tools_config = { read_file = { description = "Read" }, groups = {} }
          return self
        end,
      },
      add_buf_message = function() end,
      add_message = function() end,
      submit = function(self) self.submits = self.submits + 1 end,
    }

    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    builder.clear_all()
    local snap = catalog.build_snapshot(chat)
    blueprints.enqueue_batch(chat, {
      {
        name = "facade_worker",
        role = "Worker",
        base_preset = "implementer",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work.",
      },
    }, snap)

    local pending_before = builder.pending_count(bufnr)
    builder.clear(bufnr)
    local pending_after = builder.pending_count(bufnr)

    return {
      keymap_before = keymap_before,
      keymap_modes = keymap_after and keymap_after.modes or nil,
      has_callback = keymap_after and type(keymap_after.callback) == "function" or false,
      pending_before = pending_before,
      pending_after = pending_after,
    }
  ]])

  expect.equality(res.keymap_before == nil or res.keymap_before == vim.NIL, true)
  expect.equality(res.keymap_modes, { n = "]c" })
  expect.equality(res.has_callback, true)
  expect.equality(res.pending_before, 1)
  expect.equality(res.pending_after, 0)
end

T["builder_workflow"]["config defaults include approve_blueprints (]c & custom prefix), builder/team tools, team_coalesce_ms=250, and keymap_help"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.config"] = {
      interactions = {
        chat = {
          keymaps = {},
          tools = { groups = {} },
        },
        shared = { editor_context = { opts = {} }, rules = { opts = {} } },
      },
    }

    local config = require("hive.config")
    local default_approve = vim.deepcopy(config.defaults.agents.keymap.approve_blueprints)

    config.setup({
      agents = {
        keymap = {
          prefix = "<leader>h",
        },
      },
    })
    local custom_modes = config.keymap_modes("approve_blueprints")

    config.setup({})
    require("hive.builder").setup()
    local keymap_help = require("hive.keymap_help")
    keymap_help.open()
    local help_buf = nil
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "codecompanion-keymap-help" then
        help_buf = b
      end
    end
    local help_lines = help_buf and vim.api.nvim_buf_get_lines(help_buf, 0, -1, false) or {}
    keymap_help.close()

    return {
      default_approve = default_approve,
      custom_modes = custom_modes,
      has_auto_open_top = config.defaults.auto_open_approval ~= nil,
      has_auto_open_tools = config.defaults.tools.auto_open_approval ~= nil,
      has_auto_open_agents = config.defaults.agents.auto_open_approval ~= nil,
      build_agent_enabled = config.defaults.tools.build_agent and config.defaults.tools.build_agent.enabled,
      propose_agents_enabled = config.defaults.tools.propose_agents and config.defaults.tools.propose_agents.enabled,
      block_task_enabled = config.defaults.tools.block_task and config.defaults.tools.block_task.enabled,
      send_message_enabled = config.defaults.tools.send_message and config.defaults.tools.send_message.enabled,
      team_enabled = config.defaults.tools.team and config.defaults.tools.team.enabled,
      swarm_enabled = config.defaults.tools.swarm and config.defaults.tools.swarm.enabled,
      team_coalesce_ms = config.defaults.tools.team_coalesce_ms,
      help_text = table.concat(help_lines, "\n"),
    }
  ]])

  expect.equality(res.default_approve, {
    modes = { n = "]c" },
    desc = "Review pending agent blueprints",
  })
  expect.equality(res.custom_modes, { n = "<leader>hc" })
  expect.equality(res.has_auto_open_top, false)
  expect.equality(res.has_auto_open_tools, false)
  expect.equality(res.has_auto_open_agents, false)
  expect.equality(res.build_agent_enabled, true)
  expect.equality(res.propose_agents_enabled, true)
  expect.equality(res.block_task_enabled, true)
  expect.equality(res.send_message_enabled, true)
  expect.equality(res.team_enabled, true)
  expect.equality(res.swarm_enabled, true)
  expect.equality(res.team_coalesce_ms, 250)
  expect.equality(res.help_text:find("]c", 1, true) ~= nil, true)
  expect.equality(res.help_text:find("Review pending agent blueprints", 1, true) ~= nil, true)
end

T["builder_workflow"]["navigation winbar renders blueprints: N when pending > 0 and omits when 0"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = { groups = {} } } },
    }
    package.loaded["hive.spinner"] = {
      get_winbar_segment = function() return nil end,
    }
    package.loaded["hive.tools.subagent.approval"] = {
      is_enabled = function() return false end,
      get_mode = function() return "ask" end,
    }

    local hierarchy = require("hive.agents.hierarchy")
    local navigation = require("hive.agents.navigation")
    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    hierarchy.clear()
    blueprints.clear_all()

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.cmd("noautocmd buffer " .. bufnr)
    local winid = vim.api.nvim_get_current_win()
    hierarchy.create_session({ bufnr = bufnr, agent_name = "build", agent_type = "agent" })

    navigation.setup_winbar(bufnr, true)
    vim.wait(50, function() return vim.wo[winid].winbar ~= "" end)
    local wb_initial = vim.wo[winid].winbar

    local chat = {
      bufnr = bufnr,
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
      tools = {
        refresh = function(self)
          self.tools_config = { read_file = { description = "Read" }, groups = {} }
          return self
        end,
      },
      add_buf_message = function() end,
      add_message = function() end,
      submit = function() end,
    }
    local snap = catalog.build_snapshot(chat)
    blueprints.enqueue_batch(chat, {
      {
        name = "bp_one",
        role = "Worker 1",
        base_preset = "implementer",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work 1.",
      },
      {
        name = "bp_two",
        role = "Worker 2",
        base_preset = "tester",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work 2.",
      },
    }, snap)

    navigation.refresh_winbar(bufnr)
    vim.wait(50, function() return vim.wo[winid].winbar:find("blueprints:", 1, true) ~= nil end)
    local wb_pending = vim.wo[winid].winbar

    blueprints.clear(bufnr)
    navigation.refresh_winbar(bufnr)
    vim.wait(50, function() return vim.wo[winid].winbar:find("blueprints:", 1, true) == nil end)
    local wb_cleared = vim.wo[winid].winbar

    return {
      wb_initial = wb_initial,
      wb_pending = wb_pending,
      wb_cleared = wb_cleared,
    }
  ]])

  expect.equality(res.wb_initial:find("blueprints:", 1, true) == nil, true)
  expect.equality(res.wb_pending:find("blueprints: 2", 1, true) ~= nil, true)
  expect.equality(res.wb_cleared:find("blueprints:", 1, true) == nil, true)
end

T["builder_workflow"][":Hive approve opens hive.builder.open_approval(current_chat) and warns when no chat active"] = function()
  local res = child.lua([[
    local notifications = {}
    package.loaded["hive.utils.notify"] = function(msg, level)
      table.insert(notifications, { msg = msg, level = level })
    end

    local active_chat = nil
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function()
        return active_chat
      end,
    }
    package.loaded["hive"] = {
      is_initialized = function() return true end,
      setup = function() end,
    }

    local opened_with = {}
    package.loaded["hive.builder"] = {
      open_approval = function(chat)
        table.insert(opened_with, chat)
      end,
    }

    vim.g.loaded_hive = nil
    vim.cmd("source plugin/hive.lua")

    local completions = vim.fn.getcompletion("Hive ap", "cmdline")

    vim.cmd("Hive approve")
    local count_without_chat = #opened_with
    local warn_without_chat = notifications[#notifications] and notifications[#notifications].msg or ""

    active_chat = { bufnr = 777, tag = "current_chat" }
    vim.cmd("Hive approve")

    return {
      completions = completions,
      count_without_chat = count_without_chat,
      warn_without_chat = warn_without_chat,
      count_with_chat = #opened_with,
      opened_bufnr = opened_with[1] and opened_with[1].bufnr or nil,
      opened_tag = opened_with[1] and opened_with[1].tag or nil,
    }
  ]])

  expect.equality(vim.tbl_contains(res.completions, "approve"), true)
  expect.equality(res.count_without_chat, 0)
  expect.equality(res.warn_without_chat:find("No active chat buffer", 1, true) ~= nil, true)
  expect.equality(res.count_with_chat, 1)
  expect.equality(res.opened_bufnr, 777)
  expect.equality(res.opened_tag, "current_chat")
end

T["builder_workflow"]["runner preserves propose_agents and hive.tools fallback tools in tools_config across tools:refresh(), submit(), and CodeCompanionChatModel"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }

    local global_cc_tools = {
      read_file = { description = "Read a file" },
      file_search = { description = "Search files" },
      grep_search = { description = "Grep search" },
      opts = { approval_mode = "ask" },
      groups = {},
    }

    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = {
        chat = {
          keymaps = {},
          tools = global_cc_tools,
        },
        shared = { editor_context = { opts = {} }, rules = { opts = {} } },
      },
    }

    -- list_directory is in hive.tools, intentionally absent from global_cc_tools
    local function make_chat(bufnr)
      local chat = {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        submits = 0,
        messages = {},
        buf_messages = {},
        context_items = {},
        adapter = { name = "openai", type = "http", schema = { model = { default = "gpt-5" } } },
        tools = {
          tools_config = vim.deepcopy(global_cc_tools),
          refresh = function(self)
            self.tools_config = vim.deepcopy(global_cc_tools)
            return self
          end,
        },
        tool_registry = {
          in_use = {},
          schemas = {},
          groups = {},
          add_single_tool = function(self, name, opts)
            self.in_use[name] = true
            if opts and opts.config and type(opts.config.callback) == "function" then
              local resolved = opts.config.callback()
              if resolved and resolved.schema then self.schemas["<tool>" .. name .. "</tool>"] = resolved.schema end
            end
            return self
          end,
          add_group = function(self, name, group_opts)
            local tc = (group_opts and group_opts.config) or global_cc_tools
            local g = tc.groups and tc.groups[name]
            local added = {}
            if g and type(g.tools) == "table" then
              for _, t in ipairs(g.tools) do
                if tc[t] then
                  self:add_single_tool(t, { config = tc[t], visible = false })
                  table.insert(added, t)
                end
              end
            end
            self.groups[name] = added
            return self
          end,
          add_tool_system_prompt = function() end,
        },
        add_message = function(self, data, opts)
          table.insert(self.messages, { role = data.role, content = data.content, opts = opts })
        end,
        add_buf_message = function(self, data)
          table.insert(self.buf_messages, data)
        end,
        remove_tagged_message = function() end,
        submit = function(self)
          self.tools:refresh({ adapter = self.adapter })
          self.submits = self.submits + 1
        end,
      }
      return chat
    end

    local spawned = {}
    local parent_bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = make_chat(parent_bufnr)
    local chats = { [parent_bufnr] = parent_chat }

    package.loaded["codecompanion"] = {
      chat = function()
        local b = vim.api.nvim_create_buf(false, true)
        local c = make_chat(b)
        chats[b] = c
        table.insert(spawned, c)
        return c
      end,
      buf_get_chat = function(b)
        return chats[b]
      end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b)
        return chats[b]
      end,
    }

    local agents = require("hive.agents")
    agents.register("agent_builder", {
      type = "subagent",
      name = "agent_builder",
      description = "Builder",
      is_builder = true,
      tools = { "read_file", "list_directory", "propose_agents" },
      system_prompt = "Build specialist blueprints.",
      opts = { include_default_system_prompt = false, include_tools_system_prompt = true, hidden = true },
    })

    local runner = require("hive.builder.runner")
    runner.clear_all()

    local job = assert(runner.start(parent_chat, {
      { purpose = "Build DB specialist", role = "pg_dev" },
    }))
    local child_chat = spawned[1]

    local function inspect_tc(tc)
      local propose_res = tc.propose_agents and tc.propose_agents.callback and tc.propose_agents.callback() or nil
      local list_res = tc.list_directory and tc.list_directory.callback and tc.list_directory.callback() or nil
      return {
        has_propose = propose_res ~= nil and propose_res.name == "propose_agents",
        has_list_dir = list_res ~= nil and list_res.name == "list_directory",
        has_read_file = tc.read_file ~= nil,
      }
    end

    local after_submit = inspect_tc(child_chat.tools.tools_config)

    -- Explicit Tools:refresh() must still keep overrides
    child_chat.tools:refresh({ adapter = child_chat.adapter })
    local after_refresh = inspect_tc(child_chat.tools.tools_config)

    -- Simulate CodeCompanionChatModel replacing tools_config from global config
    child_chat.tools.tools_config = vim.deepcopy(global_cc_tools)
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatModel",
      data = { bufnr = child_chat.bufnr, adapter = child_chat.adapter },
    })
    local after_model = inspect_tc(child_chat.tools.tools_config)

    runner.clear_all()
    return {
      job_id = job.job_id,
      submits = child_chat.submits,
      after_submit = after_submit,
      after_refresh = after_refresh,
      after_model = after_model,
    }
  ]])

  expect.equality(type(res.job_id), "string")
  expect.equality(res.submits, 1)
  for _, stage in ipairs({ "after_submit", "after_refresh", "after_model" }) do
    expect.equality(res[stage].has_propose, true)
    expect.equality(res[stage].has_list_dir, true)
    expect.equality(res[stage].has_read_file, true)
  end
end

T["builder_workflow"]["runner captures on_completed error before Chat:finish() clears chat.status"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }

    local tools_cfg = {
      read_file = { description = "Read a file" },
      groups = {},
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = tools_cfg } },
    }

    local spawned = {}
    local function make_chat(bufnr)
      local c = {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        submits = 0,
        messages = {},
        buf_messages = {},
        context_items = {},
        callbacks = {},
        adapter = { name = "openai", type = "http", schema = { model = { default = "gpt-5" } } },
        tools = {
          tools_config = tools_cfg,
          refresh = function(self)
            self.tools_config = tools_cfg
            return self
          end,
        },
        tool_registry = {
          in_use = {},
          schemas = {},
          add_single_tool = function(self, name)
            self.in_use[name] = true
            return self
          end,
          add_group = function() end,
          add_tool_system_prompt = function() end,
        },
        add_callback = function(self, event, cb)
          self.callbacks[event] = self.callbacks[event] or {}
          table.insert(self.callbacks[event], cb)
          return self
        end,
        remove_callback = function(self, event, cb)
          local list = self.callbacks[event] or {}
          for i = #list, 1, -1 do
            if list[i] == cb then table.remove(list, i) end
          end
          return self
        end,
        finish_v20 = function(self, finish_status, err_msg)
          self.status = ""
          for _, cb in ipairs(vim.deepcopy(self.callbacks.on_completed or {})) do
            cb(self, { status = finish_status, error = err_msg })
          end
          vim.api.nvim_exec_autocmds("User", {
            pattern = "CodeCompanionChatDone",
            data = { bufnr = self.bufnr },
          })
        end,
        add_message = function(self, data)
          table.insert(self.messages, data)
        end,
        add_buf_message = function(self, data)
          table.insert(self.buf_messages, data)
        end,
        remove_tagged_message = function() end,
        submit = function(self)
          self.submits = self.submits + 1
        end,
      }
      return c
    end

    local parent_bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = make_chat(parent_bufnr)
    local chats = { [parent_bufnr] = parent_chat }

    package.loaded["codecompanion"] = {
      chat = function()
        local b = vim.api.nvim_create_buf(false, true)
        local c = make_chat(b)
        chats[b] = c
        table.insert(spawned, c)
        return c
      end,
      buf_get_chat = function(b)
        return chats[b]
      end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b)
        return chats[b]
      end,
    }

    local runner = require("hive.builder.runner")
    runner.clear_all()

    local job = assert(runner.start(parent_chat, {
      { purpose = "Build role", role = "db_dev" },
    }))
    local child_chat = spawned[1]
    local cb_count_during_run = #(child_chat.callbacks.on_completed or {})

    child_chat:finish_v20("error", "429 rate limit")
    vim.wait(30)

    local cb_count_after_done = #(child_chat.callbacks.on_completed or {})
    local delivered = parent_chat.messages[#parent_chat.messages] and parent_chat.messages[#parent_chat.messages].content or ""

    return {
      job_id = job.job_id,
      child_status_at_done = child_chat.status,
      cb_count_during_run = cb_count_during_run,
      cb_count_after_done = cb_count_after_done,
      parent_submits = parent_chat.submits,
      active_after = #runner._all_active(),
      delivered = delivered,
    }
  ]])

  expect.equality(res.child_status_at_done, "")
  expect.equality(res.cb_count_during_run, 1)
  expect.equality(res.cb_count_after_done, 0)
  expect.equality(res.parent_submits, 1)
  expect.equality(res.active_after, 0)
  expect.equality(res.delivered:find("429 rate limit", 1, true) ~= nil, true)
end

T["builder_workflow"]["runner resolves custom is_builder agent when agent_builder is disabled in gm"] = function()
  local res = child.lua([[
    package.loaded["codecompanion.utils.log"] = {
      debug = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
      trace = function() end,
    }

    local tools_cfg = {
      read_file = { description = "Read a file" },
      groups = {},
    }
    package.loaded["codecompanion.config"] = {
      constants = { SYSTEM_ROLE = "system", USER_ROLE = "user", LLM_ROLE = "llm" },
      interactions = { chat = { tools = tools_cfg } },
    }

    local spawned = {}
    local function make_chat(bufnr)
      return {
        bufnr = bufnr,
        hidden = true,
        status = "ready",
        submits = 0,
        messages = {},
        buf_messages = {},
        context_items = {},
        adapter = { name = "openai", type = "http", schema = { model = { default = "gpt-5" } } },
        tools = {
          tools_config = tools_cfg,
          refresh = function(self)
            self.tools_config = tools_cfg
            return self
          end,
        },
        tool_registry = {
          in_use = {},
          schemas = {},
          groups = {},
          add_single_tool = function(self, name)
            self.in_use[name] = true
            return self
          end,
          add_group = function(self, name, group_opts)
            local tc = (group_opts and group_opts.config) or tools_cfg
            local g = tc.groups and tc.groups[name]
            local added = {}
            if g and type(g.tools) == "table" then
              for _, t in ipairs(g.tools) do
                if tc[t] then
                  self:add_single_tool(t, { config = tc[t], visible = false })
                  table.insert(added, t)
                end
              end
            end
            self.groups[name] = added
            return self
          end,
          add_tool_system_prompt = function() end,
        },
        add_message = function(self, data)
          table.insert(self.messages, data)
        end,
        add_buf_message = function(self, data)
          table.insert(self.buf_messages, data)
        end,
        remove_tagged_message = function() end,
        submit = function(self)
          self.submits = self.submits + 1
        end,
      }
    end

    local parent_bufnr = vim.api.nvim_create_buf(false, true)
    local parent_chat = make_chat(parent_bufnr)
    local chats = { [parent_bufnr] = parent_chat }

    package.loaded["codecompanion"] = {
      chat = function()
        local b = vim.api.nvim_create_buf(false, true)
        local c = make_chat(b)
        chats[b] = c
        table.insert(spawned, c)
        return c
      end,
      buf_get_chat = function(b)
        return chats[b]
      end,
    }
    package.loaded["codecompanion.interactions.chat"] = {
      buf_get_chat = function(b)
        return chats[b]
      end,
    }

    local agents = require("hive.agents")
    agents.register("custom_builder", {
      type = "subagent",
      name = "custom_builder",
      description = "Custom Markdown Builder",
      is_builder = true,
      tools = { "read_file", "propose_agents" },
      system_prompt = "CUSTOM_BUILDER_PROMPT",
      opts = { include_default_system_prompt = false, include_tools_system_prompt = true, hidden = true },
    })

    local chat_config = require("hive.agents.chat_config")
    chat_config.clear_all()
    chat_config.toggle_agent(parent_bufnr, "agent_builder")

    local subagent = require("hive.tools.subagent")
    local captured_create = nil
    local captured_hierarchy = nil
    local orig_create_child = subagent.lifecycle.create_child_chat
    local orig_create_hier = subagent.lifecycle.create_hierarchy_session

    subagent.lifecycle.create_child_chat = function(args)
      captured_create = args.agent_name
      return orig_create_child(args)
    end
    subagent.lifecycle.create_hierarchy_session = function(args)
      captured_hierarchy = args.agent_name
      return orig_create_hier(args)
    end

    local activated_names = {}
    local orig_activate = agents.activate
    agents.activate = function(name, chat, opts)
      table.insert(activated_names, name)
      return orig_activate(name, chat, opts)
    end

    local runner = require("hive.builder.runner")
    runner.clear_all()
    local job, err = runner.start(parent_chat, {
      { purpose = "Build DB specialist", role = "pg_dev" },
    })

    local child_chat = spawned[1]
    local has_custom_prompt = false
    for _, msg in ipairs(child_chat and child_chat.messages or {}) do
      if type(msg.content) == "string" and msg.content:find("CUSTOM_BUILDER_PROMPT", 1, true) then
        has_custom_prompt = true
      end
    end

    subagent.lifecycle.create_child_chat = orig_create_child
    subagent.lifecycle.create_hierarchy_session = orig_create_hier
    agents.activate = orig_activate
    runner.clear_all()

    return {
      err = err,
      job_id = job and job.job_id or nil,
      captured_create = captured_create,
      captured_hierarchy = captured_hierarchy,
      activated_names = activated_names,
      has_propose_in_use = child_chat and child_chat.tool_registry.in_use.propose_agents == true or false,
      has_custom_prompt = has_custom_prompt,
    }
  ]])

  expect.equality(res.err == nil or res.err == vim.NIL, true)
  expect.equality(type(res.job_id), "string")
  expect.equality(res.captured_create, "custom_builder")
  expect.equality(res.captured_hierarchy, "custom_builder")
  expect.equality(res.activated_names, { "custom_builder" })
  expect.equality(res.has_propose_in_use, true)
  expect.equality(res.has_custom_prompt, true)
end

return T
