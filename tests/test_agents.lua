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

        vim.fn.delete(vim.fs.joinpath(vim.fn.getcwd(), ".hive"), "rf")

        local function tool(description)
          return {
            schema = {
              ["function"] = {
                description = description,
              },
            },
          }
        end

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
                opts = {
                  auto_submit_errors = false,
                  auto_submit_success = false,
                },
                groups = {},
              },
            },
          },
        }

        package.loaded["codecompanion"] = {
          buf_get_chat = function(bufnr)
            return _G._chat_by_buf and _G._chat_by_buf[bufnr]
          end,
        }

        package.loaded["hive.tools.todo"] = {
          clear_todos = function() end,
          setup_keymap = function() end,
          get_todowrite = function()
            return tool("Write todos")
          end,
          get_todoread = function()
            return tool("Read todos")
          end,
        }

        package.loaded["hive.tools.task"] = tool("Task tool")
        package.loaded["hive.tools.consult"] = tool("Consult tool")
        package.loaded["hive.tools.list_directory"] = tool("List directory tool")
        package.loaded["hive.tools.subagent.model_picker"] = {
          setup = function() end,
        }
        package.loaded["hive.confirm"] = function(opts)
          opts.on_choice(1, "Approve")
        end
        package.loaded["hive.agent_manager"] = {
          toggle = function() end,
        }
        package.loaded["hive.tools"] = {
          get = function()
            return nil
          end,
        }

        package.loaded["hive.agents.markdown"] = {
          default_dir = function()
            return ""
          end,
          load_from_dir = function()
            return {}
          end,
        }

        package.loaded["hive.agents.prompts"] = {
          get = function(agent_name, chat)
            local adapter_name = chat and chat.adapter and chat.adapter.name or "unknown"
            local model_name = chat and chat.adapter and chat.adapter.schema and chat.adapter.schema.model
                and chat.adapter.schema.model.default
              or ""
            return string.format("PROMPT:%s|Adapter:%s/%s", agent_name, adapter_name, model_name)
          end,
        }

        package.loaded["hive.agents.navigation"] = {
          setup = function() end,
          setup_winbar = function() end,
          flash_model_info = function() end,
          refresh_winbar = function() end,
        }

        _G._chat_by_buf = {}

        _G.new_chat = function(bufnr, model_name)
          local chat = {
            bufnr = bufnr,
            adapter = {
              name = "test_adapter",
              formatted_name = "test_adapter",
              schema = {
                model = {
                  default = model_name or "model-a",
                },
              },
            },
            messages = {
              {
                role = "system",
                content = "default system prompt",
                _meta = { tag = "system_prompt_from_config", index = 1 },
                opts = { visible = false },
              },
            },
            context_items = {},
            context = {
              clear_rendered = function() end,
              render = function() end,
            },
          }

          function chat:remove_tagged_message(tag)
            self.messages = vim
              .iter(self.messages)
              :filter(function(msg)
                return not (msg._meta and msg._meta.tag == tag)
              end)
              :totable()
          end

          function chat:add_message(data, opts)
            opts = opts or {}
            local message = {
              role = data.role,
              content = data.content,
              opts = { visible = opts.visible ~= false },
            }

            if opts.context then message.context = opts.context end
            if opts._meta then message._meta = vim.deepcopy(opts._meta) end

            local index = opts.index or (message._meta and message._meta.index)
            if index then
              table.insert(self.messages, index, message)
            else
              table.insert(self.messages, message)
            end
          end

          function chat:set_system_prompt()
            self:add_message({
              role = "system",
              content = "restored system prompt",
            }, {
              visible = false,
              _meta = { tag = "system_prompt_from_config", index = 1 },
            })
          end

          chat.tool_registry = {
            in_use = {},
            schemas = {},
            groups = {},
            add_single_tool = function() end,
          }

          function chat.tool_registry:add_group(group_name, opts)
            local tools_config = opts and opts.config or {}
            local group_config = tools_config.groups and tools_config.groups[group_name]
            if not group_config then return nil end

            self.groups[group_name] = vim.deepcopy(group_config.tools or {})
            table.insert(chat.context_items, { id = "<group>" .. group_name .. "</group>" })

            for _, tool_name in ipairs(group_config.tools or {}) do
              self.in_use[tool_name] = true
              self.schemas["<tool>" .. tool_name .. "</tool>"] = { name = tool_name }
            end

            return self
          end

          function chat.tool_registry:remove_group(group_name)
            local tools = self.groups[group_name]
            if not tools then return end

            for _, tool_name in ipairs(tools) do
              self.in_use[tool_name] = nil
              self.schemas["<tool>" .. tool_name .. "</tool>"] = nil
            end
            self.groups[group_name] = nil

            chat.context_items = vim.iter(chat.context_items):filter(function(item)
              if item.id == "<group>" .. group_name .. "</group>" then return false end
              return true
            end):totable()
          end

          function chat.tool_registry:add(tool_name)
            self.in_use[tool_name] = true
            self.schemas["<tool>" .. tool_name .. "</tool>"] = { name = tool_name }
            table.insert(chat.context_items, { id = "<tool>" .. tool_name .. "</tool>" })
          end

          function chat.tool_registry:add_tool_system_prompt()
            chat:remove_tagged_message("tool_system_prompt")
            chat:add_message({
              role = "system",
              content = "tool system prompt",
            }, {
              visible = false,
              _meta = { tag = "tool_system_prompt", index = 2 },
            })
          end

          _G._chat_by_buf[bufnr] = chat
          return chat
        end

        package.loaded["hive.agents"] = nil
        package.loaded["hive.agents.registry"] = nil
        package.loaded["hive.agents.hierarchy"] = nil
        package.loaded["hive.plan"] = nil
        package.loaded["hive.tools.plan"] = nil

        local agents = require("hive.agents")
        agents.setup({
          load_default_agents = false,
          load_cwd_agents = false,
          keymap = {},
        })

        require("hive.agents.hierarchy").clear()
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["agents"] = new_set()

