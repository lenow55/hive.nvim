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
                -- Individual tool configs. `skill` mimics a hive-registered
                -- top-level tool so the single-tool path can resolve it.
                skill = { callback = function() return {} end, description = "skill" },
                read_file = { callback = function() return {} end, description = "read" },
                grep_search = { callback = function() return {} end, description = "grep" },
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
        package.loaded["hive.tools.ask_user"] = tool("Ask user tool")
        package.loaded["hive.tools.consult"] = tool("Consult tool")
        package.loaded["hive.tools.list_directory"] = tool("List directory tool")
        package.loaded["hive.tools.cmd_runner"] = tool("Command runner tool")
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
        package.loaded["hive.tools.plan"] = {
          get = function()
            return nil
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
            -- Filter without compacting: re-inserts use positional indexes, so
            -- holes must be preserved exactly as the real chat behaves.
            local result = {}
            for index, msg in pairs(self.messages) do
              if not (msg._meta and msg._meta.tag == tag) then result[index] = msg end
            end
            self.messages = result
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

          -- Fake registry mirroring the core v19+ ToolRegistry API:
          -- add_group resolves members via the TOP-LEVEL tools_config lookup
          -- (exactly like the real add_group), so group-named members are
          -- silently dropped there; add_single_tool marks a tool in_use.
          -- `visible` is recorded (real Context:add only renders the tool's
          -- marker when visible, which is what keeps it through
          -- Chat:check_context reconciliation on the next submit).
          local reg = {
            in_use = {},
            schemas = {},
            groups = {},
            visible = {},
            add_single_tool = function() end,
            add_group = function() end,
          }
          chat.tool_registry = reg

          function reg:add_single_tool(tool_name, opts)
            local tool_cfg = opts and opts.config
            if not tool_cfg then return nil end
            self.in_use[tool_name] = true
            self.schemas["<tool>" .. tool_name .. "</tool>"] = { name = tool_name }
            self.visible[tool_name] = opts and opts.visible ~= false
            if self.visible[tool_name] then
              table.insert(chat.context_items, { id = "<tool>" .. tool_name .. "</tool>" })
            end
            return true
          end

          function reg:add_group(group_name, opts)
            if self.groups[group_name] then return nil end
            local tools_config = opts and opts.config or {}
            local group_config = tools_config.groups and tools_config.groups[group_name]
            if not group_config or not group_config.tools then return nil end
            -- Faithful to core v20: members are added with visible =
            -- not collapse_tools, and only collapsed groups render the
            -- group marker (which check_context uses to protect members).
            local collapse_tools = (group_config.opts or {}).collapse_tools ~= false
            local added = {}
            for _, tool_name in ipairs(group_config.tools) do
              local tool_cfg = tools_config[tool_name]
              if tool_cfg and self:add_single_tool(tool_name, { config = tool_cfg, visible = not collapse_tools }) then
                table.insert(added, tool_name)
              end
            end
            self.groups[group_name] = added
            if collapse_tools then
              table.insert(chat.context_items, { id = "<group>" .. group_name .. "</group>" })
            end
            return self
          end

          function reg:remove_group(group_name)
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

          -- Faithful to core v20 ToolRegistry:add: `opts.config` is the WHOLE
          -- tools table, and the named tool is looked up INSIDE it. Passing a
          -- single tool's config (no matching key) is dropped, exactly like the
          -- real registry. This is what makes the A4 regression catchable.
          function reg:add(tool_name, opts)
            opts = opts or {}
            local tools_config = opts.config
            if not tools_config then
              tools_config = require("codecompanion.config").interactions.chat.tools
            end
            if tools_config.groups and tools_config.groups[tool_name] then
              return self:add_group(tool_name, { config = tools_config })
            end
            local tool_cfg = tools_config[tool_name]
            if tool_cfg then
              return self:add_single_tool(tool_name, { config = tool_cfg, visible = opts.visible })
            end
            return nil
          end

          function reg:add_tool_system_prompt()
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

        -- Seed an agent via setup definitions and return (agents_module, chat).
        _G.activate_with_def = function(def, bufnr)
          local dir = vim.fn.tempname() .. "_hive_groups_empty"
          pcall(vim.fn.delete, dir, "rf")
          vim.fn.mkdir(dir, "p")
          local agents = require("hive.agents")
          agents.setup({
            load_default_agents = false,
            load_cwd_agents = false,
            keymap = {},
            load_from_dir = dir,
            definitions = def,
          })
          local chat = _G.new_chat(bufnr, "model-a")
          local ok = agents.activate("md_grps", chat, { silent = true })
          return agents, chat, ok
        end

        -- Tool names marked in_use in the registry.
        _G.in_use_names = function(chat)
          local names = {}
          for name, used in pairs(chat.tool_registry.in_use) do
            if used then table.insert(names, name) end
          end
          table.sort(names)
          return names
        end

        -- messages may contain holes (positional inserts), so walk with pairs.
        _G.has_tag = function(chat, tag)
          for _, msg in pairs(chat.messages) do
            if msg._meta and msg._meta.tag == tag then return true end
          end
          return false
        end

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

T["agent_tools_groups"] = new_set()

T["agent_tools_groups"]["group + single tool: group resolved via add_group, single via add"] = function()
  local facts = child.lua([[
    local cc = require("codecompanion.config")
    cc.interactions.chat.tools.groups.tavily = {
      description = "Tavily MCP tools",
      tools = { "tavily__tavily_search" },
      opts = { collapse_tools = true },
    }
    cc.interactions.chat.tools.tavily__tavily_search = {
      callback = function() return {} end,
      description = "tavily search",
    }

    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Web researcher",
        tools = { "tavily", "skill" },
        system_prompt = "Research the web.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      401
    )
    local group_calls = vim.iter(chat.context_items)
      :filter(function(i) return i.id:match("^<group>") end)
      :totable()
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
      group_calls = group_calls,
      has_tool_system_prompt = _G.has_tag(chat, "tool_system_prompt"),
      group_in_use_set = chat.tool_registry.in_use.tavily == true,
    }
  ]])

  expect.equality(facts.ok, true)
  expect.equality(facts.group_in_use_set, false)
  expect.equality(facts.in_use, { "skill", "tavily__tavily_search" })
  expect.equality(#facts.group_calls, 1)
  expect.equality(facts.group_calls[1].id, "<group>tavily</group>")
  expect.equality(facts.has_tool_system_prompt, true)
end

T["agent_tools_groups"]["group only: add_group called, members in_use"] = function()
  local facts = child.lua([[
    local cc = require("codecompanion.config")
    cc.interactions.chat.tools.groups.tavily = {
      description = "Tavily MCP tools",
      tools = { "tavily__tavily_search" },
      opts = { collapse_tools = true },
    }
    cc.interactions.chat.tools.tavily__tavily_search = {
      callback = function() return {} end,
      description = "tavily search",
    }

    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Web researcher",
        tools = { "tavily" },
        system_prompt = "Research the web.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      402
    )
    local group_calls = vim.iter(chat.context_items)
      :filter(function(i) return i.id:match("^<group>") end)
      :totable()
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
      group_calls = group_calls,
      has_tool_system_prompt = _G.has_tag(chat, "tool_system_prompt"),
    }
  ]])

  expect.equality(facts.ok, true)
  expect.equality(facts.in_use, { "tavily__tavily_search" })
  expect.equality(#facts.group_calls, 1)
  expect.equality(facts.group_calls[1].id, "<group>tavily</group>")
  expect.equality(facts.has_tool_system_prompt, true)
end

T["agent_tools_groups"]["repeated group name is deduplicated"] = function()
  local facts = child.lua([[
    local cc = require("codecompanion.config")
    cc.interactions.chat.tools.groups.tavily = {
      description = "Tavily MCP tools",
      tools = { "tavily__tavily_search" },
      opts = { collapse_tools = true },
    }
    cc.interactions.chat.tools.tavily__tavily_search = {
      callback = function() return {} end,
      description = "tavily search",
    }

    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Web researcher",
        tools = { "tavily", "skill", "tavily" },
        system_prompt = "Research the web.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      403
    )
    local group_calls = vim.iter(chat.context_items)
      :filter(function(i) return i.id == "<group>tavily</group>" end)
      :totable()
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
      group_call_count = #group_calls,
    }
  ]])

  expect.equality(facts.ok, true)
  expect.equality(facts.group_call_count, 1)
  expect.equality(facts.in_use, { "skill", "tavily__tavily_search" })
