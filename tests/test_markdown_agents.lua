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

        local function tool(description)
          return {
            schema = { ["function"] = { description = description } },
          }
        end

        -- Minimal YAML decoder (self-contained, no codecompanion dependency).
        local function coerce(s)
          s = tostring(s):gsub("^%s+", ""):gsub("%s+$", "")
          if s == "[]" then return {} end
          if s:sub(1, 1) == "[" and s:sub(-1) == "]" then
            local inner = s:sub(2, -2)
            local items = {}
            for part in vim.gsplit(inner, ",", { plain = true }) do
              local item = coerce(part)
              if item ~= nil then table.insert(items, item) end
            end
            return items
          end
          if (s:sub(1, 1) == '"' and s:sub(-1) == '"') or (s:sub(1, 1) == "'" and s:sub(-1) == "'") then
            return s:sub(2, -2)
          end
          if s == "true" then return true end
          if s == "false" then return false end
          if s == "nil" or s == "" then return nil end
          local n = tonumber(s)
          if n then return n end
          return s
        end
        local function yaml_decode(src)
          local lines = {}
          for raw in vim.gsplit(src, "\n") do
            if not raw:match("^%s*$") then table.insert(lines, raw) end
          end
          local function indent_of(s) return #s:match("^( *)") end
          local pos = 1
          local function parse(indent)
            local result
            local first = lines[pos]
            local is_list = first ~= nil and (first:match("^%s*%- ") or first:match("^%s*%-")) ~= nil
            if is_list then
              result = {}
              while pos <= #lines and indent_of(lines[pos]) == indent and lines[pos]:match("^%s*%-") do
                local val = lines[pos]:match("^%s*%- *(.*)$")
                table.insert(result, coerce(val or ""))
                pos = pos + 1
              end
            else
              result = {}
              while pos <= #lines and indent_of(lines[pos]) == indent and not lines[pos]:match("^%s*%-") do
                local key, rest = lines[pos]:match("^%s*([^:]+):%s*(.*)$")
                if not key then pos = pos + 1 break end
                key = key:gsub("%s+$", "")
                rest = rest or ""
                if rest ~= "" then
                  result[key] = coerce(rest)
                  pos = pos + 1
                else
                  local nxt = lines[pos + 1]
                  if nxt and indent_of(nxt) > indent then
                    pos = pos + 1 -- advance past the bare `key:` line
                    result[key] = (parse(indent_of(nxt)))
                  else
                    result[key] = nil
                    pos = pos + 1
                  end
                end
              end
            end
            return result
          end
          local top = lines[1] and indent_of(lines[1]) or 0
          return parse(top)
        end

        package.loaded["codecompanion.utils.yaml"] = { decode = yaml_decode }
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
                -- Individual tool configs so the inherit path can resolve them.
                read_file = { callback = function() return {} end, description = "read" },
                grep_search = { callback = function() return {} end, description = "grep" },
                file_search = { callback = function() return {} end, description = "find" },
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
          get_todowrite = function() return tool("Write todos") end,
          get_todoread = function() return tool("Read todos") end,
        }
        package.loaded["hive.tools.list_directory"] = tool("List directory tool")
        package.loaded["hive.tools.consult"] = tool("Consult tool")
        package.loaded["hive.tools.subagent.model_picker"] = { setup = function() end }
        package.loaded["hive.confirm"] = function(opts)
          opts.on_choice(1, "Approve")
        end
        package.loaded["hive.agent_manager"] = { toggle = function() end }
        package.loaded["hive.agents.navigation"] = {
          setup = function() end,
          setup_winbar = function() end,
          flash_model_info = function() end,
          refresh_winbar = function() end,
        }
        package.loaded["hive.agents.prompts"] = {
          get = function(agent_name)
            return string.format("PROMPT:%s", agent_name)
          end,
        }

        _G._chat_by_buf = {}
        _G.new_chat = function(bufnr, model_name)
          local chat = {
            bufnr = bufnr,
            adapter = {
              name = "test_adapter",
              formatted_name = "test_adapter",
              schema = { model = { default = model_name or "model-a" } },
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
            context = { clear_rendered = function() end, render = function() end },
          }

          function chat:remove_tagged_message(tag)
            self.messages = vim.iter(self.messages):filter(function(msg)
              return not (msg._meta and msg._meta.tag == tag)
            end):totable()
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
            self:add_message(
              { role = "system", content = "restored system prompt" },
              { visible = false, _meta = { tag = "system_prompt_from_config", index = 1 } }
            )
          end

          chat.tool_registry = { in_use = {}, schemas = {}, groups = {} }

          -- Faithful to core v20 ToolRegistry:add_single_tool: `opts.config` is
          -- the SINGLE tool's config; a missing config is dropped. (Was a no-op
          -- stub; the A4 fix routes individual tools through add_single_tool,
          -- so the stub no longer marked tools in_use for the inherit path.)
          function chat.tool_registry:add_single_tool(tool_name, opts)
            local tool_cfg = opts and opts.config
            if not tool_cfg then return nil end
            self.in_use[tool_name] = true
            self.schemas["<tool>" .. tool_name .. "</tool>"] = { name = tool_name }
            return true
          end

          function chat.tool_registry:add_group(group_name, opts)
            local tools_config = opts and opts.config or {}
            local group_config = tools_config.groups and tools_config.groups[group_name]
            if not group_config then return nil end
            self.groups[group_name] = vim.deepcopy(group_config.tools or {})
            for _, tool_name in ipairs(group_config.tools or {}) do
              self.in_use[tool_name] = true
            end
            return self
          end

          function chat.tool_registry:remove_group(group_name)
            local tools = self.groups[group_name]
            if not tools then return end
            for _, tool_name in ipairs(tools) do self.in_use[tool_name] = nil end
            self.groups[group_name] = nil
          end

          function chat.tool_registry:add(tool_name)
            self.in_use[tool_name] = true
            self.schemas["<tool>" .. tool_name .. "</tool>"] = { name = tool_name }
          end

          function chat.tool_registry:add_tool_system_prompt() end

          _G._chat_by_buf[bufnr] = chat
          return chat
        end

        -- Write a markdown file into dir.
        _G.write_md = function(dir, fname, content)
          vim.fn.mkdir(dir, "p")
          vim.fn.writefile(vim.split(content, "\n", { plain = true }), dir .. "/" .. fname)
        end

        -- Create a temp dir from { filename = content }, run agents.setup with it.
        _G.setup_with = function(dir_files, setup_opts)
          local dir = vim.fn.tempname() .. "_hive_agents"
          pcall(vim.fn.delete, dir, "rf")
          for fname, content in pairs(dir_files) do
            if not fname:match("%.md$") then fname = fname .. ".md" end
            _G.write_md(dir, fname, content)
          end
          local opts = vim.tbl_extend("force", {
            load_default_agents = false,
            load_cwd_agents = false,
            keymap = {},
          }, setup_opts or {})
          opts.load_from_dir = dir
          local agents = require("hive.agents")
          agents.setup(opts)
          return {
            agents = agents,
            registry = require("hive.agents.registry"),
            task = require("hive.tools.task"),
            dir = dir,
          }
        end

        -- Markdown fixtures.
        _G.MD_EXPLORER = table.concat({
          "---",
          "name: md_explorer",
          "type: subagent",
          "description: Custom markdown subagent",
          "tools:",
          "  - read_file",
          "  - grep_search",
          "permissions:",
          "  can_spawn_subagents: false",
          "  can_edit_files: false",
          "  can_run_commands: false",
          "opts:",
          "  include_default_system_prompt: false",
          "  include_tools_system_prompt: true",
          "  hidden: true",
          "  auto_submit_errors: true",
          "  auto_submit_success: true",
          "---",
          "You are a custom markdown subagent for testing.",
        }, "\n")

        _G.MD_INHERIT = table.concat({
          "---",
          "name: md_inherit",
          "type: subagent",
          "description: Inherit parent tools",
          "tools: inherit",
          "permissions:",
          "  can_spawn_subagents: false",
          "  can_edit_files: true",
          "  can_run_commands: true",
          "opts:",
          "  include_default_system_prompt: false",
          "  include_tools_system_prompt: true",
          "  hidden: true",
          "---",
          "You are a markdown subagent that inherits the parent tools.",
        }, "\n")

        -- Force real modules to load (no mocks for these).
        package.loaded["hive.agents"] = nil
        package.loaded["hive.agents.registry"] = nil
        package.loaded["hive.agents.hierarchy"] = nil
        package.loaded["hive.agents.markdown"] = nil
        package.loaded["hive.tools.task"] = nil
        package.loaded["hive.tools.consult"] = nil
        package.loaded["hive.plan"] = nil
        package.loaded["hive.tools.plan"] = nil
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["markdown"] = new_set()

