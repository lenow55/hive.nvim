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

        package.loaded["codecompanion.config"] = {
          constants = {
            SYSTEM_ROLE = "system",
            USER_ROLE = "user",
            LLM_ROLE = "llm",
          },
          interactions = {
            chat = {
              keymaps = {},
              tools = {
                opts = { auto_submit_errors = false, auto_submit_success = false },
                groups = {},
              },
            },
          },
        }

        package.loaded["codecompanion"] = {
          buf_get_chat = function() return nil end,
        }

        package.loaded["hive.tools.todo"] = {
          clear_todos = function() end,
          setup_keymap = function() end,
          get_todowrite = function() return { schema = { ["function"] = { description = "todo" } } } end,
          get_todoread = function() return { schema = { ["function"] = { description = "todo" } } } end,
        }
        package.loaded["hive.tools.task"] = { schema = { ["function"] = { description = "task" } } }
        package.loaded["hive.tools.consult"] = { schema = { ["function"] = { description = "consult" } } }
        package.loaded["hive.tools.list_directory"] = { schema = { ["function"] = { description = "ls" } } }
        package.loaded["hive.tools.subagent.model_picker"] = { setup = function() end }
        package.loaded["hive.agent_manager"] = { toggle = function() end }
        package.loaded["hive.agents.navigation"] = {
          setup = function() end,
          setup_winbar = function() end,
          flash_model_info = function() end,
          refresh_winbar = function() end,
        }
        package.loaded["hive.agents.markdown"] = {
          default_dir = function() return "" end,
          load_from_dir = function() return {} end,
        }
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["chat_config"] = new_set()

T["chat_config"]["defaults to all task, consult, team, and builder agents allowed"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    local registry = require("hive.agents.registry")
    local expected_task = registry.get_task_subagent_names()
    local expected_consult = registry.get_advisor_names()
    local expected_team = registry.get_team_names()
    local expected_builder = registry.get_builder_names()

    local allowed_task, task_restricted = chat_config.get_allowed_subagents(101, "task")
    local allowed_team, team_restricted = chat_config.get_allowed_subagents(101, "team")
    local allowed_builder, builder_restricted = chat_config.get_allowed_subagents(101, "builder")
    local enabled, total, is_restricted = chat_config.get_restriction_counts(101)
    return {
      is_allowed = chat_config.is_agent_allowed(101, "explorer"),
      allowed_task = allowed_task,
      expected_task = expected_task,
      task_restricted = task_restricted,
      allowed_team = allowed_team,
      expected_team = expected_team,
      team_restricted = team_restricted,
      allowed_builder = allowed_builder,
      expected_builder = expected_builder,
      builder_restricted = builder_restricted,
      enabled = enabled,
      total = total,
      expected_total = #expected_task + #expected_consult + #expected_team + #expected_builder,
      is_restricted = is_restricted,
    }
  ]])

  expect.equality(facts.is_allowed, true)
  expect.equality(facts.allowed_task, facts.expected_task)
  expect.equality(facts.task_restricted, false)
  expect.equality(facts.allowed_team, { "implementer", "team_worker", "tester", "validator" })
  expect.equality(facts.team_restricted, false)
  expect.equality(facts.allowed_builder, { "agent_builder" })
  expect.equality(facts.builder_restricted, false)
  expect.equality(facts.enabled, facts.expected_total)
  expect.equality(facts.total, facts.expected_total)
  expect.equality(facts.is_restricted, false)
end

T["chat_config"]["toggle_agent restricts and normalizes back to nil when all re-enabled"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    local now_off = chat_config.toggle_agent(102, "explorer")
    local allowed_after_off, restricted_after_off = chat_config.get_allowed_subagents(102, "task")
    local has_explorer_off = vim.tbl_contains(allowed_after_off, "explorer")

    local now_on = chat_config.toggle_agent(102, "explorer")
    local cfg = chat_config.get(102)
    local _, restricted_after_on = chat_config.get_allowed_subagents(102, "task")
    return {
      now_off = now_off,
      has_explorer_off = has_explorer_off,
      restricted_after_off = restricted_after_off,
      now_on = now_on,
      allowed_is_nil = (cfg == nil) or (cfg.allowed_agents == nil),
      restricted_after_on = restricted_after_on,
    }
  ]])

  expect.equality(facts.now_off, false)
  expect.equality(facts.has_explorer_off, false)
  expect.equality(facts.restricted_after_off, true)
  expect.equality(facts.now_on, true)
  expect.equality(facts.allowed_is_nil, true)
  expect.equality(facts.restricted_after_on, false)