end

T["agent_tools_groups"]["no groups in tools list: legacy agent_<name> group path (regression)"] = function()
  local facts = child.lua([[
    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Plain tools agent",
        tools = { "skill", "list_directory" },
        system_prompt = "Plain tools.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      404
    )
    local group_calls = vim.iter(chat.context_items)
      :filter(function(i) return i.id:match("^<group>") end)
      :totable()
    local tool_items = vim.iter(chat.context_items)
      :filter(function(i) return i.id:match("^<tool>") end)
      :totable()
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
      group_calls = group_calls,
      tool_item_count = #tool_items,
      has_tool_system_prompt = _G.has_tag(chat, "tool_system_prompt"),
    }
  ]])

  expect.equality(facts.ok, true)
  expect.equality(#facts.group_calls, 1)
  expect.equality(facts.group_calls[1].id, "<group>agent_md_grps</group>")
  expect.equality(facts.tool_item_count, 0)
  expect.equality(facts.in_use, { "list_directory", "skill" })
  expect.equality(facts.has_tool_system_prompt, true)
end

T["agent_tools_groups"]["regression: an individual tool alongside a group is registered via add_single_tool (v20 add() drops single-tool config)"] = function()
  local facts = child.lua([[
    local cc = require("codecompanion.config")
    cc.interactions.chat.tools.groups.tavily = {
      description = "Tavily MCP tools",
      tools = { "tavily__tavily_search" },
      opts = { collapse_tools = true },
    }
    cc.interactions.chat.tools.tavily__tavily_search = {
      callback = function() return {} end,
      description = "tavily search",
    }

    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Mixed agent",
        tools = { "tavily", "read_file" },
        system_prompt = "Group plus an individual tool.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      405
    )
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
    }
  ]])
  expect.equality(facts.ok, true)
  expect.equality(facts.in_use, { "read_file", "tavily__tavily_search" })