T["markdown"]["registry syncs markdown subagents into task subagent names"] = function()
  local facts = child.lua([[
    local h = _G.setup_with({ explorer = _G.MD_EXPLORER })
    local agent = h.registry.get("md_explorer")
    local names = h.registry.get_task_subagent_names()
    local contains = false
    for _, n in ipairs(names) do
      if n == "md_explorer" then contains = true break end
    end
    return {
      in_registry = agent ~= nil,
      agent_type = agent and agent.type or "",
      agent_desc = agent and agent.description or "",
      in_task_names = contains,
      agents_module_has = h.agents.get("md_explorer") ~= nil,
    }
  ]])

  expect.equality(facts.in_registry, true)
  expect.equality(facts.agent_type, "subagent")
  expect.equality(facts.agent_desc, "Custom markdown subagent")
  expect.equality(facts.in_task_names, true)
  expect.equality(facts.agents_module_has, true)
end

T["markdown"]["task schema enum dynamically includes markdown subagents"] = function()
  local facts = child.lua([[
    local h = _G.setup_with({ explorer = _G.MD_EXPLORER })
    local expected = h.registry.get_task_subagent_names()
    local actual = h.task.schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum
    table.sort(expected)
    table.sort(actual)
    local contains = false
    for _, n in ipairs(actual) do
      if n == "md_explorer" then contains = true break end
    end
    return { aligned = vim.deep_equal(expected, actual), contains = contains }
  ]])

  expect.equality(facts.aligned, true)
  expect.equality(facts.contains, true)