end

T["chat_config"]["set_all_models materializes per-agent overrides so clearing one keeps others"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    chat_config.set_all_models(103, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
    chat_config.set_agent_model(103, "explorer", nil)
    return {
      explorer = chat_config.get_model_override(103, "explorer"),
      analyzer = chat_config.get_model_override(103, "analyzer"),
      sage = chat_config.get_model_override(103, "sage"),
      implementer = chat_config.get_model_override(103, "implementer"),
      tester = chat_config.get_model_override(103, "tester"),
      validator = chat_config.get_model_override(103, "validator"),
      team_worker = chat_config.get_model_override(103, "team_worker"),
      agent_builder = chat_config.get_model_override(103, "agent_builder"),
      swarm = chat_config.get_model_override(103, "swarm_worker"),
    }
  ]])

  expect.equality(facts.explorer, nil)
  expect.equality(facts.analyzer, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.sage, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.implementer, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.tester, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.validator, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.team_worker, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.agent_builder, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.swarm, nil)
end

T["chat_config"]["stores inherit sentinel verbatim"] = function()
  local override = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    chat_config.set_agent_model(104, "explorer", { inherit = true })
    return chat_config.get_model_override(104, "explorer")
  ]])

  expect.equality(override, { inherit = true })
end

T["chat_config"]["inherits model overrides down hierarchy and guards cycles"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

    hierarchy.create_session({ bufnr = 200, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = 201, parent_bufnr = 200, agent_name = "general", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = 202, parent_bufnr = 201, agent_name = "explorer", agent_type = "subagent" })

    chat_config.set_agent_model(200, "explorer", { adapter = "openai", model = "gpt-5-mini" })
    chat_config.set_agent_model(201, "analyzer", { adapter = "gemini", model = "gemini-2.5-flash" })
    chat_config.set_agent_model(200, "analyzer", { adapter = "openai", model = "gpt-5" })

    local inherited_explorer = chat_config.get_model_override(202, "explorer")
    local child_wins_analyzer = chat_config.get_model_override(202, "analyzer")

    -- Introduce an artificial cycle to verify cycle termination
    hierarchy._sessions[200].parent_bufnr = 202
    local cycle_missing = chat_config.get_model_override(202, "nonexistent")

    return {
      inherited_explorer = inherited_explorer,
      child_wins_analyzer = child_wins_analyzer,
      cycle_missing = cycle_missing,
    }
  ]])

  expect.equality(facts.inherited_explorer, { adapter = "openai", model = "gpt-5-mini" })
  expect.equality(facts.child_wins_analyzer, { adapter = "gemini", model = "gemini-2.5-flash" })
  expect.equality(facts.cycle_missing, nil)
end

T["chat_config"]["intersects active agent subagents allowlist with parent chat restrictions"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
      keymap = {},
      definitions = {
        generic = {
          type = "subagent",
          name = "generic",
          description = "Generic worker",
          tools = { "read_file", "task", "consult" },
          permissions = { can_spawn_subagents = true, can_edit_files = false, can_run_commands = false },
          subagents = { "Explorer", "Analyzer", "General", "Sage" },
        },
        isolated = {
          type = "subagent",
          name = "isolated",
          description = "No subagents",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
          subagents = {},
        },
      },
    })

    -- Child running `generic` with no parent restriction
    agents._chat_agents[301] = "generic"
    local gen_task, gen_task_r = chat_config.get_allowed_subagents(301, "task")
    local gen_consult, gen_consult_r = chat_config.get_allowed_subagents(301, "consult")

    -- Child running `isolated` (empty subagents)
    agents._chat_agents[302] = "isolated"
    local iso_task, iso_task_r = chat_config.get_allowed_subagents(302, "task")
    local iso_consult, iso_consult_r = chat_config.get_allowed_subagents(302, "consult")

    -- Parent chat restricts allowed_agents to explorer + analyzer; child `generic` has analyzer + general + explorer
    hierarchy.create_session({ bufnr = 310, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = 311, parent_bufnr = 310, agent_name = "generic", agent_type = "subagent" })
    chat_config.set_allowed_agents(310, { "analyzer", "reviewer" })
    agents._chat_agents[311] = "generic"
    local inter_task, inter_task_r = chat_config.get_allowed_subagents(311, "task")
    local inter_consult, inter_consult_r = chat_config.get_allowed_subagents(311, "consult")

    return {
      gen_task = gen_task,
      gen_task_r = gen_task_r,
      gen_consult = gen_consult,
      gen_consult_r = gen_consult_r,
      iso_task = iso_task,
      iso_task_r = iso_task_r,
      iso_consult = iso_consult,
      iso_consult_r = iso_consult_r,
      inter_task = inter_task,
      inter_task_r = inter_task_r,
      inter_consult = inter_consult,
      inter_consult_r = inter_consult_r,
    }
  ]])

  expect.equality(facts.gen_task, { "analyzer", "explorer", "general" })
  expect.equality(facts.gen_task_r, true)
  expect.equality(facts.gen_consult, { "sage" })
  expect.equality(facts.gen_consult_r, true)
  expect.equality(facts.iso_task, {})
  expect.equality(facts.iso_task_r, true)
  expect.equality(facts.iso_consult, {})
  expect.equality(facts.iso_consult_r, true)
  expect.equality(facts.inter_task, { "analyzer" })
  expect.equality(facts.inter_task_r, true)
  expect.equality(facts.inter_consult, {})
  expect.equality(facts.inter_consult_r, true)
