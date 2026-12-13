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
                read_file = { callback = function() return { name = "read_file", schema = { ["function"] = { name = "read_file" } } } end, description = "read" },
              },
            },
          },
        }

        package.loaded["codecompanion.interactions.chat.tools.builtin.cmd_tool"] = {}

        package.loaded["hive.tools.todo"] = {
          clear_todos = function() end,
          setup_keymap = function() end,
          get_todowrite = function() return { schema = { ["function"] = { description = "todo" } } } end,
          get_todoread = function() return { schema = { ["function"] = { description = "todo" } } } end,
        }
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
        package.loaded["hive.agents.prompts"] = {
          get = function(name) return "PROMPT:" .. name end,
        }

        local config = require("hive.config")
        config.setup({
          agents = {
            load_default_agents = false,
            load_cwd_agents = false,
            keymap = {},
            confirm_expensive_models = {},
          },
          tools = {
            async_delivery = false,
            status = { scroll_to_show = false, scroll_cursor_distance = 5 },
          },
        })

        _G._chats = {}
        package.loaded["codecompanion"] = {
          buf_get_chat = function(bufnr) return _G._chats[bufnr] end,
        }

        _G.make_chat = function(bufnr)
          local chat = {
            bufnr = bufnr,
            adapter = {
              name = "openai",
              type = "http",
              schema = { model = { default = "gpt-5" } },
            },
            messages = {},
            tool_registry = {
              groups = {},
              in_use = {},
              schemas = {},
              add_group = function(self, group_name, opts)
                local cc_tools = (opts and opts.config) or require("codecompanion.config").interactions.chat.tools
                local group = cc_tools.groups[group_name]
                if not group then return end
                self.groups[group_name] = vim.deepcopy(group.tools)
                for _, tname in ipairs(group.tools) do
                  local tcfg = cc_tools[tname]
                  if tcfg then
                    self.in_use[tname] = true
                    local resolved = type(tcfg.callback) == "function" and tcfg.callback() or tcfg
                    self.schemas["<tool>" .. tname .. "</tool>"] = resolved.schema
                  end
                end
              end,
              add_single_tool = function(self, tname, opts)
                local tcfg = opts and opts.config
                self.in_use[tname] = true
                local resolved = type(tcfg.callback) == "function" and tcfg.callback() or tcfg
                self.schemas["<tool>" .. tname .. "</tool>"] = resolved.schema
              end,
              remove_group = function(self, group_name)
                local members = self.groups[group_name] or {}
                for _, tname in ipairs(members) do
                  self.in_use[tname] = nil
                  self.schemas["<tool>" .. tname .. "</tool>"] = nil
                end
                self.groups[group_name] = nil
              end,
              add_tool_system_prompt = function() end,
            },
            remove_tagged_message = function() end,
            add_message = function(self, msg) table.insert(self.messages, msg) end,
          }
          _G._chats[bufnr] = chat
          return chat
        end
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["restrictions"] = new_set()