T["agents"]["activate applies plan agent prompt, tools, and session"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local hierarchy = require("hive.agents.hierarchy")
    local plan = require("hive.plan")

    local chat = _G.new_chat(101, "model-a")
    local ok = agents.activate("plan", chat, { silent = true })

    local tags = {}
    local prompt_content = ""
    for _, msg in ipairs(chat.messages) do
      if msg._meta and msg._meta.tag then
        tags[msg._meta.tag] = (tags[msg._meta.tag] or 0) + 1
      end
      if msg._meta and msg._meta.tag == "agent_system_prompt" then prompt_content = msg.content end
    end

    local has_group = false
    for _, item in ipairs(chat.context_items) do
      if item.id == "<group>agent_plan</group>" then
        has_group = true
        break
      end
    end

    local session = hierarchy.get_session(chat.bufnr)
    local state = plan.get(chat.bufnr)

    return {
      ok = ok,
      active = agents.active(chat.bufnr),
      plan_active = plan.is_active(chat.bufnr),
      plan_file_exists = state and vim.uv.fs_stat(state.file_path) ~= nil or false,
      agent_prompt_count = tags.agent_system_prompt or 0,
      has_default_prompt = (tags.system_prompt_from_config or 0) > 0,
      has_group = has_group,
      has_task_tool = chat.tool_registry.in_use.task == true,
      session_agent = session and session.agent_name or "",
      session_type = session and session.agent_type or "",
      prompt_content = prompt_content,
    }
  ]])

  expect.equality(summary.ok, true)
  expect.equality(summary.active, "plan")
  expect.equality(summary.plan_file_exists, true)
  expect.equality(summary.agent_prompt_count, 1)
  expect.equality(summary.has_default_prompt, false)
  expect.equality(summary.has_group, true)
  expect.equality(summary.has_task_tool, true)
  expect.equality(summary.session_agent, "plan")
  expect.equality(summary.session_type, "agent")
  expect.equality(summary.prompt_content:find("PROMPT:plan|Adapter:test_adapter/model-a", 1, true) ~= nil, true)
  expect.equality(summary.prompt_content:find("<plan%-workflow>", 1) ~= nil, true)
end

T["agents"]["cycle switches between build and plan in sorted order"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local chat = _G.new_chat(102, "model-a")

    agents.activate("build", chat, { silent = true })
    agents._cycle_agent(chat)
    local first = agents.active(chat.bufnr)
    agents._cycle_agent(chat)
    local second = agents.active(chat.bufnr)

    return {
      first = first,
      second = second,
    }
  ]])

  expect.equality(summary.first, "plan")
  expect.equality(summary.second, "build")