end

T["chat_config"]["reset and CodeCompanionChatClosed clear state"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    chat_config.set_allowed_agents(401, { "explorer" })
    chat_config.set_agent_model(401, "explorer", { adapter = "openai", model = "gpt-5-mini" })
    chat_config.reset(401)
    local after_reset_allowed = chat_config.is_agent_allowed(401, "analyzer")
    local after_reset_model = chat_config.get_model_override(401, "explorer")

    chat_config.set_allowed_agents(402, { "explorer" })
    chat_config.set_agent_model(402, "explorer", { adapter = "openai", model = "gpt-5-mini" })
    vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionChatClosed", data = { bufnr = 402 } })
    local after_close = chat_config.get(402)

    return {
      after_reset_allowed = after_reset_allowed,
      after_reset_model = after_reset_model,
      after_close = after_close,
    }
  ]])

  expect.equality(facts.after_reset_allowed, true)
  expect.equality(facts.after_reset_model, nil)
  expect.equality(facts.after_close, nil)
end

T["chat_config"]["subagents restricts task/consult only, while team_presets restricts team only"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
      keymap = {},
      definitions = {
        primary_sub_only = {
          type = "agent",
          name = "primary_sub_only",
          description = "Restricts only subagents",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = true, can_edit_files = true, can_run_commands = true },
          subagents = { "explorer", "sage" },
        },
        primary_team_one = {
          type = "agent",
          name = "primary_team_one",
          description = "Restricts team_presets to implementer",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = true, can_edit_files = true, can_run_commands = true },
          subagents = { "explorer", "sage" },
          team_presets = { "Implementer" },
        },
        primary_team_none = {
          type = "agent",
          name = "primary_team_none",
          description = "Restricts team_presets to empty",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = true, can_edit_files = true, can_run_commands = true },
          team_presets = {},
        },
      },
    })

    agents._chat_agents[501] = "primary_sub_only"
    local t1, t1_r = chat_config.get_allowed_subagents(501, "task")
    local c1, c1_r = chat_config.get_allowed_subagents(501, "consult")
    local tm1, tm1_r = chat_config.get_allowed_subagents(501, "team")
    local b1, b1_r = chat_config.get_allowed_subagents(501, "builder")

    agents._chat_agents[502] = "primary_team_one"
    local tm2, tm2_r = chat_config.get_allowed_subagents(502, "team")
    local b2, b2_r = chat_config.get_allowed_subagents(502, "builder")

    agents._chat_agents[503] = "primary_team_none"
    local tm3, tm3_r = chat_config.get_allowed_subagents(503, "team")
    local b3, b3_r = chat_config.get_allowed_subagents(503, "builder")

    return {
      t1 = t1, t1_r = t1_r,
      c1 = c1, c1_r = c1_r,
      tm1 = tm1, tm1_r = tm1_r,
      b1 = b1, b1_r = b1_r,
      tm2 = tm2, tm2_r = tm2_r,
      b2 = b2, b2_r = b2_r,
      tm3 = tm3, tm3_r = tm3_r,
      b3 = b3, b3_r = b3_r,
    }
  ]])

  expect.equality(facts.t1, { "explorer" })
  expect.equality(facts.t1_r, true)
  expect.equality(facts.c1, { "sage" })
  expect.equality(facts.c1_r, true)
  expect.equality(facts.tm1, { "implementer", "team_worker", "tester", "validator" })
  expect.equality(facts.tm1_r, false)
  expect.equality(facts.b1, { "agent_builder" })
  expect.equality(facts.b1_r, false)
  expect.equality(facts.tm2, { "implementer" })
  expect.equality(facts.tm2_r, true)
  expect.equality(facts.b2, { "agent_builder" })
  expect.equality(facts.b2_r, false)
  expect.equality(facts.tm3, {})
  expect.equality(facts.tm3_r, true)
  expect.equality(facts.b3, { "agent_builder" })
  expect.equality(facts.b3_r, false)
