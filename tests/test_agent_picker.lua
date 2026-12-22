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
            shared = { rules = { opts = {} } },
            chat = {
              keymaps = {},
              tools = {
                opts = { auto_submit_errors = false, auto_submit_success = false },
                groups = {},
              },
            },
          },
        }

        package.loaded["hive.utils.notify"] = function() end
        package.loaded["hive.spinner"] = {
          get_winbar_segment = function() return nil end,
        }
        package.loaded["hive.tools.subagent.approval"] = {
          is_enabled = function() return false end,
          get_mode = function() return "ask" end,
        }

        local config = require("hive.config")
        config.setup({
          agents = {
            small_model = nil,
            big_model = nil,
            confirm_expensive_models = {},
          },
        })

        _G.make_chat = function(bufnr, adapter_name, model_name, settings)
          return {
            bufnr = bufnr or 50,
            settings = settings or { model = model_name or "gpt-5" },
            adapter = {
              name = adapter_name or "openai",
              type = "http",
              schema = { model = { default = model_name or "gpt-5" } },
            },
            tool_registry = {
              in_use = { task = true, consult = true },
              schemas = {},
            },
          }
        end
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["picker"] = new_set()

T["picker"]["_build_items returns task, consult, team, and builder agents sorted by kind and name"] = function()
  local facts = child.lua([[
    local picker = require("hive.tools.subagent.model_picker")
    local chat = _G.make_chat(51, "openai", "gpt-5")
    local items = picker._build_items(chat)

    local names = {}
    local kinds = {}
    local kind_seq = {}
    local by_kind = { task = {}, consult = {}, team = {}, builder = {} }
    for _, item in ipairs(items) do
      table.insert(names, item.name)
      kinds[item.name] = item.kind
      if kind_seq[#kind_seq] ~= item.kind then table.insert(kind_seq, item.kind) end
      if by_kind[item.kind] then table.insert(by_kind[item.kind], item.name) end
    end

    return {
      names = names,
      kinds = kinds,
      kind_seq = kind_seq,
      by_kind = by_kind,
      has_build = vim.tbl_contains(names, "build"),
      has_plan = vim.tbl_contains(names, "plan"),
      has_swarm = vim.tbl_contains(names, "swarm_worker"),
      first_kind = items[1] and items[1].kind,
      last_kind = items[#items] and items[#items].kind,
      all_enabled = vim.iter(items):all(function(i) return i.enabled == true end),
    }
  ]])

  expect.equality(facts.has_build, false)
  expect.equality(facts.has_plan, false)
  expect.equality(facts.has_swarm, false)
  expect.equality(facts.kind_seq, { "task", "consult", "team", "builder" })
  expect.equality(facts.first_kind, "task")
  expect.equality(facts.last_kind, "builder")
  expect.equality(facts.all_enabled, true)
  expect.equality(facts.kinds.explorer, "task")
  expect.equality(facts.kinds.sage, "consult")
  expect.equality(facts.by_kind.team, { "implementer", "team_worker", "tester", "validator" })
  expect.equality(facts.by_kind.builder, { "agent_builder" })
end

T["picker"]["preview includes Skills line when agent configures skills and omits it otherwise"] = function()
  local facts = child.lua([[
    local registry = require("hive.agents.registry")
    local picker_mod = require("hive.tools.subagent.model_picker")

    registry.register("skill_dev", {
      type = "subagent",
      name = "skill_dev",
      is_team = true,
      description = "Team dev with skills",
      skills = { "tdd", "postgres" },
      tools = { "read_file" },
      permissions = { can_spawn_subagents = false, can_edit_files = true, can_run_commands = false },
    })

    local captured_opts = nil
    package.loaded["snacks"] = {
      picker = {
        util = { align = function(s) return s end },
        pick = function(opts)
          captured_opts = opts
          return {
            selected = function() return {} end,
            current = function() return nil end,
            refresh = function() end,
            close = function() end,
          }
        end,
      },
    }

    local chat = _G.make_chat(56, "openai", "gpt-5")
    picker_mod.callback(chat)

    local items = picker_mod._build_items(chat)
    local skill_item, plain_item
    for _, it in ipairs(items) do
      if it.name == "skill_dev" then skill_item = it end
      if it.name == "explorer" then plain_item = it end
    end

    local function capture_preview(item)
      local lines = nil
      captured_opts.preview({
        item = item,
        preview = {
          reset = function() end,
          set_lines = function(_, l) lines = l end,
          highlight = function() end,
        },
      })
      return lines or {}
    end

    local skill_lines = table.concat(capture_preview(skill_item), "\n")
    local plain_lines = table.concat(capture_preview(plain_item), "\n")

    return {
      has_skills_header = skill_lines:find("Skills:", 1, true) ~= nil,
      has_skills_values = skill_lines:find("tdd, postgres", 1, true) ~= nil,
      plain_has_skills = plain_lines:find("Skills:", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.has_skills_header, true)
  expect.equality(facts.has_skills_values, true)
  expect.equality(facts.plain_has_skills, false)
end

T["picker"]["snacks.picker opens with focus=list, non-colliding keys, and live actions (toggle, p, x, r)"] = function()
  local facts = child.lua([[
    local picker_mod = require("hive.tools.subagent.model_picker")
    local chat_config = require("hive.agents.chat_config")

    local captured_opts = nil
    local refresh_calls = 0
    local mock_picker = {
      _selected = {},
      _current = { name = "explorer", kind = "task" },
      selected = function(self) return self._selected end,
      current = function(self) return self._current end,
      refresh = function() refresh_calls = refresh_calls + 1 end,
      close = function() end,
    }

    package.loaded["snacks"] = {
      picker = {
        util = {
          align = function(s, w) return s .. string.rep(" ", math.max(0, w - #s)) end,
        },
        pick = function(opts)
          captured_opts = opts
          return mock_picker
        end,
      },
    }

    local chat = _G.make_chat(52, "openai", "gpt-5", {
      model = "gpt-5",
      ["reasoning.effort"] = "medium",
    })
    picker_mod.callback(chat)

    local list_keys = captured_opts.win and captured_opts.win.list and captured_opts.win.list.keys or {}
    local input_keys = captured_opts.win and captured_opts.win.input and captured_opts.win.input.keys or {}

    -- Toggle explorer off
    captured_opts.actions.toggle_agent(mock_picker, mock_picker._current)
    local explorer_after_toggle = chat_config.is_agent_allowed(52, "explorer")
    local task_schema = chat.tool_registry.schemas["<tool>task</tool>"]
    local task_enum = task_schema and task_schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum

    -- Press `p` (all -> current chat model)
    captured_opts.actions.all_to_chat_model(mock_picker)
    local sage_after_p = chat_config.get_model_override(52, "sage")
    local explorer_after_p = chat_config.get_model_override(52, "explorer")

    -- Press `x` on explorer -> clears only explorer, keeps sage
    captured_opts.actions.clear_override(mock_picker, mock_picker._current)
    local explorer_after_x = chat_config.get_model_override(52, "explorer")
    local sage_after_x = chat_config.get_model_override(52, "sage")

    -- Press `r` -> resets both allowed_agents and model_overrides
    captured_opts.actions.reset_chat(mock_picker)
    local explorer_allowed_after_r = chat_config.is_agent_allowed(52, "explorer")
    local sage_after_r = chat_config.get_model_override(52, "sage")

    return {
      focus = captured_opts.focus,
      has_cm_list = list_keys["<C-m>"] ~= nil,
      has_cm_input = input_keys["<C-m>"] ~= nil,
      has_m = list_keys["m"] ~= nil,
      has_p = list_keys["p"] ~= nil,
      has_M = list_keys["M"] ~= nil,
      has_x = list_keys["x"] ~= nil,
      has_r = list_keys["r"] ~= nil,
      refresh_calls = refresh_calls,
      explorer_after_toggle = explorer_after_toggle,
      task_enum_has_explorer = task_enum and vim.tbl_contains(task_enum, "explorer"),
      sage_after_p = sage_after_p,
      explorer_after_p = explorer_after_p,
      explorer_after_x = explorer_after_x,
      sage_after_x = sage_after_x,
      explorer_allowed_after_r = explorer_allowed_after_r,
      sage_after_r = sage_after_r,
    }
  ]])

  expect.equality(facts.focus, "list")
  expect.equality(facts.has_cm_list, false)
  expect.equality(facts.has_cm_input, false)
  expect.equality(facts.has_m, true)
  expect.equality(facts.has_p, true)
  expect.equality(facts.has_M, true)
  expect.equality(facts.has_x, true)
  expect.equality(facts.has_r, true)
  expect.equality(facts.refresh_calls, 4)
  expect.equality(facts.explorer_after_toggle, false)
  expect.equality(facts.task_enum_has_explorer, false)
  expect.equality(facts.sage_after_p, { adapter = "openai", model = "gpt-5", reasoning_effort = "medium" })
  expect.equality(facts.explorer_after_p, { adapter = "openai", model = "gpt-5", reasoning_effort = "medium" })
  expect.equality(facts.explorer_after_x, nil)
  expect.equality(facts.sage_after_x, { adapter = "openai", model = "gpt-5", reasoning_effort = "medium" })
  expect.equality(facts.explorer_allowed_after_r, true)
  expect.equality(facts.sage_after_r, nil)
end

T["picker"]["set_model supports multi-select, reasoning effort, non-reasoning skip, and inherit sentinel"] = function()
  local facts = child.lua([[
    local picker_mod = require("hive.tools.subagent.model_picker")
    local chat_config = require("hive.agents.chat_config")

    package.loaded["codecompanion.adapters.ui"] = {
      get_adapters_list = function() return { "openai", "anthropic" } end,
      list_http_models = function(adapter)
        if adapter.name == "openai" then
          return { { id = "gpt-5" }, { id = "gpt-4o" } }
        end
        return { { id = "claude-sonnet-4" }, { id = "claude-haiku-4" } }
      end,
    }

    package.loaded["codecompanion.adapters"] = {
      resolve = function(name, opts)
        if name == "openai" then
          local m = opts and opts.model or "gpt-5"
          return {
            name = "openai",
            type = "http",
            schema = {
              model = { default = m },
              ["reasoning.effort"] = {
                enabled = function() return m == "gpt-5" end,
                choices = { "high", "medium", "low" },
              },
            },
          }
        end
        return {
          name = name,
          type = "http",
          schema = { model = { default = opts and opts.model or "claude-sonnet-4" } },
        }
      end,
    }

    local captured_opts = nil
    local pick_count = 0
    local mock_picker = {
      _selected = { { name = "explorer" }, { name = "analyzer" } },
      _current = { name = "explorer" },
      selected = function(self) return self._selected end,
      current = function(self) return self._current end,
      refresh = function() end,
      close = function() end,
    }
    package.loaded["snacks"] = {
      picker = {
        util = { align = function(s) return s end },
        pick = function(opts)
          pick_count = pick_count + 1
          captured_opts = opts
          return mock_picker
        end,
      },
    }

    local chat = _G.make_chat(53, "openai", "gpt-5")
    picker_mod.callback(chat)

    -- 1. Multi-select explorer + analyzer -> openai / gpt-5 / low
    local prompts_1 = {}
    vim.ui.select = function(items, opts, cb)
      table.insert(prompts_1, opts.prompt)
      if opts.prompt:find("Adapter") then
        cb("openai")
      elseif opts.prompt:find("Model") then
        cb({ id = "gpt-5" })
      elseif opts.prompt:find("Reasoning") then
        cb("low")
      end
    end
    captured_opts.actions.set_model(mock_picker, mock_picker._current)

    -- 2. Non-reasoning model (gpt-4o) skips reasoning prompt
    local prompts_2 = {}
    mock_picker._selected = {}
    mock_picker._current = { name = "sage" }
    vim.ui.select = function(items, opts, cb)
      table.insert(prompts_2, opts.prompt)
      if opts.prompt:find("Adapter") then
        cb("openai")
      elseif opts.prompt:find("Model") then
        cb({ id = "gpt-4o" })
      end
    end
    captured_opts.actions.set_model(mock_picker, mock_picker._current)

    -- 3. "(inherit from parent chat)" stores { inherit = true } and skips model & reasoning prompts
    local prompts_3 = {}
    mock_picker._current = { name = "reviewer" }
    vim.ui.select = function(items, opts, cb)
      table.insert(prompts_3, opts.prompt)
      cb(items[1]) -- first item is inherit sentinel
    end
    captured_opts.actions.set_model(mock_picker, mock_picker._current)

    return {
      explorer = chat_config.get_model_override(53, "explorer"),
      analyzer = chat_config.get_model_override(53, "analyzer"),
      sage = chat_config.get_model_override(53, "sage"),
      reviewer = chat_config.get_model_override(53, "reviewer"),
      prompts_1_len = #prompts_1,
      prompts_2_len = #prompts_2,
      prompts_3_len = #prompts_3,
      reopened = pick_count >= 4,
    }
  ]])

  expect.equality(facts.explorer, { adapter = "openai", model = "gpt-5", reasoning_effort = "low" })
  expect.equality(facts.analyzer, { adapter = "openai", model = "gpt-5", reasoning_effort = "low" })
  expect.equality(facts.sage, { adapter = "openai", model = "gpt-4o" })
  expect.equality(facts.reviewer, { inherit = true })
  expect.equality(facts.prompts_1_len, 3)
  expect.equality(facts.prompts_2_len, 2)
  expect.equality(facts.prompts_3_len, 1)
  expect.equality(facts.reopened, true)
end

T["picker"]["falls back to vim.ui.select menu when snacks is unavailable"] = function()
  local facts = child.lua([[
    local picker_mod = require("hive.tools.subagent.model_picker")
    local chat_config = require("hive.agents.chat_config")

    package.loaded["snacks"] = nil
    package.preload["snacks"] = function() error("not installed") end

    local chat = _G.make_chat(54, "gemini", "gemini-2.5-flash")

    -- Choose "Switch all agents to current chat model"
    local menu_actions = {}
    vim.ui.select = function(items, _opts, cb)
      local chosen = nil
      for _, item in ipairs(items) do
        table.insert(menu_actions, item.id)
        if item.id == "all_to_chat_model" then chosen = item end
      end
      if chosen then cb(chosen) end
    end
    picker_mod.callback(chat)
    local after_all = chat_config.get_model_override(54, "explorer")

    -- Choose "Reset all chat overrides"
    vim.ui.select = function(items, _opts, cb)
      for _, item in ipairs(items) do
        if item.id == "reset_chat" then
          cb(item)
          return
        end
      end
    end
    picker_mod.callback(chat)
    local after_reset = chat_config.get_model_override(54, "explorer")

    return {
      has_all_action = vim.tbl_contains(menu_actions, "all_to_chat_model"),
      has_reset_action = vim.tbl_contains(menu_actions, "reset_chat"),
      after_all = after_all,
      after_reset = after_reset,
    }
  ]])

  expect.equality(facts.has_all_action, true)
  expect.equality(facts.has_reset_action, true)
  expect.equality(facts.after_all, { adapter = "gemini", model = "gemini-2.5-flash" })
  expect.equality(facts.after_reset, nil)
end

T["picker"]["winbar displays agents N/M badge only when chat has restricted agents"] = function()
  local facts = child.lua([[
    local navigation = require("hive.agents.navigation")
    local chat_config = require("hive.agents.chat_config")
    local hierarchy = require("hive.agents.hierarchy")
    hierarchy.clear()

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.cmd("noautocmd buffer " .. bufnr)
    local winid = vim.api.nvim_get_current_win()
    hierarchy.create_session({ bufnr = bufnr, agent_name = "build", agent_type = "agent" })

    navigation.setup_winbar(bufnr, true)
    vim.wait(50, function() return vim.wo[winid].winbar ~= "" end)
    local unrestricted_wb = vim.wo[winid].winbar

    chat_config.set_allowed_agents(bufnr, { "explorer", "sage" })
    navigation.refresh_winbar(bufnr)
    vim.wait(50, function() return vim.wo[winid].winbar:find("agents:", 1, true) ~= nil end)
    local restricted_wb = vim.wo[winid].winbar

    return {
      unrestricted_has_badge = unrestricted_wb:find("agents:", 1, true) ~= nil,
      restricted_has_badge = restricted_wb:find("agents: 2/", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.unrestricted_has_badge, false)
  expect.equality(facts.restricted_has_badge, true)
end

T["picker"]["selecting an ACP adapter in _pick_model_spec does not crash on missing schema"] = function()
  local facts = child.lua([[
    local picker_mod = require("hive.tools.subagent.model_picker")

    package.loaded["codecompanion.adapters.ui"] = {
      get_adapters_list = function() return { "claude_code", "openai" } end,
      list_http_models = function(adapter)
        -- Mirrors real CC v20.4.0 adapters/ui.lua:79 which indexes adapter.schema.model.choices
        return adapter.schema.model.choices
      end,
    }
    package.loaded["codecompanion.adapters"] = {
      resolve = function(name)
        if name == "claude_code" then
          return { name = "claude_code", type = "acp" }
        end
        return { name = name, type = "http", schema = { model = { default = "gpt-5" } } }
      end,
    }

    vim.ui.select = function(_items, _opts, cb)
      cb("claude_code")
    end

    local chat = _G.make_chat(55, "claude_code", nil)
    local chosen = nil
    local ok, err = pcall(function()
      picker_mod._pick_model_spec(chat, { title = "explorer" }, function(spec)
        chosen = spec
      end)
    end)

    return { ok = ok, err = err, chosen = chosen }
  ]])

  expect.equality(facts.ok, true, facts.err)
  expect.equality(facts.chosen, { adapter = "claude_code" })
end

T["picker"]["subagent_model default omits gm and respects prefix; setup registers :HiveAgents"] = function()
  local facts = child.lua([[
    local hive_config = require("hive.config")
    hive_config.setup({})
    local default_modes = hive_config.keymap_modes("subagent_model")

    hive_config.setup({ agents = { keymap = { prefix = "[" } } })
    local prefixed_modes = hive_config.keymap_modes("subagent_model")

    -- Reset back to defaults and test :HiveAgents command
    hive_config.setup({})
    package.loaded["codecompanion.config"] = {
      interactions = { chat = { keymaps = {} } },
    }
    local chat = _G.make_chat(77, "openai", "gpt-5")
    local opened_chat = nil
    package.loaded["codecompanion"] = {
      buf_get_chat = function(b)
        if b == 77 then return chat end
        return nil
      end,
      last_chat = function()
        return chat
      end,
    }

    local picker_mod = require("hive.tools.subagent.model_picker")
    picker_mod.setup()
    local orig_open = picker_mod.open
    picker_mod.open = function(c)
      opened_chat = c
    end
    vim.cmd("HiveAgents")
    picker_mod.open = orig_open

    return {
      default_modes = default_modes,
      prefixed_modes = prefixed_modes,
      has_cmd = vim.api.nvim_get_commands({}).HiveAgents ~= nil,
      opened_bufnr = opened_chat and opened_chat.bufnr or nil,
    }
  ]])

  expect.equality(facts.default_modes, { n = "]m" })
  expect.equality(facts.prefixed_modes, { n = "[m" })
  expect.equality(facts.has_cmd, true)
  expect.equality(facts.opened_bufnr, 77)
end

T["picker"]["default model_picker keys avoid Alt collisions and support user config overrides and dynamic title"] = function()
  local facts = child.lua([[
    local hive_config = require("hive.config")
    local picker_mod = require("hive.tools.subagent.model_picker")

    local captured = nil
    package.loaded["snacks"] = {
      picker = {
        util = { align = function(s, w) return s .. string.rep(" ", math.max(0, w - #s)) end },
        pick = function(opts)
          captured = opts
          return { refresh = function() end, close = function() end }
        end,
      },
    }

    local chat = _G.make_chat(58, "openai", "gpt-5")

    -- 1. Defaults: no <M-m>/<M-p>/<M-a>/<M-x>/<M-r> collisions
    hive_config.setup({})
    picker_mod.open(chat)
    local def_list = captured.win.list.keys
    local def_input = captured.win.input.keys
    local def_title = captured.title

    -- 2. Custom user overrides: string shorthand, { list, input }, false disable, and raw win override
    hive_config.setup({
      agents = {
        picker = {
          model_picker = {
            keys = {
              set_model = "e",
              all_to_chat_model = { list = "c", input = "<C-p>" },
              reset_chat = false,
            },
            win = {
              list = { keys = { ["<M-p>"] = false } },
            },
          },
        },
      },
    })
    picker_mod.open(chat)
    local custom_list = captured.win.list.keys
    local custom_input = captured.win.input.keys
    local custom_title = captured.title

    return {
      def_has_alt_m_list = def_list["<M-m>"] ~= nil,
      def_has_alt_p_list = def_list["<M-p>"] ~= nil,
      def_has_alt_m_input = def_input["<M-m>"] ~= nil,
      def_has_alt_p_input = def_input["<M-p>"] ~= nil,
      def_has_m = def_list["m"] ~= nil,
      def_has_cr_input = def_input["<CR>"] ~= nil,
      def_title = def_title,
      custom_has_old_m = custom_list["m"] ~= nil,
      custom_has_e = custom_list["e"] and custom_list["e"][1] or nil,
      custom_has_c = custom_list["c"] and custom_list["c"][1] or nil,
      custom_has_cp_input = custom_input["<C-p>"] and custom_input["<C-p>"][1] or nil,
      custom_has_r = custom_list["r"] ~= nil,
      custom_raw_mp = custom_list["<M-p>"],
      custom_title = custom_title,
    }
  ]])

  expect.equality(facts.def_has_alt_m_list, false)
  expect.equality(facts.def_has_alt_p_list, false)
  expect.equality(facts.def_has_alt_m_input, false)
  expect.equality(facts.def_has_alt_p_input, false)
  expect.equality(facts.def_has_m, true)
  expect.equality(facts.def_has_cr_input, true)
  expect.equality(facts.def_title:find("m model", 1, true) ~= nil, true)
  expect.equality(facts.custom_has_old_m, false)
  expect.equality(facts.custom_has_e, "set_model")
  expect.equality(facts.custom_has_c, "all_to_chat_model")
  expect.equality(facts.custom_has_cp_input, "all_to_chat_model")
  expect.equality(facts.custom_has_r, false)
  expect.equality(facts.custom_raw_mp, false)
  expect.equality(facts.custom_title:find("e model", 1, true) ~= nil, true)
  expect.equality(facts.custom_title:find("c all→chat", 1, true) ~= nil, true)
  expect.equality(facts.custom_title:find("reset", 1, true), nil)
end

T["picker"]["approval_ui blueprint_review and skills_picker support configurable keys and dynamic titles"] = function()
  local facts = child.lua([[
    local hive_config = require("hive.config")
    local catalog = require("hive.builder.catalog")
    local blueprints = require("hive.builder.blueprints")
    local approval_ui = require("hive.builder.approval_ui")
    blueprints.clear_all()

    local picks = {}
    package.loaded["snacks"] = {
      picker = {
        util = { align = function(s, w) return s .. string.rep(" ", math.max(0, w - #s)) end },
        pick = function(opts)
          local mp = {
            selected = function() return {} end,
            current = function() return nil end,
            refresh = function() end,
            close = function() end,
          }
          table.insert(picks, { opts = opts, picker = mp })
          return mp
        end,
      },
    }

    local chat_buf = vim.api.nvim_create_buf(false, true)
    local chat = _G.make_chat(chat_buf, "openai", "gpt-5")
    chat.tools = {
      refresh = function(self)
        self.tools_config = {
          read_file = { description = "Read a file" },
          load_skill_file = { description = "Load skill file", visible = false },
        }
        return self
      end,
    }
    local snap = catalog.build_snapshot(chat)
    snap.skills = { { name = "tdd", description = "Test driven dev" } }
    local ok_enq, enq_err = blueprints.enqueue_batch(chat, {
      {
        name = "pg_dev",
        role = "DB Dev",
        description = "Builds migrations",
        base_preset = "implementer",
        tools = { "read_file" },
        skills = {},
        system_prompt = "Write migrations.",
      },
    }, snap)
    assert(ok_enq, "enqueue_batch failed: " .. tostring(enq_err))

    hive_config.setup({
      agents = {
        picker = {
          blueprint_review = {
            keys = {
              approve = { list = "y", input = "<C-y>" },
              reject = false,
            },
          },
          skills_picker = {
            keys = {
              toggle_skill = "t",
            },
          },
        },
      },
    })

    approval_ui.open(chat)
    local bp = picks[#picks]
    bp.opts.actions.toggle_skills(bp.picker)
    local sk = picks[#picks]

    return {
      bp_list_y = bp.opts.win.list.keys["y"] and bp.opts.win.list.keys["y"][1] or nil,
      bp_list_a = bp.opts.win.list.keys["a"] ~= nil,
      bp_list_x = bp.opts.win.list.keys["x"] ~= nil,
      bp_input_alt_a = bp.opts.win.input.keys["<M-a>"] ~= nil,
      bp_input_cy = bp.opts.win.input.keys["<C-y>"] and bp.opts.win.input.keys["<C-y>"][1] or nil,
      bp_title = bp.opts.title,
      sk_list_t = sk.opts.win.list.keys["t"] and sk.opts.win.list.keys["t"][1] or nil,
      sk_list_space = sk.opts.win.list.keys["<Space>"] ~= nil,
      sk_title = sk.opts.title,
    }
  ]])

  expect.equality(facts.bp_list_y, "approve")
  expect.equality(facts.bp_list_a, false)
  expect.equality(facts.bp_list_x, false)
  expect.equality(facts.bp_input_alt_a, false)
  expect.equality(facts.bp_input_cy, "approve")
  expect.equality(facts.bp_title:find("y approve", 1, true) ~= nil, true)
  expect.equality(facts.bp_title:find("reject", 1, true), nil)
  expect.equality(facts.sk_list_t, "toggle_skill")
  expect.equality(facts.sk_list_space, false)
  expect.equality(facts.sk_title:find("t toggle", 1, true) ~= nil, true)
end

T["picker"]["keymap_help reflects configured picker keymaps"] = function()
  local facts = child.lua([[
    local hive_config = require("hive.config")
    hive_config.setup({
      agents = {
        picker = {
          model_picker = {
            keys = {
              set_model = "e",
              reset_chat = false,
            },
          },
        },
      },
    })

    local cc_cfg = require("codecompanion.config")
    cc_cfg.interactions = cc_cfg.interactions or {}
    cc_cfg.interactions.shared = { editor_context = { opts = {} } }
    cc_cfg.interactions.chat = cc_cfg.interactions.chat or {}
    cc_cfg.interactions.chat.keymaps = cc_cfg.interactions.chat.keymaps or {}
    cc_cfg.interactions.chat.keymaps.subagent_model = {
      modes = { n = "]m" },
      description = "[Agent] Configure subagents & models",
    }

    local help = require("hive.keymap_help")
    help.open()
    local lines = nil
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "codecompanion-keymap-help" then
        lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
      end
    end
    help.close()
    local joined = table.concat(lines or {}, "\n")
    return {
      has_picker_group = joined:find("Picker: Agents", 1, true) ~= nil,
      has_custom_e = joined:find("list:e", 1, true) ~= nil,
      has_disabled_reset = joined:find("Reset all overrides", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.has_picker_group, true)
  expect.equality(facts.has_custom_e, true)
  expect.equality(facts.has_disabled_reset, false)
end

return T