end

T["agent_tools_groups"]["regression: single tool alongside a group is added visible (check_context keeps it)"] = function()
  local facts = child.lua([[
    local cc = require("codecompanion.config")
    cc.interactions.chat.tools.groups.tavily = {
      description = "Tavily MCP tools",
      tools = { "tavily__tavily_search" },
      opts = { collapse_tools = true },
    }
    cc.interactions.chat.tools.tavily__tavily_search = {
      callback = function() return {} end,
      description = "tavily search",
    }

    local _, chat, ok = _G.activate_with_def(
      { md_grps = {
        type = "subagent",
        description = "Mixed agent",
        tools = { "tavily", "skill" },
        system_prompt = "Group plus an individual tool.",
        opts = { include_default_system_prompt = false, include_tools_system_prompt = true },
      } },
      406
    )
    local skill_marker = vim.iter(chat.context_items)
      :filter(function(i) return i.id == "<tool>skill</tool>" end)
      :totable()
    return {
      ok = ok,
      in_use = _G.in_use_names(chat),
      -- The single tool's context marker must be rendered: Chat:check_context()
      -- drops tools whose marker is absent from the buffer (only visible tools
      -- get one). Invisible single tools next to a group were silently pruned
      -- on the child's first submit (real run_command/get_diagnostics case).
      skill_visible = chat.tool_registry.visible.skill,
      skill_marker_count = #skill_marker,
    }
  ]])
  expect.equality(facts.ok, true)
  expect.equality(facts.in_use, { "skill", "tavily__tavily_search" })
  expect.equality(facts.skill_visible, true, "single tool next to a group must be added visible")
  expect.equality(facts.skill_marker_count, 1, "single tool must get its own context marker")
end

return T