T["restrictions"]["prevents generic recursive self-call via dynamic schema and runtime check without mutating global schema"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
      keymap = {},
      definitions = {
        generic = {
          type = "subagent",
          name = "generic",
          description = "Generic worker",
          tools = { "read_file", "task" },
          permissions = { can_spawn_subagents = true, can_edit_files = false, can_run_commands = false },
          subagents = { "explorer", "analyzer" },
        },
      },
    })

    local task_tool = require("hive.tools.task")
    local global_enum_before = vim.deepcopy(task_tool.schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum)

    local parent_chat = _G.make_chat(101)
    agents.activate("build", parent_chat, { silent = true })

    local generic_chat = _G.make_chat(102)
    agents.activate("generic", generic_chat, { silent = true })

    local generic_schema = generic_chat.tool_registry.schemas["<tool>task</tool>"]
    local parent_schema = parent_chat.tool_registry.schemas["<tool>task</tool>"]
    local global_enum_after = task_tool.schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum

    -- Mock spawn_child to track if anything spawns
    local spawned = {}
    local lifecycle = require("hive.tools.subagent.lifecycle")
    lifecycle.spawn_child = function(args)
      table.insert(spawned, args.agent_name)
      return nil, nil
    end

    local result = nil
    task_tool.cmds[1]({ chat = generic_chat }, {
      tasks = {
        { subagent_type = "generic", description = "recurse", prompt = "do work" },
      },
    }, {
      output_cb = function(res) result = res end,
    })

    return {
      generic_enum = generic_schema and generic_schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum,
      generic_desc_has_generic = generic_schema and generic_schema["function"].description:find("- generic:", 1, true) ~= nil,
      parent_has_generic = parent_schema and vim.tbl_contains(parent_schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum, "generic"),
      global_unchanged = vim.deep_equal(global_enum_before, global_enum_after),
      spawned_count = #spawned,
      result_status = result and result.status,
      result_mentions_generic = result and result.data and result.data:find("generic", 1, true) ~= nil,
      result_mentions_explorer = result and result.data and result.data:find("explorer", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.generic_enum, { "analyzer", "explorer" })
  expect.equality(facts.generic_desc_has_generic, false)
  expect.equality(facts.parent_has_generic, true)
  expect.equality(facts.global_unchanged, true)
  expect.equality(facts.spawned_count, 0)
  expect.equality(facts.result_status, "error")
  expect.equality(facts.result_mentions_generic, true)
  expect.equality(facts.result_mentions_explorer, true)
end

T["restrictions"]["mixed parallel task batch is atomically rejected in blocking and async modes"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    local config = require("hive.config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local chat = _G.make_chat(110)
    chat_config.set_allowed_agents(110, { "explorer" })

    local spawned = 0
    local lifecycle = require("hive.tools.subagent.lifecycle")
    lifecycle.spawn_child = function()
      spawned = spawned + 1
      return nil, nil
    end

    local task_tool = require("hive.tools.task")

    -- Blocking mode
    config.get().tools.async_delivery = false
    local blocking_res = nil
    task_tool.cmds[1]({ chat = chat }, {
      tasks = {
        { subagent_type = "explorer", description = "ok", prompt = "a" },
        { subagent_type = "analyzer", description = "disallowed", prompt = "b" },
      },
    }, {
      output_cb = function(res) blocking_res = res end,
    })

    -- Async delivery mode
    config.get().tools.async_delivery = true
    local async_res = nil
    task_tool.cmds[1]({ chat = chat }, {
      tasks = {
        { subagent_type = "explorer", description = "ok", prompt = "a" },
        { subagent_type = "analyzer", description = "disallowed", prompt = "b" },
      },
    }, {
      output_cb = function(res) async_res = res end,
    })

    return {
      spawned = spawned,
      blocking_status = blocking_res and blocking_res.status,
      blocking_has_analyzer = blocking_res and blocking_res.data:find("analyzer", 1, true) ~= nil,
      async_status = async_res and async_res.status,
      async_has_analyzer = async_res and async_res.data:find("analyzer", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.spawned, 0)
  expect.equality(facts.blocking_status, "error")
  expect.equality(facts.blocking_has_analyzer, true)
  expect.equality(facts.async_status, "error")
  expect.equality(facts.async_has_analyzer, true)
end

T["restrictions"]["empty allowlist omits enum from schemas and rejects calls cleanly"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local task_tool = require("hive.tools.task")
    local consult_tool = require("hive.tools.consult")

    local empty_task_schema = task_tool.build_schema({})
    local empty_consult_schema = consult_tool.build_schema({})

    local chat = _G.make_chat(120)
    chat_config.set_allowed_agents(120, {})

    local task_res, consult_res
    task_tool.cmds[1]({ chat = chat }, {
      tasks = { { description = "anything", prompt = "p" } },
    }, { output_cb = function(r) task_res = r end })

    consult_tool.cmds[1]({ chat = chat }, {
      advisor_type = "sage",
      question = "q",
      description = "d",
    }, { output_cb = function(r) consult_res = r end })

    return {
      task_enum_nil = empty_task_schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum == nil,
      task_desc = empty_task_schema["function"].description,
      consult_enum_nil = empty_consult_schema["function"].parameters.properties.advisor_type.enum == nil,
      consult_desc = empty_consult_schema["function"].description,
      task_status = task_res and task_res.status,
      consult_status = consult_res and consult_res.status,
    }
  ]])

  expect.equality(facts.task_enum_nil, true)
  expect.equality(facts.task_desc:lower():find("no ", 1, true) ~= nil, true)
  expect.equality(facts.consult_enum_nil, true)
  expect.equality(facts.consult_desc:lower():find("no ", 1, true) ~= nil, true)
  expect.equality(facts.task_status, "error")
  expect.equality(facts.consult_status, "error")
end

T["restrictions"]["omitted subagent_type picks allowed default under restriction and keeps legacy fallback when unrestricted"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local spawned = {}
    local lifecycle = require("hive.tools.subagent.lifecycle")
    lifecycle.spawn_child = function(args)
      table.insert(spawned, args.agent_name)
      return nil, nil
    end

    local task_tool = require("hive.tools.task")

    -- Restricted to only analyzer -> omitted subagent_type resolves to analyzer
    local restricted_chat = _G.make_chat(130)
    chat_config.set_allowed_agents(130, { "analyzer" })
    task_tool.cmds[1]({ chat = restricted_chat }, {
      tasks = { { description = "check", prompt = "p" } },
    }, { output_cb = function() end })

    -- Unrestricted -> unknown subagent_type keeps legacy default fallback (explorer)
    local open_chat = _G.make_chat(131)
    task_tool.cmds[1]({ chat = open_chat }, {
      tasks = { { subagent_type = "UNKNOWN", description = "check", prompt = "p" } },
    }, { output_cb = function() end })

    return {
      restricted_spawned = spawned[1],
      unrestricted_spawned = spawned[2],
    }
  ]])

  expect.equality(facts.restricted_spawned, "analyzer")
  expect.equality(facts.unrestricted_spawned, "explorer")
end