end

T["markdown"]["task schema roster lists markdown subagents"] = function()
  local facts = child.lua([[
    local h = _G.setup_with({ explorer = _G.MD_EXPLORER })
    local desc = h.task.schema["function"].description
    return {
      has_name = desc:find("md_explorer", 1, true) ~= nil,
      has_desc = desc:find("Custom markdown subagent", 1, true) ~= nil,
    }
  ]])

  expect.equality(facts.has_name, true)
  expect.equality(facts.has_desc, true)
end

T["markdown"]["tools inherit resolves to the parent active toolset"] = function()
  local facts = child.lua([[
    _G.setup_with({ inherit = _G.MD_INHERIT })

    local parent = _G.new_chat(301, "model-a")
    parent.tool_registry.in_use = { read_file = true, grep_search = true }

    local chat = _G.new_chat(302, "model-a")
    local agents = require("hive.agents")
    local ok = agents.activate("md_inherit", chat, { parent_chat = parent, silent = true })

    return {
      ok = ok,
      has_read = chat.tool_registry.in_use.read_file == true,
      has_grep = chat.tool_registry.in_use.grep_search == true,
    }
  ]])

  expect.equality(facts.ok, true)
  expect.equality(facts.has_read, true)
  expect.equality(facts.has_grep, true)
end

T["markdown"]["definitions are applied after markdown and win"] = function()
  local facts = child.lua([[
    local h = _G.setup_with(
      { explorer = _G.MD_EXPLORER },
      { definitions = { md_explorer = { description = "Overridden by definitions" } } }
    )
    return {
      agents_desc = h.agents.get("md_explorer").description,
      registry_desc = h.registry.get("md_explorer").description,
    }
  ]])

  expect.equality(facts.agents_desc, "Overridden by definitions")
  expect.equality(facts.registry_desc, "Overridden by definitions")
end

T["markdown"]["inherit agents do not create a bogus tool group"] = function()
  local facts = child.lua([[
    _G.setup_with({ inherit = _G.MD_INHERIT, explorer = _G.MD_EXPLORER })
    local cc = require("codecompanion.config")
    local groups = cc.interactions.chat.tools.groups
    return {
      inherit_group = groups["agent_md_inherit"] ~= nil,
      static_group = groups["agent_md_explorer"] ~= nil,
    }
  ]])

  expect.equality(facts.inherit_group, false)
  expect.equality(facts.static_group, true)
