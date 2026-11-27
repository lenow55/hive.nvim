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
        package.loaded["hive.tools.ask_user"] = tool("Ask user tool")
        package.loaded["hive.tools.list_directory"] = tool("List directory tool")
        package.loaded["hive.tools.cmd_runner"] = tool("Command runner tool")
        package.loaded["hive.tools.consult"] = tool("Consult tool")
        package.loaded["hive.tools.subagent.model_picker"] = { setup = function() end }
        package.loaded["hive.confirm"] = function(opts)
          opts.on_choice(1, "Approve")
        end
        package.loaded["hive.agent_manager"] = { toggle = function() end }
        package.loaded["hive.skills"] = { has_skills = function() return false end }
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

return T