end

T["agents"]["switching from plan to build adds reminder and cleans old group"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local chat = _G.new_chat(103, "model-a")

    agents.activate("plan", chat, { silent = true })
    agents.activate("build", chat, { silent = true })

    local reminder = ""
    local agent_prompt_count = 0
    local last_prompt_agent = ""
    for _, msg in ipairs(chat.messages) do
      if msg._meta and msg._meta.tag == "agent_change_reminder" then reminder = msg.content end
      if msg._meta and msg._meta.tag == "agent_system_prompt" then
        agent_prompt_count = agent_prompt_count + 1
        last_prompt_agent = msg._meta.agent or ""
      end
    end

    local has_plan_group = false
    local has_build_group = false
    for _, item in ipairs(chat.context_items) do
      if item.id == "<group>agent_plan</group>" then has_plan_group = true end
      if item.id == "<group>agent_build</group>" then has_build_group = true end
    end

    return {
      active = agents.active(chat.bufnr),
      reminder = reminder,
      agent_prompt_count = agent_prompt_count,
      last_prompt_agent = last_prompt_agent,
      has_plan_group = has_plan_group,
      has_build_group = has_build_group,
      has_run_command = chat.tool_registry.in_use.run_command == true,
    }
  ]])

  expect.equality(summary.active, "build")
  expect.equality(summary.agent_prompt_count, 1)
  expect.equality(summary.last_prompt_agent, "build")
  expect.equality(summary.has_plan_group, false)
  expect.equality(summary.has_build_group, true)
  expect.equality(summary.has_run_command, true)
  expect.equality(summary.reminder:find("changed from plan to build", 1, true) ~= nil, true)
end

T["agents"]["model change event refreshes prompt without duplicates"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local chat = _G.new_chat(104, "model-a")

    agents.activate("build", chat, { silent = true })

    local before = ""
    for _, msg in ipairs(chat.messages) do
      if msg._meta and msg._meta.tag == "agent_system_prompt" then before = msg.content end
    end

    chat.adapter.schema.model.default = "model-b"
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatModel",
      data = { bufnr = chat.bufnr },
    })

    local after = ""
    local count = 0
    for _, msg in ipairs(chat.messages) do
      if msg._meta and msg._meta.tag == "agent_system_prompt" then
        count = count + 1
        after = msg.content
      end
    end

    return {
      before = before,
      after = after,
      count = count,
    }
  ]])

  expect.equality(summary.count, 1)
  expect.equality(summary.before == summary.after, false)
  expect.equality(summary.after:find("PROMPT:build|Adapter:test_adapter/model-b", 1, true) ~= nil, true)
end

T["agents"]["entering plan mode creates plan file and augments prompt"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local plan = require("hive.plan")
    local chat = _G.new_chat(105, "model-a")

    agents.activate("build", chat, { silent = true })
    local state = assert(plan.enter(chat))
    agents.refresh_active_agent(chat)

    local prompt = ""
    for _, msg in ipairs(chat.messages) do
      if msg._meta and msg._meta.tag == "agent_system_prompt" then prompt = msg.content end
    end

    return {
      active = agents.active(chat.bufnr),
      file_exists = vim.uv.fs_stat(state.file_path) ~= nil,
      path = state.file_path,
      has_suffix = prompt:find("<plan%-workflow>", 1) ~= nil,
    }
  ]])

  expect.equality(summary.active, "build")
  expect.equality(summary.file_exists, true)
  expect.equality(summary.path:find("/.hive/plans/chat%-105%.md$") ~= nil, true)
  expect.equality(summary.has_suffix, true)
end