T["restrictions"]["consult enforces advisor restriction and CodeCompanionChatToolAdded syncs schemas"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")
    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local consult_tool = require("hive.tools.consult")
    local task_tool = require("hive.tools.task")

    local chat = _G.make_chat(140)
    chat_config.set_allowed_agents(140, { "explorer", "sage" })

    -- Manually add tools without agents.activate and fire CodeCompanionChatToolAdded
    chat.tool_registry.in_use.task = true
    chat.tool_registry.schemas["<tool>task</tool>"] = task_tool.schema
    chat.tool_registry.in_use.consult = true
    chat.tool_registry.schemas["<tool>consult</tool>"] = consult_tool.schema

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatToolAdded",
      data = { bufnr = 140, tool = "task" },
    })
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatToolAdded",
      data = { bufnr = 140, tool = "consult" },
    })

    local spawned = {}
    local lifecycle = require("hive.tools.subagent.lifecycle")
    lifecycle.spawn_child = function(args)
      table.insert(spawned, args.agent_name)
      return nil, nil
    end

    local rejected_res = nil
    consult_tool.cmds[1]({ chat = chat }, {
      advisor_type = "reviewer",
      question = "review this",
      description = "review",
    }, { output_cb = function(r) rejected_res = r end })

    local allowed_called = false
    lifecycle.spawn_child = function(args)
      allowed_called = (args.agent_name == "sage")
      return nil, nil
    end
    consult_tool.cmds[1]({ chat = chat }, {
      advisor_type = "sage",
      question = "advise",
      description = "advise",
    }, { output_cb = function() end })

    return {
      task_enum = chat.tool_registry.schemas["<tool>task</tool>"]["function"].parameters.properties.tasks.items.properties.subagent_type.enum,
      consult_enum = chat.tool_registry.schemas["<tool>consult</tool>"]["function"].parameters.properties.advisor_type.enum,
      rejected_status = rejected_res and rejected_res.status,
      rejected_mentions_reviewer = rejected_res and rejected_res.data:find("reviewer", 1, true) ~= nil,
      allowed_called = allowed_called,
      spawned_on_reject = #spawned,
    }
  ]])

  expect.equality(facts.task_enum, { "explorer" })
  expect.equality(facts.consult_enum, { "sage" })
  expect.equality(facts.rejected_status, "error")
  expect.equality(facts.rejected_mentions_reviewer, true)
  expect.equality(facts.allowed_called, true)
  expect.equality(facts.spawned_on_reject, 0)
end

T["restrictions"]["mixed-case custom agent names work across allowlists, chat_config, task, and consult"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local chat_config = require("hive.agents.chat_config")

    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
      keymap = {},
      definitions = {
        CodeWorker = {
          type = "subagent",
          name = "CodeWorker",
          description = "Mixed-case task worker",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
        },
        CodeReviewer = {
          type = "subagent",
          name = "CodeReviewer",
          is_advisor = true,
          description = "Mixed-case advisor",
          tools = { "read_file" },
          permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
        },
        generic = {
          type = "subagent",
          name = "generic",
          description = "Generic orchestrator",
          tools = { "read_file", "task", "consult" },
          permissions = { can_spawn_subagents = true, can_edit_files = false, can_run_commands = false },
          subagents = { "CodeWorker", "codereviewer" },
        },
      },
    })

    local chat = _G.make_chat(150)
    agents.activate("generic", chat, { silent = true })

    local allowed_task = chat_config.get_allowed_subagents(150, "task")
    local allowed_consult = chat_config.get_allowed_subagents(150, "consult")

    chat_config.set_allowed_agents(151, { "CodeWorker" })
    local is_allowed_exact = chat_config.is_agent_allowed(151, "CodeWorker")
    local enabled_cnt = chat_config.get_restriction_counts(151)

    local spawned_task, spawned_consult
    local lifecycle = require("hive.tools.subagent.lifecycle")
    lifecycle.spawn_child = function(args)
      if args.model_type == "small" then
        spawned_task = args.agent_name
      else
        spawned_consult = args.agent_name
      end
      return nil, nil
    end

    local task_tool = require("hive.tools.task")
    local consult_tool = require("hive.tools.consult")

    task_tool.cmds[1]({ chat = chat }, {
      tasks = { { subagent_type = "CodeWorker", description = "work", prompt = "p" } },
    }, { output_cb = function() end })

    consult_tool.cmds[1]({ chat = chat }, {
      advisor_type = "CodeReviewer",
      question = "review",
      description = "review",
    }, { output_cb = function() end })

    return {
      allowed_task = allowed_task,
      allowed_consult = allowed_consult,
      is_allowed_exact = is_allowed_exact,
      enabled_cnt = enabled_cnt,
      spawned_task = spawned_task,
      spawned_consult = spawned_consult,
    }
  ]])

  expect.equality(facts.allowed_task, { "CodeWorker" })
  expect.equality(facts.allowed_consult, { "CodeReviewer" })
  expect.equality(facts.is_allowed_exact, true)
  expect.equality(facts.enabled_cnt, 1)
  expect.equality(facts.spawned_task, "CodeWorker")
  expect.equality(facts.spawned_consult, "CodeReviewer")
end

return T
