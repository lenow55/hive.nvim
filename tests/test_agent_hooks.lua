-- Tests for frontmatter-driven agent hooks: Lua module paths declared in a
-- markdown agent's `hooks:` frontmatter are loaded and registered as
-- CodeCompanion chat callbacks on the child chat before creation
-- (create_child_chat), so the CC core can fire them (e.g. on_created).
--
-- Unit cases cover M.load resolution/errors; integration cases cover
-- create_child_chat callback registration via a capturing codecompanion.chat
-- stub. Mirrors tests/test_agents.lua pre_case stub style.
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

        -- Capture stub: records the last chat_opts passed to codecompanion.chat
        package.loaded["codecompanion"] = {
          buf_get_chat = function(bufnr)
            return _G._chat_by_buf and _G._chat_by_buf[bufnr]
          end,
          chat = function(opts)
            _G.last_chat_opts = opts
            return { bufnr = 100, hidden = true, opts = opts }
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
        package.loaded["hive.tools.plan"] = {
          get = function()
            return tool("Plan tool")
          end,
        }
        package.loaded["hive.tools.subagent.model_picker"] = {
          setup = function() end,
        }
        package.loaded["hive.tools.subagent.models"] = {
          get_model = function()
            return nil
          end,
          is_expensive_model = function()
            return false
          end,
        }
        package.loaded["hive.confirm"] = function(opts)
          opts.on_choice(1, "Approve")
        end
        package.loaded["hive.agent_manager"] = {
          toggle = function() end,
        }
        package.loaded["hive.keymap_help"] = {
          setup = function() end,
        }
        package.loaded["hive.skills"] = {
          has_skills = function()
            return false
          end,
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
            return string.format("PROMPT:%s", agent_name)
          end,
        }

        package.loaded["hive.agents.navigation"] = {
          setup = function() end,
          setup_winbar = function() end,
          flash_model_info = function() end,
          refresh_winbar = function() end,
        }

        package.loaded["hive.prune.viewer"] = {
          setup = function() end,
        }

        _G._chat_by_buf = {}

        -- Hook modules available to pcall(require, ...) inside hooks.load
        _G.calls = {}
        package.loaded["testhook_mod"] = function(chat)
          table.insert(_G.calls, "ran")
        end
        package.loaded["testhook_on_ready"] = function(chat)
          table.insert(_G.calls, "ready")
        end
        package.loaded["testhook_bad"] = 42

        package.loaded["hive.agents"] = nil
        package.loaded["hive.agents.hooks"] = nil
        package.loaded["hive.agents.registry"] = nil
        package.loaded["hive.agents.hierarchy"] = nil
        package.loaded["hive.tools.plan"] = nil
        package.loaded["hive.plan"] = nil
        package.loaded["hive.tools.subagent.lifecycle"] = nil

        local agents = require("hive.agents")
        agents.setup({
          definitions = {
            hooktest = {
              name = "hooktest",
              type = "subagent",
              hooks = { on_created = "testhook_mod" },
            },
          },
          load_default_agents = false,
          load_cwd_agents = false,
          keymap = {},
        })
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["agents"] = new_set()

T["agents"]["load returns {} without hooks"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    return {
      nil_agent = next(hooks.load(nil)) == nil,
      empty_agent = next(hooks.load({})) == nil,
      nil_hooks = next(hooks.load({ hooks = nil })) == nil,
      empty_hooks = next(hooks.load({ hooks = {} })) == nil,
    }
  ]])

  expect.equality(summary.nil_agent, true)
  expect.equality(summary.empty_agent, true)
  expect.equality(summary.nil_hooks, true)
  expect.equality(summary.empty_hooks, true)
end

T["agents"]["load resolves a module returning a function"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    local cb = hooks.load({ hooks = { on_created = "testhook_mod" } })
    return {
      has_key = cb.on_created ~= nil,
      is_list = type(cb.on_created) == "table" and #cb.on_created == 1 or false,
      is_fn = type(cb.on_created[1]) == "function",
      matches = cb.on_created and cb.on_created[1] == package.loaded["testhook_mod"] or false,
    }
  ]])

  expect.equality(summary.has_key, true)
  expect.equality(summary.is_list, true)
  expect.equality(summary.is_fn, true)
  expect.equality(summary.matches, true)