T["agents"]["plan tools write read and exit back to build"] = function()
  local summary = child.lua([[
    local agents = require("hive.agents")
    local plan_tools = require("hive.tools.plan")
    local chat = _G.new_chat(106, "model-a")

    agents.activate("build", chat, { silent = true })

    local enter = assert(plan_tools.get("enter_plan_mode"))
    local write = assert(plan_tools.get("write_plan_file"))
    local read = assert(plan_tools.get("read_plan_file"))
    local exit = assert(plan_tools.get("exit_plan_mode"))

    local enter_result = enter.cmds[1]({ chat = chat }, {}, {})
    vim.wait(1000, function()
      return require("hive.plan").is_active(chat.bufnr)
    end)
    local write_result = write.cmds[1]({ chat = chat }, { content = "# Plan\n\n1. Inspect\n2. Implement" }, {})
    local read_result = read.cmds[1]({ chat = chat }, {}, {})

    local exit_result = nil
    exit.cmds[1]({ chat = chat }, { summary = "Implement with approval" }, {
      output_cb = function(result)
        exit_result = result
      end,
    })

    vim.wait(1000, function()
      return exit_result ~= nil
    end)

    return {
      enter_status = enter_result.status,
      write_status = write_result.status,
      read_status = read_result.status,
      exit_status = exit_result and exit_result.status or "missing",
      active = agents.active(chat.bufnr),
      read_has_plan = read_result.data:find("# Plan", 1, true) ~= nil,
      exit_mentions_workflow = exit_result and exit_result.data:find("Exited plan mode and restored the current workflow.", 1, true) ~= nil or false,
    }
  ]])

  expect.equality(summary.enter_status, "success")
  expect.equality(summary.write_status, "success")
  expect.equality(summary.read_status, "success")
  expect.equality(summary.exit_status, "success")
  expect.equality(summary.active, "build")
  expect.equality(summary.read_has_plan, true)
  expect.equality(summary.exit_mentions_workflow, true)
end

T["agents"]["build agent toolset contains team and build_agent without swarm, syncs schemas, and prompts describe non-blocking team workflow"] = function()
  local summary = child.lua([[
    local registry = require("hive.agents.registry")
    local agents = require("hive.agents")
    local cc_config = package.loaded["codecompanion.config"]

    local build_tools = registry.get_tools("build")
    local chat = _G.new_chat(107, "model-a")
    agents.activate("build", chat, { silent = true })

    package.loaded["hive.agents.prompts"] = nil
    local prompts = require("hive.agents.prompts")
    prompts.clear_cache()

    local default_prompt = prompts.get("build", {
      adapter = { name = "anthropic", schema = { model = { default = "claude-sonnet-4" } } },
    }) or ""
    local openai_prompt = prompts.get("build", {
      adapter = { name = "openai", schema = { model = { default = "gpt-5" } } },
    }) or ""

    return {
      build_tools = build_tools,
      in_use_team = chat.tool_registry.in_use.team == true,
      in_use_build_agent = chat.tool_registry.in_use.build_agent == true,
      in_use_swarm = chat.tool_registry.in_use.swarm == true,
      registered_team = cc_config.interactions.chat.tools.team ~= nil,
      registered_build_agent = cc_config.interactions.chat.tools.build_agent ~= nil,
      team_schema_name = chat.tool_registry.schemas["<tool>team</tool>"]
        and chat.tool_registry.schemas["<tool>team</tool>"]["function"]
        and chat.tool_registry.schemas["<tool>team</tool>"]["function"].name,
      build_agent_schema_name = chat.tool_registry.schemas["<tool>build_agent</tool>"]
        and chat.tool_registry.schemas["<tool>build_agent</tool>"]["function"]
        and chat.tool_registry.schemas["<tool>build_agent</tool>"]["function"].name,
      default_prompt = default_prompt,
      openai_prompt = openai_prompt,
    }
  ]])

  expect.equality(vim.tbl_contains(summary.build_tools, "team"), true)
  expect.equality(vim.tbl_contains(summary.build_tools, "build_agent"), true)
  expect.equality(vim.tbl_contains(summary.build_tools, "swarm"), false)
  expect.equality(summary.in_use_team, true)
  expect.equality(summary.in_use_build_agent, true)
  expect.equality(summary.in_use_swarm, false)
  expect.equality(summary.registered_team, true)
  expect.equality(summary.registered_build_agent, true)
  expect.equality(summary.team_schema_name, "team")
  expect.equality(summary.build_agent_schema_name, "build_agent")

  for _, prompt in ipairs({ summary.default_prompt, summary.openai_prompt }) do
    expect.equality(prompt:find("SWARM ORCHESTRATION", 1, true) == nil, true)
    expect.equality(prompt:find("TEAM ORCHESTRATION", 1, true) ~= nil, true)
    expect.equality(prompt:find("build_agent", 1, true) ~= nil, true)
    expect.equality(prompt:find("blueprint_id", 1, true) ~= nil, true)
    expect.equality(prompt:find("]c", 1, true) ~= nil, true)
    expect.equality(prompt:find("<team_events>", 1, true) ~= nil, true)
    expect.equality(prompt:lower():find("poll", 1, true) ~= nil, true)
  end