end

T["markdown"]["frontmatter parses adapter, model, reasoning_effort, normalized subagents, and source_path"] = function()
  local facts = child.lua([[
    local md_worker = table.concat({
      "---",
      "name: generic",
      "type: subagent",
      "description: Worker with explicit model and allowlist",
      "adapter: openrouter",
      "model: anthropic/claude-sonnet-4",
      "reasoning_effort: high",
      "subagents:",
      '  - " Explorer "',
      "  - Analyzer",
      "tools:",
      "  - read_file",
      "  - task",
      "---",
      "",
      "You are generic.",
    }, "\n")

    local h = _G.setup_with({ generic = md_worker })
    local agent = h.agents.get("generic")
    return {
      adapter = agent.adapter,
      model = agent.model,
      reasoning_effort = agent.reasoning_effort,
      subagents = agent.subagents,
      source_path = agent.source_path,
      expected_path = vim.fs.joinpath(h.dir, "generic.md"),
    }
  ]])

  expect.equality(facts.adapter, "openrouter")
  expect.equality(facts.model, "anthropic/claude-sonnet-4")
  expect.equality(facts.reasoning_effort, "high")
  expect.equality(facts.subagents, { "explorer", "analyzer" })
  expect.equality(facts.source_path, facts.expected_path)
end

T["markdown"]["frontmatter distinguishes empty subagents list from omitted subagents"] = function()
  local facts = child.lua([[
    local md_empty = table.concat({
      "---",
      "name: isolated",
      "type: subagent",
      "description: Cannot spawn subagents",
      "subagents: []",
      "---",
      "",
      "Isolated.",
    }, "\n")

    local md_bare = table.concat({
      "---",
      "name: bare_subagents",
      "type: subagent",
      "description: Bare subagents key with no value",
      "subagents:",
      "---",
      "",
      "Bare.",
    }, "\n")

    -- Simulate real CodeCompanion yaml.lua behavior where a bare key with no value decodes as {}
    local orig_decode = package.loaded["codecompanion.utils.yaml"].decode
    package.loaded["codecompanion.utils.yaml"].decode = function(src)
      local res = orig_decode(src)
      if src:find("bare_subagents", 1, true) then res.subagents = {} end
      return res
    end

    local h = _G.setup_with({ isolated = md_empty, bare = md_bare, explorer = _G.MD_EXPLORER })
    local isolated = h.agents.get("isolated")
    local bare = h.agents.get("bare_subagents")
    local unrestricted = h.agents.get("md_explorer")
    return {
      isolated_is_table = type(isolated.subagents) == "table",
      isolated_len = isolated.subagents and #isolated.subagents or -1,
      bare_is_nil = bare.subagents == nil,
      unrestricted_is_nil = unrestricted.subagents == nil,
    }
  ]])

  expect.equality(facts.isolated_is_table, true)
  expect.equality(facts.isolated_len, 0)
  expect.equality(facts.bare_is_nil, true)
  expect.equality(facts.unrestricted_is_nil, true)
end

T["markdown"]["definitions override adapter, model, reasoning_effort, and subagents"] = function()
  local facts = child.lua([[
    local h = _G.setup_with({ explorer = _G.MD_EXPLORER }, {
      definitions = {
        md_explorer = {
          adapter = "openai",
          model = "gpt-5-mini",
          reasoning_effort = "low",
          subagents = { "analyzer" },
        },
      },
    })
    local agent = h.registry.get("md_explorer")
    return {
      adapter = agent.adapter,
      model = agent.model,
      reasoning_effort = agent.reasoning_effort,
      subagents = agent.subagents,
    }
  ]])

  expect.equality(facts.adapter, "openai")
  expect.equality(facts.model, "gpt-5-mini")
  expect.equality(facts.reasoning_effort, "low")
  expect.equality(facts.subagents, { "analyzer" })
end

