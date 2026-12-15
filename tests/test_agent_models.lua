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
        }

        local config = require("hive.config")
        config.setup({
          agents = {
            small_model = nil,
            big_model = nil,
            confirm_expensive_models = {},
          },
        })

        _G.make_parent = function(bufnr, adapter_name, model_name, settings)
          return {
            bufnr = bufnr or 10,
            settings = settings,
            adapter = {
              name = adapter_name or "copilot",
              type = "http",
              schema = {
                model = { default = model_name or "claude-sonnet-4" },
              },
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

T["models"] = new_set()

T["models"]["resolve_agent_model follows priority: override > agent > legacy > parent"] = function()
  local facts = child.lua([[
    local models = require("hive.tools.subagent.models")
    local registry = require("hive.agents.registry")
    local chat_config = require("hive.agents.chat_config")

    registry.register("custom_worker", {
      type = "subagent",
      name = "custom_worker",
      description = "Worker",
      adapter = "openrouter",
      model = "anthropic/claude-sonnet-4",
      reasoning_effort = "high",
      tools = { "read_file" },
      permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
    })

    local parent = _G.make_parent(10, "copilot", "gpt-5")
    vim.g.HIVE_SMALL_MODEL = "openai/gpt-4o-mini"

    -- 1. Agent beats legacy & parent (preserves multi-slash model ID verbatim)
    local from_agent = models.resolve_agent_model("custom_worker", parent, "small")

    -- 2. Chat override beats agent
    chat_config.set_agent_model(10, "custom_worker", {
      adapter = "gemini",
      model = "gemini-2.5-flash",
      reasoning_effort = "low",
    })
    local from_override = models.resolve_agent_model("custom_worker", parent, "small")

    -- 3. { inherit = true } skips agent and legacy, inherits parent
    chat_config.set_agent_model(10, "custom_worker", { inherit = true })
    local from_inherit = models.resolve_agent_model("custom_worker", parent, "small")

    -- 4. Agent without own model falls back to legacy
    local from_legacy = models.resolve_agent_model("explorer", parent, "small")

    -- 5. Without legacy, falls back to parent
    vim.g.HIVE_SMALL_MODEL = nil
    local from_parent = models.resolve_agent_model("explorer", parent, "small")

    return {
      from_agent = from_agent,
      from_override = from_override,
      from_inherit = from_inherit,
      from_legacy = from_legacy,
      from_parent = from_parent,
    }
  ]])

  expect.equality(facts.from_agent, {
    adapter = "openrouter",
    model = "anthropic/claude-sonnet-4",
    reasoning_effort = "high",
    source = "agent",
  })
  expect.equality(facts.from_override, {
    adapter = "gemini",
    model = "gemini-2.5-flash",
    reasoning_effort = "low",
    source = "override",
  })
  expect.equality(facts.from_inherit, {
    adapter = "copilot",
    model = "gpt-5",
    source = "override",
  })
  expect.equality(facts.from_legacy, {
    adapter = "openai",
    model = "gpt-4o-mini",
    source = "legacy",
  })
  expect.equality(facts.from_parent, {
    adapter = "copilot",
    model = "gpt-5",
    source = "parent",
  })
end

T["models"]["resolve_agent_model handles partial overrides cleanly"] = function()
  local facts = child.lua([[
    local models = require("hive.tools.subagent.models")
    local registry = require("hive.agents.registry")
    local parent = _G.make_parent(20, "openai", "gpt-5")

    registry.register("model_only", {
      type = "subagent",
      name = "model_only",
      description = "Model only",
      model = "gpt-5-mini",
      tools = {},
      permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
    })
    registry.register("adapter_only", {
      type = "subagent",
      name = "adapter_only",
      description = "Adapter only",
      adapter = "gemini",
      tools = {},
      permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
    })
    registry.register("effort_only", {
      type = "subagent",
      name = "effort_only",
      description = "Effort only",
      reasoning_effort = "low",
      tools = {},
      permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
    })

    return {
      model_only = models.resolve_agent_model("model_only", parent),
      adapter_only = models.resolve_agent_model("adapter_only", parent),
      effort_only = models.resolve_agent_model("effort_only", parent),
    }
  ]])

  expect.equality(facts.model_only, { adapter = "openai", model = "gpt-5-mini", source = "agent" })
  expect.equality(facts.adapter_only, { adapter = "gemini", source = "agent" })
  expect.equality(facts.effort_only, {
    adapter = "openai",
    model = "gpt-5",
    reasoning_effort = "low",
    source = "agent",
  })
end

T["models"]["apply_reasoning_effort maps across adapter schemas and ignores unsupported models"] = function()
  local facts = child.lua([[
    local models = require("hive.tools.subagent.models")

    local function make_chat(adapter)
      local c = { adapter = adapter, applied = nil }
      function c:apply_settings(s)
        self.applied = s
        self.settings = s
      end
      return c
    end

    -- OpenAI / OpenRouter: ["reasoning.effort"]
    local openai_chat = make_chat({
      name = "openai",
      type = "http",
      schema = {
        model = { default = "gpt-5" },
        ["reasoning.effort"] = {
          default = "medium",
          enabled = function() return true end,
          choices = { "xhigh", "high", "medium", "low", "none" },
        },
      },
    })
    local openai_ok = models.apply_reasoning_effort(openai_chat, "low")

    -- DeepSeek: reasoning_effort with narrow choices { "high", "max" }
    local deepseek_adapter = {
      name = "deepseek",
      type = "http",
      schema = {
        model = { default = "deepseek-v4" },
        reasoning_effort = {
          default = "max",
          choices = { "high", "max" },
        },
      },
    }
    local ds_valid_chat = make_chat(deepseek_adapter)
    local ds_valid_ok = models.apply_reasoning_effort(ds_valid_chat, "high")

    local ds_invalid_chat = make_chat(deepseek_adapter)
    local ds_invalid_ok = models.apply_reasoning_effort(ds_invalid_chat, "low")

    -- Gemini: thinking_level
    local gemini_chat = make_chat({
      name = "gemini",
      type = "http",
      schema = {
        model = { default = "gemini-2.5-pro" },
        thinking_level = {
          default = "high",
          enabled = function() return true end,
          choices = { "high", "medium", "low", "none" },
        },
      },
    })
    local gemini_ok = models.apply_reasoning_effort(gemini_chat, "medium")

    -- Non-reasoning model (enabled returns false)
    local non_reason_chat = make_chat({
      name = "openai",
      type = "http",
      schema = {
        model = { default = "gpt-4o" },
        ["reasoning.effort"] = {
          default = "medium",
          enabled = function() return false end,
          choices = { "high", "medium", "low" },
        },
      },
    })
    local non_reason_ok = models.apply_reasoning_effort(non_reason_chat, "high")

    -- Anthropic (no reasoning_effort schema key)
    local anthropic_chat = make_chat({
      name = "anthropic",
      type = "http",
      schema = {
        model = { default = "claude-sonnet-4" },
        extended_thinking = { default = true },
      },
    })
    local anthropic_ok = models.apply_reasoning_effort(anthropic_chat, "high")

    -- ACP adapter
    local acp_chat = make_chat({ name = "claude_code", type = "acp", schema = {} })
    local acp_ok = models.apply_reasoning_effort(acp_chat, "high")

    return {
      openai_ok = openai_ok,
      openai_effort = openai_chat.applied and openai_chat.applied["reasoning.effort"],
      ds_valid_ok = ds_valid_ok,
      ds_valid_effort = ds_valid_chat.applied and ds_valid_chat.applied.reasoning_effort,
      ds_invalid_ok = ds_invalid_ok,
      ds_invalid_applied = ds_invalid_chat.applied,
      gemini_ok = gemini_ok,
      gemini_level = gemini_chat.applied and gemini_chat.applied.thinking_level,
      non_reason_ok = non_reason_ok,
      non_reason_applied = non_reason_chat.applied,
      anthropic_ok = anthropic_ok,
      acp_ok = acp_ok,
    }
  ]])

  expect.equality(facts.openai_ok, true)
  expect.equality(facts.openai_effort, "low")
  expect.equality(facts.ds_valid_ok, true)
  expect.equality(facts.ds_valid_effort, "high")
  expect.equality(facts.ds_invalid_ok, false)
  expect.equality(facts.ds_invalid_applied, nil)
  expect.equality(facts.gemini_ok, true)
  expect.equality(facts.gemini_level, "medium")
  expect.equality(facts.non_reason_ok, false)
  expect.equality(facts.non_reason_applied, nil)
  expect.equality(facts.anthropic_ok, false)
  expect.equality(facts.acp_ok, false)
end

T["models"]["get_reasoning_choices and get_chat_model_spec work across adapters"] = function()
  local facts = child.lua([[
    local models = require("hive.tools.subagent.models")

    package.loaded["codecompanion.adapters"] = {
      resolve = function(name, opts)
        if name == "openai" then
          return {
            name = "openai",
            type = "http",
            schema = {
              model = { default = opts and opts.model or "gpt-5" },
              ["reasoning.effort"] = {
                enabled = function(self) return self.schema.model.default == "gpt-5" end,
                choices = { "high", "medium", "low" },
              },
            },
          }
        end
        return { name = name, type = "http", schema = { model = { default = "plain" } } }
      end,
    }

    local enabled_choices = models.get_reasoning_choices("openai", "gpt-5")
    local disabled_choices = models.get_reasoning_choices("openai", "gpt-4o")
    local unsupported_choices = models.get_reasoning_choices("anthropic", "claude-sonnet-4")

    local chat = _G.make_parent(30, "openai", "gpt-5", {
      model = "gpt-5",
      ["reasoning.effort"] = "high",
    })
    local spec = models.get_chat_model_spec(chat)

    return {
      enabled_choices = enabled_choices,
      disabled_choices = disabled_choices,
      unsupported_choices = unsupported_choices,
      spec = spec,
    }
  ]])

  expect.equality(facts.enabled_choices, { "high", "medium", "low" })
  expect.equality(facts.disabled_choices, nil)
  expect.equality(facts.unsupported_choices, nil)
  expect.equality(facts.spec, {
    adapter = "openai",
    model = "gpt-5",
    reasoning_effort = "high",
  })
end

T["models"]["lifecycle.create_child_chat passes agent adapter/model and applies reasoning_effort"] = function()
  local facts = child.lua([[
    local lifecycle = require("hive.tools.subagent.lifecycle")
    local registry = require("hive.agents.registry")

    registry.register("reasoner", {
      type = "subagent",
      name = "reasoner",
      description = "Reasoning subagent",
      adapter = "openai",
      model = "gpt-5",
      reasoning_effort = "high",
      tools = { "read_file" },
      permissions = { can_spawn_subagents = false, can_edit_files = false, can_run_commands = false },
    })

    local captured_opts = nil
    local created_child = nil
    package.loaded["codecompanion"] = {
      chat = function(opts)
        captured_opts = vim.deepcopy(opts)
        created_child = {
          bufnr = 99,
          adapter = {
            name = opts.params.adapter,
            type = "http",
            schema = {
              model = { default = opts.params.model },
              ["reasoning.effort"] = {
                default = "medium",
                enabled = function() return true end,
                choices = { "xhigh", "high", "medium", "low", "none" },
              },
            },
          },
          applied_settings = nil,
        }
        function created_child:apply_settings(s)
          self.applied_settings = s
          self.settings = s
        end
        return created_child
      end,
    }

    local parent = _G.make_parent(40, "copilot", "claude-sonnet-4")
    lifecycle.create_child_chat({
      parent_chat = parent,
      agent_name = "reasoner",
      model_type = "small",
    })

    return {
      params = captured_opts and captured_opts.params,
      applied_effort = created_child and created_child.applied_settings and created_child.applied_settings["reasoning.effort"],
    }
  ]])

  expect.equality(facts.params, { adapter = "openai", model = "gpt-5" })
  expect.equality(facts.applied_effort, "high")
end

T["models"]["apply_reasoning_effort syncs rendered show_settings YAML frontmatter in child chat buffer"] = function()
  local facts = child.lua([[
    local models = require("hive.tools.subagent.models")

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
      "---",
      "model: gpt-5",
      "reasoning.effort: medium",
      "---",
      "",
      "## Me",
    })

    local chat = {
      bufnr = bufnr,
      ui = { settings = { model = "gpt-5", ["reasoning.effort"] = "medium" } },
      adapter = {
        name = "openai",
        type = "http",
        schema = {
          model = { default = "gpt-5" },
          ["reasoning.effort"] = {
            default = "medium",
            enabled = function() return true end,
            choices = { "xhigh", "high", "medium", "low", "none" },
          },
        },
      },
      settings = { model = "gpt-5", ["reasoning.effort"] = "medium" },
    }
    function chat:apply_settings(s)
      self.settings = s
    end

    local applied = models.apply_reasoning_effort(chat, "low")
    local buf_lines = vim.api.nvim_buf_get_lines(bufnr, 0, 5, false)
    vim.api.nvim_buf_delete(bufnr, { force = true })

    return {
      applied = applied,
      chat_effort = chat.settings["reasoning.effort"],
      ui_effort = chat.ui.settings["reasoning.effort"],
      yaml_line = buf_lines[3],
    }
  ]])

  expect.equality(facts.applied, true)
  expect.equality(facts.chat_effort, "low")
  expect.equality(facts.ui_effort, "low")
  expect.equality(facts.yaml_line, "reasoning.effort: low")