end

T["agents"]["setup registers approve_blueprints keymap, clears blueprints on CodeCompanionChatClosed, and updates gd debug output"] = function()
  local summary = child.lua([[
    local hive_config = require("hive.config")
    local cc_config = package.loaded["codecompanion.config"]
    cc_config.interactions.chat.keymaps = {
      debug = { modes = { n = "gd" }, description = "Debug" },
    }

    -- Default prefix: ]c
    hive_config.setup({})
    local agents = require("hive.agents")
    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
    })
    local default_km = vim.deepcopy(cc_config.interactions.chat.keymaps.approve_blueprints)

    -- Custom prefix: \c
    cc_config.interactions.chat.keymaps = {
      debug = { modes = { n = "gd" }, description = "Debug" },
    }
    hive_config.setup({
      agents = {
        keymap = { prefix = "\\" },
      },
    })
    agents.setup({
      load_default_agents = false,
      load_cwd_agents = false,
    })
    local custom_km = vim.deepcopy(cc_config.interactions.chat.keymaps.approve_blueprints)

    -- Keymap callback delegates to hive.builder.open_approval(chat)
    local builder = require("hive.builder")
    local orig_open_approval = builder.open_approval
    local opened_for = nil
    builder.open_approval = function(c)
      opened_for = c
    end
    local chat_bufnr = vim.api.nvim_create_buf(false, true)
    local km_chat = _G.new_chat(chat_bufnr, "model-a")
    custom_km.callback(km_chat)
    builder.open_approval = orig_open_approval

    -- Pending + approved blueprints and CodeCompanionChatClosed cleanup
    local blueprints = require("hive.builder.blueprints")
    blueprints.clear_all()
    km_chat.tools = {
      refresh = function(self)
        self.tools_config = { read_file = { description = "Read file" }, groups = {} }
        return self
      end,
    }
    local snap = require("hive.builder.catalog").build_snapshot(km_chat)
    local batch = assert(blueprints.enqueue_batch(km_chat, {
      {
        name = "bp_one",
        role = "Role 1",
        base_preset = "implementer",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work 1",
      },
      {
        name = "bp_two",
        role = "Role 2",
        base_preset = "tester",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Work 2",
      },
    }, snap))
    assert(blueprints.approve(km_chat.bufnr, batch.pending_ids[1]))

    -- gd debug window injects Active Team + Blueprints summary
    agents.activate("build", km_chat, { silent = true })
    km_chat.debug = function()
      return { model = "model-a" }, {}
    end

    local debug_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(debug_buf, 0, -1, false, {
      "-- Buffer Number: " .. tostring(chat_bufnr),
      "-- Adapter: test_adapter",
    })
    package.loaded["codecompanion.interactions.chat.debug"] = {
      new = function()
        return {
          bufnr = debug_buf,
          render = function() end,
        }
      end,
    }

    local orig_team_mod = package.loaded["hive.team"]
    package.loaded["hive.team"] = {
      get_active = function(b)
        if b == km_chat.bufnr then
          return {
            state = { name = "alpha", status = "active" },
            get_status = function()
              return {
                id = "team_1",
                name = "alpha",
                status = "active",
                members = { dev = { status = "running" }, qa = { status = "idle" } },
                tasks = { pending = 0, assigned = 1, in_progress = 1, blocked = 0, completed = 2, cancelled = 0 },
              }
            end,
          }
        end
      end,
    }
    cc_config.interactions.chat.keymaps.debug.callback(km_chat)
    package.loaded["hive.team"] = orig_team_mod

    local debug_lines = vim.api.nvim_buf_get_lines(debug_buf, 0, -1, false)

    local clear_calls = {}
    local orig_clear = builder.clear
    builder.clear = function(b)
      table.insert(clear_calls, b)
      return orig_clear(b)
    end
    local pending_before_close = blueprints.pending_count(km_chat.bufnr)
    local approved_before_close = #blueprints.list_approved(km_chat.bufnr)

    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatClosed",
      data = { bufnr = km_chat.bufnr },
    })

    local pending_after_close = blueprints.pending_count(km_chat.bufnr)
    local approved_after_close = #blueprints.list_approved(km_chat.bufnr)
    builder.clear = orig_clear

    return {
      chat_bufnr = chat_bufnr,
      default_modes = default_km and default_km.modes,
      custom_modes = custom_km and custom_km.modes,
      opened_bufnr = opened_for and opened_for.bufnr,
      debug_text = table.concat(debug_lines, "\n"),
      clear_calls = clear_calls,
      pending_before_close = pending_before_close,
      approved_before_close = approved_before_close,
      pending_after_close = pending_after_close,
      approved_after_close = approved_after_close,
    }
  ]])

  expect.equality(summary.default_modes, { n = "]c" })
  expect.equality(summary.custom_modes, { n = "\\c" })
  expect.equality(summary.opened_bufnr, summary.chat_bufnr)
  expect.equality(summary.debug_text:find('-- Active Team: "alpha"', 1, true) ~= nil, true)
  expect.equality(summary.debug_text:find("members=2", 1, true) ~= nil, true)
  expect.equality(summary.debug_text:find("-- Blueprints: 1 pending, 1 approved", 1, true) ~= nil, true)
  expect.equality(summary.pending_before_close, 1)
  expect.equality(summary.approved_before_close, 1)
  expect.equality(vim.tbl_contains(summary.clear_calls, summary.chat_bufnr), true)
  expect.equality(summary.pending_after_close, 0)
  expect.equality(summary.approved_after_close, 0)
