-- Headless verification: markdown-defined subagents reach the task tool,
-- and the USER config shape works (built-in subagents disabled, advisors
-- provided as user-owned markdown agents via is_advisor frontmatter,
-- CC-duplicate tools removed from built-in agents, configurable task fallback).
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
  -- Simulate the USER config: built-in subagents are disabled (covered by
  -- the user's markdown agents); the built-in advisor subagents are NOT
  -- disabled — the user's markdown advisors (sage/security/performance)
  -- merge over them, keeping is_advisor + the user's frontmatter
  -- (is_advisor, tools without run_command, descriptions). The task
  -- fallback points at the "generic" markdown agent instead of the
  -- disabled "explorer".
  agents = {
    load_default_agents = true,
    load_cwd_agents = false,
    disabled = { "explorer", "general", "analyzer", "reviewer" },
    default_task_subagent = "generic",
  },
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

-- 1. Task enum is EXACTLY the 6 user markdown agents (the user config
-- disables the built-in explorer/general/analyzer subagents).
local names = registry.get_task_subagent_names()
table.sort(names)
check(
  vim.deep_equal(names, { "code_reviewer", "generic", "implementer", "re_reviewer", "task_reviewer", "web_researcher" }),
  "task enum is exactly the 6 user markdown agents (no built-in subagents)"
)

-- 2. Advisors are EXACTLY the 3 user-owned markdown agents (built-in
-- advisor prompts ported to ~/.config/nvim/codecompanion/agents/).
local advisor_names = registry.get_advisor_names()
table.sort(advisor_names)
check(
  vim.deep_equal(advisor_names, { "performance", "sage", "security" }),
  "get_advisor_names() is exactly the 3 user markdown advisors (sorted)"
)
check(
  registry.agents.sage and registry.agents.sage.is_advisor == true,
  "sage is_advisor flag parsed from markdown frontmatter"
)
local sage_tools = registry.agents.sage and registry.agents.sage.tools
check(
  type(sage_tools) == "table"
    and vim.tbl_contains(sage_tools, "read_file")
    and not vim.tbl_contains(sage_tools, "run_command"),
  "sage tools contain read_file and NOT run_command (read-only consultant)"
)

-- 3. Task fallback: missing/invalid subagent_type resolves to the
-- configured default_task_subagent ("generic"), not the disabled "explorer".
local task_tool = require("hive.tools.task")
check(type(task_tool._resolve_default) == "function", "task._resolve_default test hook is exported")
check(
  task_tool._resolve_default ~= nil and task_tool._resolve_default() == "generic",
  "task fallback resolves to 'generic'"
)

-- 4. Built-in agents point at CC builtin tool names: the build agent has
-- run_command/edit_file and NOT the hive cmd_runner/insert_edit_into_file
-- duplicates (the user disables hive's own versions, so the names must
-- resolve to the CC builtins).
local build_tools = registry.agents.build and registry.agents.build.tools
check(
  build_tools and vim.tbl_contains(build_tools, "run_command") and not vim.tbl_contains(build_tools, "cmd_runner"),
  "build agent tools contain run_command, not cmd_runner"
)
check(
  build_tools
    and vim.tbl_contains(build_tools, "edit_file")
    and not vim.tbl_contains(build_tools, "insert_edit_into_file"),
  "build agent tools contain edit_file, not insert_edit_into_file"
)

-- 5. Roster text export exists and mentions the custom agents.
check(type(agents.build_subagent_roster_text) == "function", "agents.build_subagent_roster_text is exported")
local roster_text = agents.build_subagent_roster_text and agents.build_subagent_roster_text() or ""
check(roster_text:find("implementer") ~= nil, "roster text mentions implementer")
check(roster_text:find("web_researcher") ~= nil, "roster text mentions web_researcher")

-- 6. Frontmatter parsing sanity.
local generic = registry.agents.generic
check(type(generic) == "table", "generic agent loaded from markdown")
check(generic and generic.tools == "inherit", "generic tools:inherit preserved as 'inherit' string (resolved at spawn)")
local impl = registry.agents.implementer
check(
  type(impl) == "table"
    and type(impl.tools) == "table"
    and vim.tbl_contains(impl.tools, "agent_skills")
    and vim.tbl_contains(impl.tools, "git"),
  "implementer tools include agent_skills and git"
)
check(
  impl and type(impl.permissions) == "table" and impl.permissions.can_spawn_subagents == false,
  "implementer cannot spawn subagents"
)
check(
  impl and type(impl.system_prompt) == "string" and impl.system_prompt:find("SP adaptation") ~= nil,
  "implementer system_prompt contains the [SP adaptation] section"
)
-- The [SP adaptation] lines must point at the agentskills `activate_skill`
-- tool (superpowers skills load via agentskills, not hive's `skill`).
-- NOTE: implementer's [SP] line intentionally keeps a second "load it with
-- the `skill` tool" sentence (hive's own skill tool for other skills), so
-- the "via the" pattern is checked line-by-line, not over the whole prompt.
local sp_line_agents = { "implementer", "task_reviewer", "re_reviewer", "code_reviewer" }
for _, sp_name in ipairs(sp_line_agents) do
  local sp_agent = registry.agents[sp_name]
  local sp_line = sp_agent
    and sp_agent.system_prompt
    and sp_agent.system_prompt:match("([^\n]*%[SP adaptation%][^\n]*)")
  check(
    sp_line
      and sp_line:find("via the `activate_skill` tool", 1, true) ~= nil
      and sp_line:find("via the `skill` tool", 1, true) == nil,
    sp_name .. " [SP] line points at activate_skill, not the skill tool"
  )
end
local generic_sp = registry.agents.generic and registry.agents.generic.system_prompt
check(
  generic_sp
    and generic_sp:find("load it first with the `activate_skill` tool", 1, true) ~= nil
    and generic_sp:find("load it first with the `skill` tool", 1, true) == nil,
  "generic [SP] line points at activate_skill, not the skill tool"
)
local task_reviewer = registry.agents.task_reviewer
check(
  task_reviewer and type(task_reviewer.tools) == "table" and vim.tbl_contains(task_reviewer.tools, "agent_skills"),
  "task_reviewer tools include agent_skills"
)
local code_reviewer = registry.agents.code_reviewer
check(
  code_reviewer and type(code_reviewer.tools) == "table" and vim.tbl_contains(code_reviewer.tools, "agent_skills"),
  "code_reviewer tools include agent_skills"
)
local web_researcher = registry.agents.web_researcher
check(
  web_researcher
    and type(web_researcher.tools) == "table"
    and vim.tbl_contains(web_researcher.tools, "tavily")
    and vim.tbl_contains(web_researcher.tools, "agent_skills"),
  "web_researcher tools include tavily and agent_skills"
)

-- 7. Task tool schema: enum contains the custom agents and the description
-- carries the live roster (no hardcoded-only explorer/general/analyzer).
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
