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

T["chat_config"]["defaults to all task and consult agents allowed"] = function()
  local facts = child.lua([[
    local chat_config = require("hive.agents.chat_config")
    local registry = require("hive.agents.registry")
    local expected_task = registry.get_task_subagent_names()
    local expected_consult = registry.get_advisor_names()

    local allowed_task, task_restricted = chat_config.get_allowed_subagents(101, "task")
    local enabled, total, is_restricted = chat_config.get_restriction_counts(101)
    return {
      is_allowed = chat_config.is_agent_allowed(101, "explorer"),
      allowed_task = allowed_task,
      expected_task = expected_task,
      task_restricted = task_restricted,
      enabled = enabled,
      total = total,
      expected_total = #expected_task + #expected_consult,
      is_restricted = is_restricted,
    }
  ]])

  expect.equality(facts.is_allowed, true)
  expect.equality(facts.allowed_task, facts.expected_task)
  expect.equality(facts.task_restricted, false)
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
      swarm = chat_config.get_model_override(103, "swarm_worker"),
    }
  ]])

  expect.equality(facts.explorer, nil)
  expect.equality(facts.analyzer, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
  expect.equality(facts.sage, { adapter = "openai", model = "gpt-5-mini", reasoning_effort = "low" })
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

return T