end

T["agents"]["CodeCompanionChatClosed resets diagnostics for closed parent and child buffers"] = function()
  local result = child.lua([[
    local agents = require("hive.agents")
    local hierarchy = require("hive.agents.hierarchy")
    agents._setup_chat_events()

    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    local ns = vim.api.nvim_create_namespace("test_chat_close_diag")

    vim.diagnostic.set(ns, parent_buf, { { lnum = 0, col = 0, message = "parent stale diag" } })
    vim.diagnostic.set(ns, child_buf, { { lnum = 0, col = 0, message = "child stale diag" } })

    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build" })
    hierarchy.create_session({ bufnr = child_buf, parent_bufnr = parent_buf, agent_name = "explore" })

    package.loaded["codecompanion"] = {
      buf_get_chat = function(b)
        if b == child_buf then
          return {
            bufnr = child_buf,
            close = function()
              -- Simulate Chat:close() deleting buffer while nested inside a User autocmd
              local aug = vim.api.nvim_create_augroup("TestChildCloseWrap", { clear = true })
              vim.api.nvim_create_autocmd("User", {
                group = aug,
                pattern = "TestChildCloseInner",
                callback = function()
                  if vim.api.nvim_buf_is_valid(child_buf) then
                    vim.api.nvim_buf_delete(child_buf, { force = true })
                  end
                end,
              })
              vim.api.nvim_exec_autocmds("User", { pattern = "TestChildCloseInner" })
              pcall(vim.api.nvim_del_augroup_by_id, aug)
            end,
          }
        end
        return nil
      end,
    }

    -- Simulate parent close firing CodeCompanionChatClosed + nvim_buf_delete inside a non-nested autocmd
    local aug = vim.api.nvim_create_augroup("TestParentCloseWrap", { clear = true })
    vim.api.nvim_create_autocmd("User", {
      group = aug,
      pattern = "TestParentCloseOuter",
      callback = function()
        vim.api.nvim_exec_autocmds("User", {
          pattern = "CodeCompanionChatClosed",
          data = { bufnr = parent_buf },
        })
        if vim.api.nvim_buf_is_valid(parent_buf) then
          vim.api.nvim_buf_delete(parent_buf, { force = true })
        end
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "TestParentCloseOuter" })
    pcall(vim.api.nvim_del_augroup_by_id, aug)

    -- Wait for vim.schedule(close_children_recursive) to run
    vim.wait(1000, function()
      return not vim.api.nvim_buf_is_valid(child_buf)
    end)

    local remaining = vim.diagnostic.get()
    return {
      parent_valid = vim.api.nvim_buf_is_valid(parent_buf),
      child_valid = vim.api.nvim_buf_is_valid(child_buf),
      diag_count = #remaining,
    }
  ]])

  expect.equality(result.parent_valid, false)
  expect.equality(result.child_valid, false)
  expect.equality(result.diag_count, 0)
end

return T