end

T["agents"]["load skips a bad module path"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    local cb = hooks.load({ hooks = { on_created = "no_such_module_xyz" } })
    return {
      has_key = cb.on_created ~= nil,
      is_empty = next(cb) == nil,
    }
  ]])

  expect.equality(summary.has_key, false)
  expect.equality(summary.is_empty, true)
end

T["agents"]["load skips a module returning a non-function"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    local cb = hooks.load({ hooks = { on_created = "testhook_bad" } })
    return {
      has_key = cb.on_created ~= nil,
      is_empty = next(cb) == nil,
    }
  ]])

  expect.equality(summary.has_key, false)
  expect.equality(summary.is_empty, true)
end

T["agents"]["load skips non-string hook values"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    local cb = hooks.load({ hooks = { on_created = 7 } })
    return {
      has_key = cb.on_created ~= nil,
      is_empty = next(cb) == nil,
    }
  ]])

  expect.equality(summary.has_key, false)
  expect.equality(summary.is_empty, true)
end

T["agents"]["load resolves multiple events"] = function()
  local summary = child.lua([[
    local hooks = require("hive.agents.hooks")
    local cb = hooks.load({
      hooks = {
        on_created = "testhook_mod",
        on_ready = "testhook_on_ready",
      },
    })
    return {
      created_ok = cb.on_created ~= nil and cb.on_created[1] == package.loaded["testhook_mod"] or false,
      ready_ok = cb.on_ready ~= nil and cb.on_ready[1] == package.loaded["testhook_on_ready"] or false,
      count = vim.tbl_count(cb),
    }
  ]])

  expect.equality(summary.created_ok, true)
  expect.equality(summary.ready_ok, true)
  expect.equality(summary.count, 2)
end

T["agents"]["create_child_chat registers hook callbacks"] = function()
  local summary = child.lua([[
    local lifecycle = require("hive.tools.subagent.lifecycle")
    local ok, err = pcall(lifecycle.create_child_chat, {
      parent_chat = { bufnr = 1 },
      agent_name = "hooktest",
    })
    if not ok then return { ok = false, err = err } end

    local opts = _G.last_chat_opts
    local cb = opts and opts.callbacks
    _G.calls = {}
    if cb and cb.on_created then
      for _, fn in ipairs(cb.on_created) do fn({ bufnr = 100 }) end
    end

    return {
      ok = true,
      has_callbacks = cb ~= nil,
      has_on_created = cb and cb.on_created ~= nil,
      ran = #(_G.calls or {}),
      ran_first = _G.calls[1] or "",
    }
  ]])

  expect.equality(summary.ok, true, summary.err)
  expect.equality(summary.has_callbacks, true)
  expect.equality(summary.has_on_created, true)
  expect.equality(summary.ran, 1)
  expect.equality(summary.ran_first, "ran")
end

T["agents"]["create_child_chat without agent hooks registers no callbacks"] = function()
  local summary = child.lua([[
    local lifecycle = require("hive.tools.subagent.lifecycle")

    local ok1, err1 = pcall(lifecycle.create_child_chat, {
      parent_chat = { bufnr = 1 },
      agent_name = "does_not_exist",
    })
    local unknown_callbacks = _G.last_chat_opts and _G.last_chat_opts.callbacks

    local ok2, err2 = pcall(lifecycle.create_child_chat, {
      parent_chat = { bufnr = 1 },
    })
    local no_name_callbacks = _G.last_chat_opts and _G.last_chat_opts.callbacks

    return {
      ok1 = ok1,
      ok2 = ok2,
      err1 = err1,
      err2 = err2,
      unknown_callbacks = unknown_callbacks,
      no_name_callbacks = no_name_callbacks,
    }
  ]])

  expect.equality(summary.ok1, true, summary.err1)
  expect.equality(summary.ok2, true, summary.err2)
  expect.equality(summary.unknown_callbacks == nil, true)
  expect.equality(summary.no_name_callbacks == nil, true)
end

return T