end

T["chat_config"]["toggle_agent covers team and builder agents and normalizes back to nil"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")

    local off_impl = chat_config.toggle_agent(601, "implementer")
    local off_builder = chat_config.toggle_agent(601, "agent_builder")
    local team_after_off, team_r = chat_config.get_allowed_subagents(601, "team")
    local builder_after_off, builder_r = chat_config.get_allowed_subagents(601, "builder")

    local on_impl = chat_config.toggle_agent(601, "implementer")
    local on_builder = chat_config.toggle_agent(601, "agent_builder")
    local cfg = chat_config.get(601)

    return {
      off_impl = off_impl,
      off_builder = off_builder,
      team_after_off = team_after_off,
      team_r = team_r,
      builder_after_off = builder_after_off,
      builder_r = builder_r,
      on_impl = on_impl,
      on_builder = on_builder,
      normalized_nil = cfg == nil or cfg.allowed_agents == nil,
    }
  ]])

  expect.equality(facts.off_impl, false)
  expect.equality(facts.off_builder, false)
  expect.equality(facts.team_after_off, { "team_worker", "tester", "validator" })
  expect.equality(facts.team_r, true)
  expect.equality(facts.builder_after_off, {})
  expect.equality(facts.builder_r, true)
  expect.equality(facts.on_impl, true)
  expect.equality(facts.on_builder, true)
  expect.equality(facts.normalized_nil, true)
end

T["chat_config"]["agents.sync_tool_schemas syncs team and build_agent safely on CodeCompanionChatToolAdded"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local chat = {
      bufnr = 701,
      tool_registry = {
        in_use = { team = true, build_agent = true },
        schemas = {},
      },
    }
    package.loaded["codecompanion"].buf_get_chat = function(bufnr)
      if bufnr == 701 then return chat end
      return nil
    end

    -- 1. Before build_agent/team expose build_schema: safe no-op
    package.loaded["hive.tools.team"] = { name = "team" }
    package.loaded["hive.tools.build_agent"] = nil
    package.preload["hive.tools.build_agent"] = function() error("not yet") end
    local ok_missing = pcall(agents.sync_tool_schemas, chat)

    -- 2. When build_schema is exposed: CodeCompanionChatToolAdded updates schemas
    local seen_team_arg, seen_builder_enabled, seen_builder_team
    package.loaded["hive.tools.team"] = {
      build_schema = function(allowed_team)
        seen_team_arg = allowed_team
        return { name = "team", allowed = allowed_team }
      end,
    }
    package.preload["hive.tools.build_agent"] = nil
    package.loaded["hive.tools.build_agent"] = {
      build_schema = function(enabled, allowed_team)
        seen_builder_enabled = enabled
        seen_builder_team = allowed_team
        return { name = "build_agent", enabled = enabled, allowed = allowed_team }
      end,
    }

    chat_config.toggle_agent(701, "agent_builder")
    chat_config.toggle_agent(701, "tester")

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatToolAdded",
      data = { bufnr = 701, tool = "team" },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatToolAdded",
      data = { bufnr = 701, tool = "build_agent" },
    })

    return {
      ok_missing = ok_missing,
      seen_team_arg = seen_team_arg,
      seen_builder_enabled = seen_builder_enabled,
      seen_builder_team = seen_builder_team,
      team_schema = chat.tool_registry.schemas["<tool>team</tool>"],
      builder_schema = chat.tool_registry.schemas["<tool>build_agent</tool>"],
    }
  ]])

  expect.equality(facts.ok_missing, true)
  expect.equality(facts.seen_team_arg, { "implementer", "team_worker", "validator" })
  expect.equality(facts.seen_builder_enabled, false)
  expect.equality(facts.seen_builder_team, { "implementer", "team_worker", "validator" })
  expect.equality(facts.team_schema, { name = "team", allowed = { "implementer", "team_worker", "validator" } })
  expect.equality(facts.builder_schema, {
    name = "build_agent",
    enabled = false,
    allowed = { "implementer", "team_worker", "validator" },
  })
end

return T
