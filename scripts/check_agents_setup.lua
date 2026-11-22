-- Headless verification: markdown-defined subagents reach the task tool.
-- Run: nvim --headless --noplugin -u scripts/minimal_init.lua \
--        -c "luafile scripts/check_agents_setup.lua"
-- Stubs minimal CodeCompanion modules, drives the real hive setup path
-- against the real stdpath("config")/codecompanion/agents directory.

vim.opt.rtp:prepend(".")

-- Stub log before anything requires it.
package.loaded["codecompanion.utils.log"] = setmetatable({}, {
  __index = function()
    return function() end
  end,
})

local cc_config = {
  interactions = { chat = { tools = {}, keymaps = {} } },
  adapters = {},
  constants = { USER_ROLE = "user", SYSTEM_ROLE = "system" },
}
package.loaded["codecompanion.config"] = cc_config

-- Stub codecompanion.utils.yaml if not loadable (needs plenary/cc context).
if not pcall(require, "codecompanion.utils.yaml") then
  -- Fall back to a tiny YAML parser good enough for hive agent frontmatter
  -- (flat keys, nested maps by indentation, block lists, quoted strings,
  -- plain multi-line values are NOT required by our agent files).
  local function unquote(s)
    s = vim.trim(s)
    if s:match("^'.*'$") or s:match('^".*"$') then return s:sub(2, #s - 1) end
    if s == "true" then return true end
    if s == "false" then return false end
    return s
  end

  local function parse_block(text)
    local lines = vim.split(text, "\n")
    local root = {}
    local root_order = {}
    -- Stack of {indent, container, pending_list_key}
    local stack = { { indent = -1, container = root, order = root_order } }

    for _, raw in ipairs(lines) do
      if vim.trim(raw) == "" or vim.trim(raw):match("^%-%-%-") or vim.trim(raw):match("^#") then goto continue end
      local indent = raw:match("^( *)"):len()
      local content = raw:sub(indent + 1)
      if content:match("^%-%s") or content == "-" then
        -- list item
        local item = unquote(content:match("^%-%s*(.*)$") or "")
        local frame = stack[#stack]
        local key = frame.pending_list_key
        if key and type(frame.container[key]) ~= "table" then
          frame.container[key] = {}
          table.insert(frame.order, key)
        end
        if key and type(frame.container[key]) == "table" then table.insert(frame.container[key], item) end
        goto continue
      end

      local key, value = content:match("^(%S+)%s*:%s*(.*)$")
      if not key then goto continue end

      -- pop frames with >= indent
      while #stack > 1 and indent <= stack[#stack].indent do
        table.remove(stack)
      end
      local frame = stack[#stack]

      if value == "" then
        -- Could be nested map or list; create a placeholder table and
        -- let the pending_list_key mechanism decide.
        frame.container[key] = {}
        table.insert(frame.order, key)
        frame.pending_list_key = key
        table.insert(stack, { indent = indent, container = frame.container, order = frame.order })
      else
        frame.container[key] = unquote(value)
        table.insert(frame.order, key)
        frame.pending_list_key = nil
      end
      ::continue::
    end
    return root
  end

  package.loaded["codecompanion.utils.yaml"] = {
    decode = function(s)
      return parse_block(s)
    end,
  }
end

require("hive").setup({
  adapters = { enabled = false },
  agents = { load_default_agents = true, load_cwd_agents = false },
  tools = { enabled = false },
  sessions = { enabled = false },
  twinchat = { enabled = false },
  context_lifecycle = { enabled = false },
  context_pruning = { enabled = false },
  spinner = { enabled = false },
  sys_notify = { enabled = false },
  notify = { enabled = false },
  debug = { enabled = true },
})

local registry = require("hive.agents.registry")
local agents = require("hive.agents")

local failures = 0
local function check(cond, msg)
  if cond then
    print("PASS: " .. msg)
  else
    print("FAIL: " .. msg)
    failures = failures + 1
  end
end

-- 1. Markdown agents reach the task tool enum (the core bug fix).
local names = registry.get_task_subagent_names()
for _, expected in ipairs({
  "generic",
  "implementer",
  "task_reviewer",
  "re_reviewer",
  "code_reviewer",
  "web_researcher",
  "explorer",
  "general",
  "analyzer",
}) do
  check(vim.tbl_contains(names, expected), "task enum contains " .. expected)
end

-- 2. Roster text export exists and mentions the custom agents.
check(type(agents.build_subagent_roster_text) == "function", "agents.build_subagent_roster_text is exported")
local roster_text = agents.build_subagent_roster_text and agents.build_subagent_roster_text() or ""
check(roster_text:find("implementer") ~= nil, "roster text mentions implementer")
check(roster_text:find("web_researcher") ~= nil, "roster text mentions web_researcher")

-- 3. Frontmatter parsing sanity.
local generic = registry.agents.generic
check(type(generic) == "table", "generic agent loaded from markdown")
check(generic and generic.tools == "inherit", "generic tools:inherit preserved as 'inherit' string (resolved at spawn)")
local impl = registry.agents.implementer
check(
  type(impl) == "table"
    and type(impl.tools) == "table"
    and vim.tbl_contains(impl.tools, "skill")
    and vim.tbl_contains(impl.tools, "git"),
  "implementer tools include skill and git"
)
check(
  impl and type(impl.permissions) == "table" and impl.permissions.can_spawn_subagents == false,
  "implementer cannot spawn subagents"
)
check(
  impl and type(impl.system_prompt) == "string" and impl.system_prompt:find("SP adaptation") ~= nil,
  "implementer system_prompt contains the [SP adaptation] section"
)
local task_reviewer = registry.agents.task_reviewer
check(
  task_reviewer and type(task_reviewer.tools) == "table" and vim.tbl_contains(task_reviewer.tools, "skill"),
  "task_reviewer tools include skill"
)
local code_reviewer = registry.agents.code_reviewer
check(
  code_reviewer and type(code_reviewer.tools) == "table" and vim.tbl_contains(code_reviewer.tools, "skill"),
  "code_reviewer tools include skill"
)
local web_researcher = registry.agents.web_researcher
check(
  web_researcher
    and type(web_researcher.tools) == "table"
    and vim.tbl_contains(web_researcher.tools, "tavily")
    and vim.tbl_contains(web_researcher.tools, "skill"),
  "web_researcher tools include tavily and skill"
)

-- 4. Task tool schema: enum contains the custom agents and the description
-- carries the live roster (no hardcoded-only explorer/general/analyzer).
local task_tool = require("hive.tools.task")
local st = task_tool.schema["function"].parameters.properties.tasks.items.properties.subagent_type
check(type(st.enum) == "table" and vim.tbl_contains(st.enum, "implementer"), "task schema enum contains implementer")
check(
  task_tool.schema["function"].description:find("web_researcher") ~= nil,
  "task tool description contains live roster (web_researcher)"
)

if failures > 0 then
  print(failures .. " FAILURES")
  vim.cmd("cquit 1")
else
  print("ALL CHECKS PASSED")
  vim.cmd("quit")
end