T["markdown"]["registry.subagent_roster filters by allowed_names when provided"] = function()
  local facts = child.lua([[
    local h = _G.setup_with({ explorer = _G.MD_EXPLORER })
    local only_explorer = h.registry.subagent_roster({ advisor = false, swarm = false, team = false }, { "explorer" })
    local empty_roster = h.registry.subagent_roster({ advisor = false, swarm = false, team = false }, {})
    return {
      has_explorer = only_explorer:find("- explorer:", 1, true) ~= nil,
      has_analyzer = only_explorer:find("- analyzer:", 1, true) ~= nil,
      has_md_explorer = only_explorer:find("- md_explorer:", 1, true) ~= nil,
      empty_roster = empty_roster,
    }
  ]])

  expect.equality(facts.has_explorer, true)
  expect.equality(facts.has_analyzer, false)
  expect.equality(facts.has_md_explorer, false)
  expect.equality(facts.empty_roster, "")
end

T["markdown"]["frontmatter parses is_team, is_builder, skills (preserving case), and team_presets"] = function()
  local facts = child.lua([[
    local md_team = table.concat({
      "---",
      "name: db_implementer",
      "type: subagent",
      "is_team: true",
      "description: Database teammate",
      "skills: [tdd, \"My-Skill\", \" postgres \"]",
      "tools:",
      "  - read_file",
      "---",
      "",
      "You are a database teammate.",
    }, "\n")

    local md_builder = table.concat({
      "---",
      "name: custom_builder",
      "type: subagent",
      "is_builder: true",
      "description: Custom builder",
      "skills:",
      "  - \" Code-Review \"",
      "team_presets: [\" Implementer \", \"Tester\"]",
      "tools:",
      "  - read_file",
      "---",
      "",
      "You are a custom builder.",
    }, "\n")

    local dir = vim.fn.tempname() .. "_hive_parse_only"
    pcall(vim.fn.delete, dir, "rf")
    _G.write_md(dir, "db_implementer.md", md_team)
    _G.write_md(dir, "custom_builder.md", md_builder)

    local markdown = require("hive.agents.markdown")
    local parsed_team = markdown.parse_file(vim.fs.joinpath(dir, "db_implementer.md"))
    local parsed_builder = markdown.parse_file(vim.fs.joinpath(dir, "custom_builder.md"))

    local h = _G.setup_with({ db_implementer = md_team, custom_builder = md_builder })
    local reg_team = h.registry.get("db_implementer")
    local reg_builder = h.registry.get("custom_builder")

    return {
      parsed_team_is_team = parsed_team and parsed_team.is_team,
      parsed_team_is_builder = parsed_team and parsed_team.is_builder,
      parsed_team_skills = parsed_team and parsed_team.skills,
      parsed_team_presets = parsed_team and parsed_team.team_presets,
      parsed_builder_is_team = parsed_builder and parsed_builder.is_team,
      parsed_builder_is_builder = parsed_builder and parsed_builder.is_builder,
      parsed_builder_skills = parsed_builder and parsed_builder.skills,
      parsed_builder_presets = parsed_builder and parsed_builder.team_presets,
      reg_team_is_team = reg_team and reg_team.is_team,
      reg_team_skills = reg_team and reg_team.skills,
      reg_builder_is_builder = reg_builder and reg_builder.is_builder,
      reg_builder_skills = reg_builder and reg_builder.skills,
      reg_builder_presets = reg_builder and reg_builder.team_presets,
    }
  ]])

  expect.equality(facts.parsed_team_is_team, true)
  expect.equality(facts.parsed_team_is_builder, false)
  expect.equality(facts.parsed_team_skills, { "tdd", "My-Skill", "postgres" })
  expect.equality(facts.parsed_team_presets, nil)
  expect.equality(facts.parsed_builder_is_team, false)
  expect.equality(facts.parsed_builder_is_builder, true)
  expect.equality(facts.parsed_builder_skills, { "Code-Review" })
  expect.equality(facts.parsed_builder_presets, { "implementer", "tester" })
  expect.equality(facts.reg_team_is_team, true)
  expect.equality(facts.reg_team_skills, { "tdd", "My-Skill", "postgres" })
  expect.equality(facts.reg_builder_is_builder, true)
  expect.equality(facts.reg_builder_skills, { "Code-Review" })
  expect.equality(facts.reg_builder_presets, { "implementer", "tester" })
