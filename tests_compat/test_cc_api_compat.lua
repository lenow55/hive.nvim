-- API compatibility tests for codecompanion.nvim v20 internals
-- Validates that the CodeCompanion APIs hive depends on still exist and
-- have the expected v20 shape. Run via: make test-compat
--
-- These tests catch breaking changes that affect hive:
-- 1. Tool registration: how tools are configured in cc_config.interactions.chat.tools
-- 2. Tool resolution: how Tools.resolve() discovers and loads tool definitions
-- 3. Orchestrator signatures: how handler/output callbacks are invoked
-- 4. Helper modules: helpers.rejected, built-in tool paths
-- 5. Config structure: paths that extension code reads/writes
-- 6. Event data shapes: what fields autocmd events carry

local MiniTest = require("mini.test")
local expect = MiniTest.expect
local new_set = MiniTest.new_set

local T = new_set()

-- ============================================================================
-- Helpers
-- ============================================================================

local function has_method(tbl, name)
  return type(tbl[name]) == "function"
end

local function require_ok(mod)
  local ok, result = pcall(require, mod)
  return ok, result
end

local function get_nparams(fn)
  local info = debug.getinfo(fn, "u")
  return info.nparams
end

local function make_registry()
  local ToolRegistry = require("codecompanion.interactions.chat.tool_registry")
  local mock_chat = { bufnr = 0 }
  return ToolRegistry.new({ chat = mock_chat }), ToolRegistry
end

--- Create a mock Tools object for orchestrator tests
local function make_mock_tools()
  return {
    bufnr = 0,
    chat = {
      bufnr = 0,
      tool_registry = { flags = {} },
      add_tool_output = function() end,
      -- Present so the agentic loop (agent_loop.after_tools) can finalize a
      -- completed tool run in the orchestrator tests without erroring.
      submit = function() end,
    },
    constants = { STATUS_SUCCESS = "success", STATUS_ERROR = "error" },
    status = "success",
    stderr = {},
    stdout = {},
  }
end

-- ============================================================================
-- ToolRegistry API
-- ============================================================================

T["ToolRegistry"] = new_set()

T["ToolRegistry"]["module loads"] = function()
  local ok, mod = require_ok("codecompanion.interactions.chat.tool_registry")
  expect.equality(ok, true)
  expect.equality(type(mod), "table")
end

T["ToolRegistry"]["new() returns instance with expected fields"] = function()
  local instance = make_registry()

  expect.equality(type(instance), "table")
  expect.equality(type(instance.in_use), "table")
  expect.equality(type(instance.schemas), "table")
  expect.equality(type(instance.flags), "table")
end

T["ToolRegistry"]["has core methods"] = function()
  local instance = make_registry()

  expect.equality(has_method(instance, "add"), true)
  expect.equality(has_method(instance, "add_group"), true)
  expect.equality(has_method(instance, "add_tool_system_prompt"), true)
  expect.equality(has_method(instance, "loaded"), true)
  expect.equality(has_method(instance, "clear"), true)
end

T["ToolRegistry"]["has add_single_tool method"] = function()
  local instance = make_registry()
  -- v20 exposes add_single_tool as a public method on ToolRegistry
  expect.equality(has_method(instance, "add_single_tool"), true)
end

-- ============================================================================
-- ToolRegistry signatures
-- ============================================================================

T["ToolRegistry signatures"] = new_set()

T["ToolRegistry signatures"]["add() param count matches known API"] = function()
  local _, ToolRegistry = make_registry()
  -- v20: add(self, name, opts)
  local nparams = get_nparams(ToolRegistry.add)
  expect.equality(nparams, 3)
end

T["ToolRegistry signatures"]["add_group() param count"] = function()
  local _, ToolRegistry = make_registry()
  expect.equality(get_nparams(ToolRegistry.add_group), 3)
end

T["ToolRegistry signatures"]["clear() takes only self"] = function()
  local _, ToolRegistry = make_registry()
  expect.equality(get_nparams(ToolRegistry.clear), 1)
end

T["ToolRegistry signatures"]["loaded() takes only self"] = function()
  local _, ToolRegistry = make_registry()
  expect.equality(get_nparams(ToolRegistry.loaded), 1)
end

T["ToolRegistry signatures"]["add_tool_system_prompt() takes only self"] = function()
  local _, ToolRegistry = make_registry()
  expect.equality(get_nparams(ToolRegistry.add_tool_system_prompt), 1)
end

T["ToolRegistry signatures"]["new() param count is 1 (args table)"] = function()
  local _, ToolRegistry = make_registry()
  expect.equality(get_nparams(ToolRegistry.new), 1)
end

-- ============================================================================
-- ToolRegistry behavior
-- ============================================================================

T["ToolRegistry behavior"] = new_set()

T["ToolRegistry behavior"]["clear() resets in_use, schemas, flags"] = function()
  local instance = make_registry()

  instance.in_use["test_tool"] = true
  instance.schemas["<tool>test_tool</tool>"] = { name = "test_tool" }
  instance.flags["some_flag"] = true

  instance:clear()

  expect.equality(vim.tbl_isempty(instance.in_use), true)
  expect.equality(vim.tbl_isempty(instance.schemas), true)
  expect.equality(vim.tbl_isempty(instance.flags), true)
end