end

T["models"]["lifecycle.create_child_chat model_spec_override beats gm override and applies reasoning_effort"] = function()
  local facts = child.lua([[
    local lifecycle = require("hive.tools.subagent.lifecycle")
    local chat_config = require("hive.agents.chat_config")

    local captured = {}
    local children = {}
    package.loaded["codecompanion"] = {
      chat = function(opts)
        table.insert(captured, vim.deepcopy(opts))
        local schema = { model = { default = opts.params.model } }
        if opts.params.adapter == "gemini" then
          schema.thinking_level = {
            default = "low",
            enabled = function() return true end,
            choices = { "high", "medium", "low", "none" },
          }
        else
          schema["reasoning.effort"] = {
            default = "low",
            enabled = function() return true end,
            choices = { "high", "medium", "low" },
          }
        end
        local c = {
          bufnr = 100 + #captured,
          adapter = { name = opts.params.adapter, type = "http", schema = schema },
          applied_settings = nil,
        }
        function c:apply_settings(s)
          self.applied_settings = s
          self.settings = s
        end
        table.insert(children, c)
        return c
      end,
    }

    local parent = _G.make_parent(41, "copilot", "claude-sonnet-4")
    chat_config.set_agent_model(41, "implementer", {
      adapter = "openai",
      model = "gpt-5",
      reasoning_effort = "low",
    })

    -- 1. Full override beats per-chat gm override
    lifecycle.create_child_chat({
      parent_chat = parent,
      agent_name = "implementer",
      model_spec_override = {
        adapter = "gemini",
        model = "gemini-2.5-pro",
        reasoning_effort = "high",
      },
    })

    -- 2. { inherit = true } override beats gm override and uses parent
    lifecycle.create_child_chat({
      parent_chat = parent,
      agent_name = "implementer",
      model_spec_override = { inherit = true },
    })

    -- 3. Partial model-only override uses parent adapter
    lifecycle.create_child_chat({
      parent_chat = parent,
      agent_name = "implementer",
      model_spec_override = { model = "claude-haiku-4", reasoning_effort = "medium" },
    })

    return {
      params_1 = captured[1] and captured[1].params,
      effort_1 = children[1] and children[1].applied_settings and children[1].applied_settings.thinking_level,
      params_2 = captured[2] and captured[2].params,
      params_3 = captured[3] and captured[3].params,
      effort_3 = children[3] and children[3].applied_settings and children[3].applied_settings["reasoning.effort"],
    }
  ]])

  expect.equality(facts.params_1, { adapter = "gemini", model = "gemini-2.5-pro" })
  expect.equality(facts.effort_1, "high")
  expect.equality(facts.params_2, { adapter = "copilot", model = "claude-sonnet-4" })
  expect.equality(facts.params_3, { adapter = "copilot", model = "claude-haiku-4" })
  expect.equality(facts.effort_3, "medium")
end

return T