end

T["markdown"]["frontmatter distinguishes empty team_presets [] from bare or omitted team_presets"] = function()
  local facts = child.lua([[
    local md_empty = table.concat({
      "---",
      "name: no_teams",
      "type: agent",
      "description: Primary with no team presets",
      "team_presets: []",
      "---",
      "",
      "No teams.",
    }, "\n")

    local md_bare = table.concat({
      "---",
      "name: bare_teams",
      "type: agent",
      "description: Bare team_presets key with no value",
      "team_presets:",
      "---",
      "",
      "Bare teams.",
    }, "\n")

    local orig_decode = package.loaded["codecompanion.utils.yaml"].decode
    package.loaded["codecompanion.utils.yaml"].decode = function(src)
      local res = orig_decode(src)
      if src:find("bare_teams", 1, true) then res.team_presets = {} end
      return res
    end

    local h = _G.setup_with({ no_teams = md_empty, bare_teams = md_bare, explorer = _G.MD_EXPLORER })
    local empty = h.agents.get("no_teams")
    local bare = h.agents.get("bare_teams")
    local omitted = h.agents.get("md_explorer")
    return {
      empty_is_table = type(empty.team_presets) == "table",
      empty_len = empty.team_presets and #empty.team_presets or -1,
      bare_is_nil = bare.team_presets == nil,
      omitted_is_nil = omitted.team_presets == nil,
    }
  ]])

  expect.equality(facts.empty_is_table, true)
  expect.equality(facts.empty_len, 0)
  expect.equality(facts.bare_is_nil, true)
  expect.equality(facts.omitted_is_nil, true)
end

T["markdown"]["register_from_dir preserves is_team, is_builder, skills, and team_presets"] = function()
  local facts = child.lua([[
    local agents = require("hive.agents")
    local registry = require("hive.agents.registry")
    local markdown = require("hive.agents.markdown")

    agents.setup({ load_default_agents = false, load_cwd_agents = false, keymap = {} })

    local dir = vim.fn.tempname() .. "_hive_register_dir"
    pcall(vim.fn.delete, dir, "rf")
    _G.write_md(dir, "team_spec.md", table.concat({
      "---",
      "name: team_spec",
      "type: subagent",
      "is_team: true",
      "description: Custom team specialist",
      "skills: [tdd, postgres]",
      "---",
      "Spec prompt.",
    }, "\n"))
    _G.write_md(dir, "builder_spec.md", table.concat({
      "---",
      "name: builder_spec",
      "type: subagent",
      "is_builder: true",
      "description: Custom builder specialist",
      "team_presets: [implementer]",
      "---",
      "Builder prompt.",
    }, "\n"))

    local count = markdown.register_from_dir(dir)
    local t = agents.get("team_spec")
    local rt = registry.get("team_spec")
    local b = agents.get("builder_spec")
    local rb = registry.get("builder_spec")

    return {
      count = count,
      t_is_team = t and t.is_team,
      rt_is_team = rt and rt.is_team,
      t_skills = t and t.skills,
      rt_skills = rt and rt.skills,
      b_is_builder = b and b.is_builder,
      rb_is_builder = rb and rb.is_builder,
      b_team_presets = b and b.team_presets,
      rb_team_presets = rb and rb.team_presets,
      in_team_names = vim.tbl_contains(registry.get_team_names(), "team_spec"),
      in_builder_names = vim.tbl_contains(registry.get_builder_names(), "builder_spec"),
    }
  ]])

  expect.equality(facts.count, 2)
  expect.equality(facts.t_is_team, true)
  expect.equality(facts.rt_is_team, true)
  expect.equality(facts.t_skills, { "tdd", "postgres" })
  expect.equality(facts.rt_skills, { "tdd", "postgres" })
  expect.equality(facts.b_is_builder, true)
  expect.equality(facts.rb_is_builder, true)
  expect.equality(facts.b_team_presets, { "implementer" })
  expect.equality(facts.rb_team_presets, { "implementer" })
  expect.equality(facts.in_team_names, true)
  expect.equality(facts.in_builder_names, true)
end

return T