T["ToolRegistry behavior"]["loaded() reflects in_use state"] = function()
  local instance = make_registry()

  expect.equality(instance:loaded(), false)
  instance.in_use["test_tool"] = true
  expect.equality(instance:loaded(), true)
  instance:clear()
  expect.equality(instance:loaded(), false)
end

-- ============================================================================
-- Tools module & resolution
-- ============================================================================

T["Tools module"] = new_set()

T["Tools module"]["loads"] = function()
  local ok, mod = require_ok("codecompanion.interactions.chat.tools")
  expect.equality(ok, true)
  expect.equality(type(mod), "table")
end

T["Tools module"]["has resolve static method"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")
  expect.equality(type(Tools.resolve), "function")
end

T["Tools module"]["resolve() handles callback as function"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")

  local mock_tool = {
    name = "test_tool",
    cmds = {},
    schema = { type = "function", ["function"] = { name = "test_tool" } },
    system_prompt = "test",
  }

  local tool_config = {
    callback = function()
      return mock_tool
    end,
    description = "Test tool",
    opts = {},
  }

  local resolved = Tools.resolve(tool_config)
  expect.equality(type(resolved), "table")
  expect.equality(resolved.name, "test_tool")
end

T["Tools module"]["resolve() ignores callback-as-table"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")

  local mock_tool = {
    name = "test_tool",
    cmds = {},
    schema = { type = "function", ["function"] = { name = "test_tool" } },
    system_prompt = "test",
  }

  -- v20 only treats `callback` as a function. A table is not invoked and
  -- resolve falls through to the inline branch, returning the config table
  -- itself. This documents why hive must ALWAYS register tools with
  -- callback-as-function.
  local tool_config = {
    callback = mock_tool,
    description = "Test tool",
    opts = {},
  }

  local resolved = Tools.resolve(tool_config)
  expect.equality(resolved, tool_config)
  expect.equality(resolved.name, nil)
end

T["Tools module"]["resolve() handles path-based tools"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")

  -- v20 builtin tools are configured by `path`
  local tool_config = {
    path = "interactions.chat.tools.builtin.read_file",
    description = "Read a file",
  }

  local ok, resolved = pcall(Tools.resolve, tool_config)
  expect.equality(ok, true)
  expect.equality(type(resolved), "table")
  expect.equality(resolved.name, "read_file")
end

-- CRITICAL: this test catches the exact bug from the develop refactor of Tools.resolve.
-- _register_extra_tools must use callback-as-function, NOT callback-as-table,
-- because develop's Tools.resolve only handles callback as a function.
T["Tools module"]["extra _register_extra_tools uses callback-as-function"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")
  local config = require("codecompanion.config")

  -- Simulate what _register_extra_tools does
  local mock_tool = {
    name = "extra_compat_test",
    cmds = { function() end },
    schema = { type = "function", ["function"] = { name = "extra_compat_test" } },
    system_prompt = "test",
  }

  -- CORRECT: callback wrapped in a function (what we do after the fix)
  config.interactions.chat.tools["extra_compat_test"] = {
    callback = function()
      return mock_tool
    end,
    description = "Test",
    opts = {},
  }

  local resolved = Tools.resolve(config.interactions.chat.tools["extra_compat_test"])
  expect.equality(type(resolved), "table")
  expect.equality(resolved.name, "extra_compat_test")
  expect.equality(type(resolved.cmds), "table")
  expect.equality(type(resolved.schema), "table")

  config.interactions.chat.tools["extra_compat_test"] = nil
end

-- Verify that all extra tool modules, when resolved through callback-as-function,
-- produce a valid tool definition with required fields
T["Tools module"]["all extra tools resolve with required fields"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")

  local tool_modules = {
    { name = "list_directory", mod = "hive.tools.list_directory" },
    { name = "consult", mod = "hive.tools.consult" },
    { name = "task", mod = "hive.tools.task" },
  }

  for _, entry in ipairs(tool_modules) do
    local ok, tool_def = pcall(require, entry.mod)
    if ok and tool_def then
      -- Wrap in callback-as-function (the pattern we MUST use)
      local tool_config = {
        callback = function()
          return tool_def
        end,
        description = "test",
        opts = {},
      }

      local resolved = Tools.resolve(tool_config)
      expect.equality(type(resolved), "table")
      expect.equality(resolved.name, entry.name)
      expect.equality(type(resolved.cmds), "table")
      expect.equality(type(resolved.schema), "table")
    end
  end
end

-- ============================================================================
-- Orchestrator callback signatures
-- ============================================================================

T["Orchestrator signatures"] = new_set()

T["Orchestrator signatures"]["handler.setup receives (self, meta_or_tools)"] = function()
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local captured_args = {}

  local orch = Orchestrator.new(make_mock_tools(), 1)

  orch.tool = {
    name = "test",
    cmds = {},
    handlers = {
      setup = function(self_arg, meta_arg)
        captured_args.self = self_arg
        captured_args.meta = meta_arg
      end,
    },
    output = {},
  }

  orch:_setup_handlers()
  orch.handlers.setup()

  expect.equality(captured_args.self.name, "test")
  expect.equality(type(captured_args.meta), "table")

  -- v20: meta = { tools = tools }
  expect.equality(captured_args.meta.tools ~= nil, true)
end

T["Orchestrator signatures"]["output.success arg order"] = function()
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local captured = {}

  local orch = Orchestrator.new(make_mock_tools(), 1)

  orch.tool = {
    name = "test",
    cmds = {},
    handlers = {},
    output = {
      success = function(self_arg, arg2, arg3, arg4)
        captured.self = self_arg
        captured.arg2 = arg2
        captured.arg3 = arg3
        captured.arg4 = arg4
      end,
    },
  }
  orch.tool_output = { "test output" }

  orch:_setup_handlers()
  orch.output.success("mock_cmd")

  -- v20: success(self, stdout, { cmd, tools }) -> arg3 has .tools
  expect.equality(type(captured.arg3), "table")
  expect.equality(captured.arg3.tools ~= nil, true)
end

T["Orchestrator signatures"]["output.rejected arg structure"] = function()
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local captured = {}

  local orch = Orchestrator.new(make_mock_tools(), 1)

  orch.tool = {
    name = "test",
    cmds = {},
    handlers = {},
    output = {
      rejected = function(self_arg, arg2, arg3, arg4)
        captured.arg2 = arg2
        captured.arg3 = arg3
        captured.arg4 = arg4
      end,
    },
  }

  orch:_setup_handlers()
  orch.output.rejected("mock_cmd", { reason = "test" })

  -- v20: rejected(self, { cmd, tools, opts }) -> arg2 has .tools and .cmd
  expect.equality(type(captured.arg2), "table")
  expect.equality(captured.arg2.tools ~= nil, true)
  expect.equality(captured.arg2.cmd ~= nil, true)
end

T["Orchestrator signatures"]["output.error arg order"] = function()
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local captured = {}

  local orch = Orchestrator.new(make_mock_tools(), 1)
  orch.tool = {
    name = "test",
    cmds = {},
    handlers = {},
    output = {
      error = function(self_arg, arg2, arg3, arg4)
        captured.arg2 = arg2
        captured.arg3 = arg3
        captured.arg4 = arg4
      end,
    },
  }

  orch:_setup_handlers()
  orch.output.error("mock_cmd")

  -- v20: error(self, stderr|nil, { cmd, tools }) -> arg3 has .tools
  expect.equality(type(captured.arg3), "table")
  expect.equality(captured.arg3.tools ~= nil, true)
end

-- ============================================================================
-- Helpers module (used by tools for rejection messages)
-- ============================================================================

T["Tool helpers"] = new_set()

T["Tool helpers"]["helpers module loads"] = function()
  local ok, helpers = require_ok("codecompanion.interactions.chat.tools.builtin.helpers")
  expect.equality(ok, true)
  expect.equality(type(helpers), "table")
end

T["Tool helpers"]["helpers.rejected exists and is a function"] = function()
  local helpers = require("codecompanion.interactions.chat.tools.builtin.helpers")
  expect.equality(type(helpers.rejected), "function")
end

T["Tool helpers"]["helpers.rejected param count"] = function()
  local helpers = require("codecompanion.interactions.chat.tools.builtin.helpers")
  local nparams = get_nparams(helpers.rejected)
  -- v20: rejected(self, opts)
  expect.equality(nparams, 2)
end

-- ============================================================================
-- Config shape
-- ============================================================================

T["Config"] = new_set()

T["Config"]["module loads"] = function()
  local ok, config = require_ok("codecompanion.config")
  expect.equality(ok, true)
  expect.equality(type(config), "table")
end

T["Config"]["interactions.chat.tools path exists"] = function()
  local config = require("codecompanion.config")
  expect.equality(type(config.interactions), "table")
  expect.equality(type(config.interactions.chat), "table")
  expect.equality(type(config.interactions.chat.tools), "table")
end

T["Config"]["interactions.chat.tools.opts path exists"] = function()
  local config = require("codecompanion.config")
  expect.equality(type(config.interactions.chat.tools.opts), "table")
end

T["Config"]["interactions.chat.tools has groups"] = function()
  local config = require("codecompanion.config")
  expect.equality(type(config.interactions.chat.tools.groups), "table")
end

T["Config"]["interactions.chat.keymaps exists"] = function()
  local config = require("codecompanion.config")
  expect.equality(type(config.interactions.chat.keymaps), "table")
end

T["Config"]["constants has SYSTEM_ROLE and USER_ROLE"] = function()
  local config = require("codecompanion.config")
  expect.equality(type(config.constants), "table")
  expect.equality(type(config.constants.SYSTEM_ROLE), "string")
  expect.equality(type(config.constants.USER_ROLE), "string")
end

T["Config"]["tool config entries use known resolution keys"] = function()
  local config = require("codecompanion.config")
  local tools = config.interactions.chat.tools

  local checked = 0
  for name, cfg in pairs(tools) do
    if name ~= "opts" and name ~= "groups" and type(cfg) == "table" then
      local has_resolution = cfg.path ~= nil or cfg.callback ~= nil or cfg.extends ~= nil
      if has_resolution then checked = checked + 1 end
    end
  end
  expect.equality(checked > 0, true)
end

-- ============================================================================
-- Tool registration: extra tools can be injected into config
-- ============================================================================

T["Tool registration"] = new_set()

T["Tool registration"]["callback-based tools can be registered and resolved"] = function()
  local config = require("codecompanion.config")
  local Tools = require("codecompanion.interactions.chat.tools")

  local mock_tool = {
    name = "extra_test_tool",
    cmds = { function() end },
    schema = {
      type = "function",
      ["function"] = {
        name = "extra_test_tool",
        description = "A test tool from extra",
        parameters = { type = "object", properties = {} },
      },
    },
    system_prompt = "You have access to the extra_test_tool.",
  }

  config.interactions.chat.tools["extra_test_tool"] = {
    callback = function()
      return mock_tool
    end,
    description = "A test tool from extra",
    opts = {},
  }

  local tool_config = config.interactions.chat.tools["extra_test_tool"]
  local resolved = Tools.resolve(tool_config)

  expect.equality(type(resolved), "table")
  expect.equality(resolved.name, "extra_test_tool")
  expect.equality(type(resolved.cmds), "table")
  expect.equality(type(resolved.schema), "table")
  expect.equality(type(resolved.system_prompt), "string")

  config.interactions.chat.tools["extra_test_tool"] = nil
end

T["Tool registration"]["path-based resolution works for builtin tools"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")
  local config = require("codecompanion.config")

  local read_file_config = config.interactions.chat.tools["read_file"]
  if read_file_config then
    local resolved = Tools.resolve(read_file_config)
    expect.equality(type(resolved), "table")
    expect.equality(resolved.name, "read_file")
  end
end

-- CRITICAL: this test calls the ACTUAL _register_extra_tools function and then
-- verifies every registered tool resolves into a valid tool definition.
-- This would have caught the callback-as-table bug that broke develop.
T["Tool registration"]["_register_extra_tools produces resolvable tools"] = function()
  local Tools = require("codecompanion.interactions.chat.tools")
  local config = require("codecompanion.config")
  local agents = require("hive.agents")

  -- Snapshot keys before registration so we can identify what was added
  local before = {}
  for k, _ in pairs(config.interactions.chat.tools) do
    before[k] = true
  end

  -- Run the actual registration
  agents._register_tools()

  -- Collect newly registered tool names
  local extra_tools = {}
  for k, cfg in pairs(config.interactions.chat.tools) do
    if not before[k] and k ~= "opts" and k ~= "groups" and type(cfg) == "table" then table.insert(extra_tools, k) end
  end

  -- At least some tools should have been registered
  expect.equality(#extra_tools > 0, true)

  -- Every registered tool must resolve into a valid definition
  for _, name in ipairs(extra_tools) do
    local tool_config = config.interactions.chat.tools[name]

    -- callback MUST be a function (not a table) for develop compat
    expect.equality(type(tool_config.callback), "function")

    local ok, resolved = pcall(Tools.resolve, tool_config)
    expect.equality(ok, true)
    expect.equality(type(resolved), "table")

    -- Resolved tool must have the essential fields
    expect.equality(type(resolved.name), "string")
    expect.equality(type(resolved.cmds), "table")
    expect.equality(type(resolved.schema), "table")
  end

  -- Cleanup: remove the tools we registered
  for _, name in ipairs(extra_tools) do
    config.interactions.chat.tools[name] = nil
  end
end

-- ============================================================================
-- Public API
-- ============================================================================

T["Public API"] = new_set()

T["Public API"]["codecompanion module loads"] = function()
  local ok, cc = require_ok("codecompanion")
  expect.equality(ok, true)
  expect.equality(type(cc), "table")
end

T["Public API"]["version() returns string"] = function()
  local cc = require("codecompanion")
  expect.equality(has_method(cc, "version"), true)
  local ver = cc.version()
  if ver ~= nil then
    expect.equality(type(ver), "string")
    expect.equality(ver:match("^%d+%.%d+") ~= nil, true)
  end
end

T["Public API"]["chat function exists"] = function()
  local cc = require("codecompanion")
  expect.equality(type(cc.chat), "function")
end

T["Public API"]["buf_get_chat function exists"] = function()
  local cc = require("codecompanion")
  expect.equality(type(cc.buf_get_chat), "function")
end

-- ============================================================================
-- Utility modules
-- ============================================================================

T["Utils"] = new_set()

T["Utils"]["utils module loads and has fire"] = function()
  local ok, utils = require_ok("codecompanion.utils")
  expect.equality(ok, true)
  expect.equality(has_method(utils, "fire"), true)
end

T["Utils"]["log module loads"] = function()
  local ok, _ = require_ok("codecompanion.utils.log")
  expect.equality(ok, true)
end

T["Utils"]["files helper loads"] = function()
  local ok, files = require_ok("codecompanion.utils.files")
  expect.equality(ok, true)
  -- validate_and_normalize_path was added on develop
  if has_method(files, "validate_and_normalize_path") then
    expect.equality(true, true)
  else
    -- main may have a different name or not have it yet
    expect.equality(type(files), "table")
  end
end

-- ============================================================================
-- Chat module
-- ============================================================================

T["Chat module"] = new_set()

T["Chat module"]["loads"] = function()
  local ok, chat_mod = require_ok("codecompanion.interactions.chat")
  expect.equality(ok, true)
  expect.equality(type(chat_mod), "table")
end

T["Chat module"]["has new constructor"] = function()
  local chat_mod = require("codecompanion.interactions.chat")
  expect.equality(has_method(chat_mod, "new"), true)
end

T["Chat module"]["has buf_get_chat"] = function()
  local chat_mod = require("codecompanion.interactions.chat")
  expect.equality(has_method(chat_mod, "buf_get_chat"), true)
end

-- ============================================================================
-- Context module
-- ============================================================================

T["Context module"] = new_set()

T["Context module"]["loads"] = function()
  local ok, ctx = require_ok("codecompanion.interactions.chat.context")
  expect.equality(ok, true)
  expect.equality(type(ctx), "table")
end

T["Context module"]["has new constructor"] = function()
  local ctx = require("codecompanion.interactions.chat.context")
  expect.equality(has_method(ctx, "new"), true)
end

-- ============================================================================
-- Compat detection
-- ============================================================================

T["Compat detection"] = new_set()

T["Compat detection"]["compat module loads"] = function()
  local ok, compat = require_ok("hive.tools.compat")
  expect.equality(ok, true)
  expect.equality(type(compat), "table")
end

T["Compat detection"]["is_new_api is always true and structural markers hold"] = function()
  local compat = require("hive.tools.compat")

  -- Structural v20 markers: the cmd_tool factory and the orchestrator
  -- wrapping tools in { tools = ... }
  local has_cmd_tool = pcall(require, "codecompanion.interactions.chat.tools.builtin.cmd_tool")

  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")
  local captured_meta = nil
  local orch = Orchestrator.new(make_mock_tools(), 1)
  orch.tool = {
    name = "test",
    cmds = {},
    handlers = {
      setup = function(_, meta)
        captured_meta = meta
      end,
    },
    output = {},
  }
  orch:_setup_handlers()
  orch.handlers.setup()

  local is_structurally_new = has_cmd_tool or (captured_meta and captured_meta.tools ~= nil)
  expect.equality(is_structurally_new, true)
  expect.equality(compat.is_new_api(), true)
end

T["Compat detection"]["handler_setup normalizes meta for current API"] = function()
  local compat = require("hive.tools.compat")
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local inner_meta = nil
  local wrapped_setup = compat.handler_setup(function(_, meta)
    inner_meta = meta
  end)

  local orch = Orchestrator.new(make_mock_tools(), 1)
  orch.tool = {
    name = "test",
    cmds = {},
    handlers = { setup = wrapped_setup },
    output = {},
  }

  orch:_setup_handlers()
  orch.handlers.setup()

  -- Compat should always normalize: meta has a tools key
  expect.equality(type(inner_meta), "table")
  expect.equality(inner_meta.tools ~= nil, true)
end

-- ============================================================================
-- Chat:add_message index positioning
-- v20 inserts a message at `_meta.index` (set via opts._meta). Hive passes
-- `_meta.index` when positioning messages (e.g. the prune viewer, agent
-- system prompts). This checks the API surface the code relies on.
-- ============================================================================

T["add_message index"] = new_set()

T["add_message index"]["Chat exposes new and add_message"] = function()
  local Chat = require("codecompanion.interactions.chat")
  expect.equality(type(Chat.new), "function")
  expect.equality(type(Chat.add_message), "function")
end

-- ============================================================================
-- Runner: cmds function call signature
-- Validates that Runner:run_tool calls cmds with (tools, args, { input, output_cb })
-- ============================================================================

T["Runner cmds signature"] = new_set()

T["Runner cmds signature"]["run_tool passes opts table with output_cb"] = function()
  local Runner = require("codecompanion.interactions.chat.tools.runtime.runner")
  local Orchestrator = require("codecompanion.interactions.chat.tools.orchestrator")

  local captured = {}
  local mock_tools = make_mock_tools()

  local orch = Orchestrator.new(mock_tools, 1)
  orch.tool = {
    name = "test",
    cmds = {
      function(tools, args, arg3, arg4)
        captured.tools = tools
        captured.args = args
        captured.arg3 = arg3
        captured.arg4 = arg4
        return { status = "success", data = "ok" }
      end,
    },
    handlers = {},
    output = {
      success = function() end,
    },
    args = { test = true },
    opts = {},
  }

  orch:_setup_handlers()

  local runner = Runner.new({ index = 1, orchestrator = orch, cmd = orch.tool.cmds[1] })
  runner:setup(nil)

  -- v20: arg3 = { input, output_cb, register_job }, arg4 = nil
  expect.equality(type(captured.arg3), "table")
  expect.equality(type(captured.arg3.output_cb), "function")
  expect.equality(captured.arg4, nil)
end

-- ============================================================================
-- Builtin tool config keys
-- Validates that builtin tools use the expected v20 config keys.
-- ============================================================================

T["Builtin tool config"] = new_set()

T["Builtin tool config"]["builtin tools have path"] = function()
  local config = require("codecompanion.config")
  local tools = config.interactions.chat.tools

  -- v20 builtin tools are configured by `path`
  local read_file_cfg = tools["read_file"]
  expect.equality(type(read_file_cfg), "table")
  expect.equality(type(read_file_cfg.path), "string")
end

T["Builtin tool config"]["run_command exists"] = function()
  local config = require("codecompanion.config")
  local tools = config.interactions.chat.tools

  -- v20 renamed cmd_runner to run_command
  expect.equality(tools["run_command"] ~= nil, true)
end

-- ============================================================================
-- Approvals API (relied upon by hive.tools.subagent.approval live-sync hook)
-- ============================================================================

T["Approvals API"] = new_set()

T["Approvals API"]["module loads and exposes required methods"] = function()
  local ok, approvals = require_ok("codecompanion.interactions.chat.tools.approvals")
  expect.equality(ok, true)
  expect.equality(type(approvals), "table")
  expect.equality(has_method(approvals, "get_mode"), true)
  expect.equality(has_method(approvals, "set_mode"), true)
  expect.equality(has_method(approvals, "toggle_yolo_mode"), true)
  expect.equality(has_method(approvals, "reset"), true)
  expect.equality(has_method(approvals, "is_approved"), true)
end

T["Approvals API"]["get_mode / set_mode / reset per-bufnr contract"] = function()
  local approvals = require("codecompanion.interactions.chat.tools.approvals")
  local config = require("codecompanion.config")
  local default_mode = config.interactions.chat.tools.opts.approval_mode

  local buf1 = vim.api.nvim_create_buf(false, true)
  local buf2 = vim.api.nvim_create_buf(false, true)

  local ok, err = pcall(function()
    expect.equality(approvals:get_mode(buf1), default_mode)
    approvals:set_mode(buf1, { mode = "yolo" })
    expect.equality(approvals:get_mode(buf1), "yolo")
    expect.equality(approvals:get_mode(buf2), default_mode)
    approvals:reset(buf1)
    expect.equality(approvals:get_mode(buf1), default_mode)
  end)

  approvals:reset(buf1)
  approvals:reset(buf2)
  pcall(vim.api.nvim_buf_delete, buf1, { force = true })
  pcall(vim.api.nvim_buf_delete, buf2, { force = true })
  if not ok then error(err) end
end

T["Approvals API"]["toggle_yolo_mode dispatches through Approvals.set_mode"] = function()
  local approvals = require("codecompanion.interactions.chat.tools.approvals")
  local buf = vim.api.nvim_create_buf(false, true)

  local orig_set_mode = approvals.set_mode
  local calls = {}
  approvals.set_mode = function(self, target_buf, opts)
    table.insert(calls, { bufnr = target_buf, mode = opts and opts.mode })
    return orig_set_mode(self, target_buf, opts)
  end

  local ok, err = pcall(function()
    approvals:reset(buf)
    approvals:toggle_yolo_mode(buf)
    expect.equality(#calls, 1)
    expect.equality(calls[1].bufnr, buf)
    expect.equality(calls[1].mode, "auto")
  end)

  approvals.set_mode = orig_set_mode
  approvals:reset(buf)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  if not ok then error(err) end
end

T["Approvals API"]["keymaps.yolo_mode and keymaps.clear_approvals dispatch through approvals.set_mode and approvals.reset"] = function()
  local approvals = require("codecompanion.interactions.chat.tools.approvals")
  local keymaps = require("codecompanion.interactions.chat.keymaps")
  expect.equality(type(keymaps.yolo_mode), "table")
  expect.equality(type(keymaps.yolo_mode.callback), "function")
  expect.equality(type(keymaps.clear_approvals), "table")
  expect.equality(type(keymaps.clear_approvals.callback), "function")

  local buf = vim.api.nvim_create_buf(false, true)
  local orig_set_mode = approvals.set_mode
  local orig_reset = approvals.reset
  local orig_select = vim.ui.select
  local orig_notify = vim.notify

  local set_calls = {}
  local reset_calls = {}

  approvals.set_mode = function(self, target_buf, opts)
    table.insert(set_calls, { bufnr = target_buf, mode = opts and opts.mode })
    return orig_set_mode(self, target_buf, opts)
  end
  approvals.reset = function(self, target_buf)
    table.insert(reset_calls, target_buf)
    return orig_reset(self, target_buf)
  end
  vim.ui.select = function(items, _opts, on_choice)
    for _, item in ipairs(items) do
      if item.mode == "yolo" then
        on_choice(item)
        return
      end
    end
  end
  vim.notify = function() end

  local ok, err = pcall(function()
    keymaps.yolo_mode.callback({ bufnr = buf })
    expect.equality(#set_calls, 1)
    expect.equality(set_calls[1].bufnr, buf)
    expect.equality(set_calls[1].mode, "yolo")

    keymaps.clear_approvals.callback({ bufnr = buf })
    expect.equality(#reset_calls, 1)
    expect.equality(reset_calls[1], buf)
  end)

  approvals.set_mode = orig_set_mode
  approvals.reset = orig_reset
  vim.ui.select = orig_select
  vim.notify = orig_notify
  approvals:reset(buf)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  if not ok then error(err) end
end

-- ============================================================================
-- Adapters UI, Schema, Settings & Per-Chat ToolRegistry Schemas (v20.6.0)
-- ============================================================================

T["Adapters UI and Schema"] = new_set()

T["Adapters UI and Schema"]["codecompanion.adapters.ui exposes get_adapters_list and list_http_models"] = function()
  local ok, adapters_ui = require_ok("codecompanion.adapters.ui")
  expect.equality(ok, true)
  expect.equality(type(adapters_ui.get_adapters_list), "function")
  expect.equality(type(adapters_ui.list_http_models), "function")
end

T["Adapters UI and Schema"]["codecompanion.schema.get_default honors enabled(adapter)"] = function()
  local ok, schema = require_ok("codecompanion.schema")
  expect.equality(ok, true)
  expect.equality(type(schema.get_default), "function")

  local mock_adapter = {
    schema = {
      model = { default = "gpt-5" },
      ["reasoning.effort"] = {
        default = "medium",
        enabled = function()
          return true
        end,
      },
      disabled_key = {
        default = "nope",
        enabled = function()
          return false
        end,
      },
    },
  }
  local res = schema.get_default(mock_adapter, { ["reasoning.effort"] = "low", disabled_key = "forced" })
  expect.equality(res["reasoning.effort"], "low")
  expect.equality(res.disabled_key, nil)
end

T["Adapters UI and Schema"]["Chat exposes apply_settings and ToolRegistry uses <tool>name</tool> schema keys"] = function()
  local Chat = require("codecompanion.interactions.chat")
  expect.equality(type(Chat.apply_settings), "function")

  local ToolRegistry = require("codecompanion.interactions.chat.tool_registry")
  expect.equality(ToolRegistry.tool_id("task"), "<tool>task</tool>")
  expect.equality(ToolRegistry.tool_id("consult"), "<tool>consult</tool>")

  local r1 = ToolRegistry.new({ chat = { bufnr = 1 } })
  local r2 = ToolRegistry.new({ chat = { bufnr = 2 } })
  r1.schemas[ToolRegistry.tool_id("task")] = { marker = 1 }
  expect.equality(r2.schemas[ToolRegistry.tool_id("task")], nil)
end

-- ============================================================================
-- Chat, Tools Refresh, Context & Callbacks (v20.6.0)
-- ============================================================================

local _cc_setup_done = false
local function make_real_chat()
  local cc = require("codecompanion")
  if not _cc_setup_done then
    cc.setup({ opts = { log_level = "ERROR" } })
    _cc_setup_done = true
  end

  local http = require("codecompanion.adapters.http")
  local adapter = http.extend("openai", { env = { api_key = "test" } })
  local Chat = require("codecompanion.interactions.chat")
  return Chat.new({
    adapter = adapter,
    buffer_context = { bufnr = 0 },
    hidden = true,
    tools = "none",
    skills = "none",
    mcp_servers = "none",
  })
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"] = new_set()

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["chat.tools:refresh({ adapter }) returns tools_config with groups"] = function()
  local chat = make_real_chat()
  local ok, err = pcall(function()
    chat.tools.tools_config.custom_ephemeral = { marker = true }
    local refreshed = chat.tools:refresh({ adapter = chat.adapter })
    expect.equality(refreshed, chat.tools)
    expect.equality(type(refreshed.tools_config), "table")
    expect.equality(type(refreshed.tools_config.groups), "table")
    -- v20.6.0 refresh() rebuilds tools_config from global config, dropping unpreserved overrides
    expect.equality(refreshed.tools_config.custom_ephemeral, nil)
  end)
  pcall(chat.close, chat)
  if not ok then error(err) end
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["chat.context_items supports <editor_context>skill:... deduplication"] = function()
  local chat = make_real_chat()
  local ok, err = pcall(function()
    expect.equality(type(chat.context_items), "table")
    local skill_id = "<editor_context>skill:my-skill"
    chat.context:add({
      id = skill_id,
      source = "editor_context",
      opts = { visible = false },
    })
    -- Adding the same id a second time must deduplicate
    chat.context:add({
      id = skill_id,
      source = "editor_context",
      opts = { visible = false },
    })

    local matches = 0
    for _, item in ipairs(chat.context_items) do
      if item.id == skill_id then matches = matches + 1 end
    end
    expect.equality(matches, 1)
  end)
  pcall(chat.close, chat)
  if not ok then error(err) end
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["add_single_tool(visible=true) survives Chat:check_context() and add_group resolves group tools"] = function()
  local config = require("codecompanion.config")
  local chat = make_real_chat()

  local tool_name = "compat_visible_tool"
  local group_tool = "compat_group_member"
  local group_name = "compat_test_group"

  local function make_dummy_tool(name)
    return {
      name = name,
      cmds = { function() end },
      schema = {
        type = "function",
        ["function"] = {
          name = name,
          description = "Compat dummy tool",
          parameters = { type = "object", properties = {} },
        },
      },
      system_prompt = "Compat dummy tool",
    }
  end

  config.interactions.chat.tools[tool_name] = {
    callback = function()
      return make_dummy_tool(tool_name)
    end,
    description = "Compat visible tool",
    opts = {},
  }
  config.interactions.chat.tools[group_tool] = {
    callback = function()
      return make_dummy_tool(group_tool)
    end,
    description = "Compat group member tool",
    opts = {},
  }
  config.interactions.chat.tools.groups[group_name] = {
    description = "Compat test group",
    tools = { group_tool },
    opts = { collapse_tools = true },
  }

  local ok, err = pcall(function()
    chat.tools:refresh({ adapter = chat.adapter })
    chat.tool_registry:add_single_tool(tool_name, { visible = true })
    chat:check_context()

    expect.equality(chat.tool_registry.in_use[tool_name], true)
    expect.equality(chat.tool_registry.schemas["<tool>" .. tool_name .. "</tool>"] ~= nil, true)

    chat.tool_registry:add_group(group_name)
    expect.equality(type(chat.tool_registry.groups[group_name]), "table")
    expect.equality(vim.tbl_contains(chat.tool_registry.groups[group_name], group_tool), true)
    expect.equality(chat.tool_registry.in_use[group_tool], true)
    expect.equality(chat.tool_registry.schemas["<tool>" .. group_tool .. "</tool>"] ~= nil, true)
  end)

  config.interactions.chat.tools[tool_name] = nil
  config.interactions.chat.tools[group_tool] = nil
  config.interactions.chat.tools.groups[group_name] = nil
  pcall(chat.close, chat)
  if not ok then error(err) end
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["CodeCompanionChatToolAdded fires { bufnr, tool } for team and build_agent"] = function()
  local config = require("codecompanion.config")
  local agents = require("hive.agents")

  local before = {}
  for k, _ in pairs(config.interactions.chat.tools) do
    before[k] = true
  end

  agents._register_tools()
  local chat = make_real_chat()

  local events = {}
  local aug = vim.api.nvim_create_augroup("HiveCompatToolAddedTest", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = aug,
    pattern = "CodeCompanionChatToolAdded",
    callback = function(ev)
      if ev.data and ev.data.bufnr == chat.bufnr then
        table.insert(events, { bufnr = ev.data.bufnr, tool = ev.data.tool })
      end
    end,
  })

  local ok, err = pcall(function()
    chat.tools:refresh({ adapter = chat.adapter })
    chat.tool_registry:add_single_tool("team", { visible = true })
    chat.tool_registry:add_single_tool("build_agent", { visible = true })

    local seen = {}
    for _, item in ipairs(events) do
      expect.equality(item.bufnr, chat.bufnr)
      seen[item.tool] = true
    end
    expect.equality(seen["team"], true)
    expect.equality(seen["build_agent"], true)
  end)

  pcall(vim.api.nvim_del_augroup_by_id, aug)
  for k, _ in pairs(config.interactions.chat.tools) do
    if not before[k] then config.interactions.chat.tools[k] = nil end
  end
  pcall(chat.close, chat)
  if not ok then error(err) end
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["Chat:add_callback('on_completed') receives payload before Chat:finish() resets chat.status"] = function()
  local chat = make_real_chat()
  local captured = nil

  local ok, err = pcall(function()
    chat:add_callback("on_completed", function(chat_arg, payload)
      captured = {
        same_chat = chat_arg == chat,
        status_on_chat_during_cb = chat_arg.status,
        payload = payload,
      }
    end)

    chat.status = "error"
    chat:finish({ error = "simulated failure" })

    expect.equality(type(captured), "table")
    expect.equality(captured.same_chat, true)
    expect.equality(captured.status_on_chat_during_cb, "")
    expect.equality(type(captured.payload), "table")
    expect.equality(captured.payload.status, "error")
    expect.equality(captured.payload.error, "simulated failure")
  end)

  pcall(chat.close, chat)
  if not ok then error(err) end
end

T["Chat Tools Refresh, Context & Callbacks (v20.6.0)"]["runner preserves non-global propose_agents across real Chat.tools:refresh() and resolves via _resolve_and_prepare_tool"] = function()
  local config = require("codecompanion.config")
  local cc = require("codecompanion")
  local runner = require("hive.builder.runner")
  local blueprints = require("hive.builder.blueprints")

  -- Ensure propose_agents is NOT in global config (matching production)
  expect.equality(config.interactions.chat.tools.propose_agents, nil)

  local parent_chat = make_real_chat()
  local child_chat = make_real_chat()
  local orig_cc_chat = cc.chat
  cc.chat = function()
    return child_chat
  end

  local ok, err = pcall(function()
    runner.clear_all()
    blueprints.clear_all()

    local job, start_err = runner.start(parent_chat, {
      { purpose = "Build SQL migration specialist", role = "pg_dev" },
    })
    expect.equality(start_err, nil)
    expect.equality(type(job), "table")

    -- Real CodeCompanion Tools:refresh() rebuilds tools_config from global config
    child_chat.tools:refresh({ adapter = child_chat.adapter })
    expect.equality(type(child_chat.tools.tools_config.propose_agents), "table")
    expect.equality(child_chat.tool_registry.in_use.propose_agents, true)
    expect.equality(type(child_chat.tool_registry.schemas["<tool>propose_agents</tool>"]), "table")

    local prepared, prep_err = child_chat.tools:_resolve_and_prepare_tool({
      ["function"] = {
        name = "propose_agents",
        arguments = '{"agents":[]}',
      },
    })
    expect.equality(prep_err, nil)
    expect.equality(type(prepared), "table")
    expect.equality(prepared.name, "propose_agents")

    -- CodeCompanionChatModel also rebuilds tools_config in Tools.new()'s autocmd
    vim.api.nvim_exec_autocmds("User", {
      pattern = "CodeCompanionChatModel",
      data = { bufnr = child_chat.bufnr, adapter = child_chat.adapter },
    })
    local prepared_after_model, prep_err_model = child_chat.tools:_resolve_and_prepare_tool({
      ["function"] = {
        name = "propose_agents",
        arguments = '{"agents":[]}',
      },
    })
    expect.equality(prep_err_model, nil)
    expect.equality(type(prepared_after_model), "table")
    expect.equality(prepared_after_model.name, "propose_agents")
  end)

  cc.chat = orig_cc_chat
  runner.clear_all()
  blueprints.clear_all()
  pcall(child_chat.close, child_chat)
  pcall(parent_chat.close, parent_chat)
  if not ok then error(err) end
end

return T
