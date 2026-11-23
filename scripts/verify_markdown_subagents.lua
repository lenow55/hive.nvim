--[[
Headless verification for markdown-defined subagents reaching the task tool.

Runs the real extension entry point (codecompanion._extensions.hive) against
the real global agents directory (stdpath("config")/codecompanion/agents) and
asserts the full chain:

  1. every markdown agent in the directory is registered in hive.agents
  2. every subagent is synced into the agent registry (registry.sync)
  3. the task tool's subagent_type enum is aligned with the registry
  4. the task tool's description (roster) lists each subagent
  5. the consult tool's advisor enum is aligned with the registry
  6. tools = "inherit" resolves to the parent chat's active toolset
  7. inherit agents get no bogus static tool group

Exit code 0 = all checks pass, 1 = at least one failure.

Usage (from repo root):
  nvim --headless --noplugin -u scripts/minimal_init.lua \
    -c "luafile scripts/verify_markdown_subagents.lua"
or: make verify-markdown
]]

local failures = {}

local function check(name, cond, detail)
  if cond then
    print("PASS: " .. name)
  else
    table.insert(failures, name)
    print("FAIL: " .. name .. (detail and (" (" .. tostring(detail) .. ")") or ""))
  end
end

local function sorted_copy(list)
  local copy = vim.deepcopy(list or {})
  table.sort(copy)
  return copy
end

local function contains(list, value)
  for _, item in ipairs(list or {}) do
    if item == value then return true end
  end
  return false
end

-- ============================================================================
-- 0. Load hive the same way the CodeCompanion extension loader does.
-- ============================================================================
local ok_ext, ext = pcall(require, "codecompanion._extensions.hive")
if not ok_ext then
  print("FAIL: cannot load codecompanion._extensions.hive: " .. tostring(ext))
  vim.cmd("cquit")
end

ext.setup({
  agents = {
    -- Use the real global agents directory (stdpath config / codecompanion / agents).
    load_default_agents = true,
    load_cwd_agents = false,
  },
})

local registry = require("hive.agents.registry")
local agents = require("hive.agents")
local markdown = require("hive.agents.markdown")
local task = require("hive.tools.task")
local consult = require("hive.tools.consult")
local cc_config = require("codecompanion.config")

local agents_dir = markdown.default_dir()
print("Agents directory: " .. agents_dir)

-- Collect markdown agent names from the directory (filename stems).
local function list_md_agents(dir)
  local names = {}
  local handle = vim.uv.fs_scandir(dir)
  if not handle then return names end
  while true do
    local name, ftype = vim.uv.fs_scandir_next(handle)
    if not name then break end
    if (ftype == "file" or ftype == "link") and name:match("%.md$") then
      local stem = vim.fn.fnamemodify(name, ":t:r")
      if stem ~= "README" then
        table.insert(names, stem)
      end
    end
  end
  table.sort(names)
  return names
end

local user_agents = list_md_agents(agents_dir)
if #user_agents == 0 then
  print("SKIP: no markdown agents in " .. agents_dir .. " (checks 1-4b, 5b, 7 skipped)")
end

-- ============================================================================
-- 1. Every markdown agent is registered in the agents module.
-- ============================================================================
for _, name in ipairs(user_agents) do
  check(
    ("agents module registers markdown agent %q"):format(name),
    agents.get(name) ~= nil,
    "agents.get('" .. name .. "') is nil"
  )
end

-- ============================================================================
-- 2. Every subagent is synced into the registry; non-advisor subagents are
--    in the task tool's enum (advisors route to consult, not task).
-- ============================================================================
for _, name in ipairs(user_agents) do
  local agent = registry.get(name)
  check(("registry.sync knows markdown agent %q"):format(name), agent ~= nil)
  if agent and agent.type == "subagent" and not agent.is_advisor then
    check(
      ("registry.get_task_subagent_names() contains %q"):format(name),
      contains(registry.get_task_subagent_names(), name)
    )
  end
end

-- ============================================================================
-- 3. task tool enum is dynamically aligned with the registry.
-- ============================================================================
local task_enum = task.schema["function"].parameters.properties.tasks.items.properties.subagent_type.enum
check(
  "task tool enum aligned with registry",
  vim.deep_equal(sorted_copy(task_enum), sorted_copy(registry.get_task_subagent_names())),
  "enum=" .. vim.inspect(sorted_copy(task_enum))
)
for _, name in ipairs(user_agents) do
  local agent = registry.get(name)
  if agent and agent.type == "subagent" and not agent.is_advisor then
    check(("task tool enum contains %q"):format(name), contains(task_enum, name))
  end
end

-- ============================================================================
-- 4. task tool description (roster) lists each non-advisor subagent
--    (advisors appear in the consult enum, not the task roster).
-- ============================================================================
local task_desc = task.schema["function"].description
for _, name in ipairs(user_agents) do
  local agent = registry.get(name)
  if agent and agent.type == "subagent" and not agent.is_advisor then
    check(("task tool roster lists %q"):format(name), task_desc:find(name, 1, true) ~= nil)
  end
end

-- ============================================================================
-- 5. consult tool advisor enum is aligned with the registry.
-- ============================================================================
local advisor_enum = consult.schema["function"].parameters.properties.advisor_type.enum
check(
  "consult tool enum aligned with registry",
  vim.deep_equal(sorted_copy(advisor_enum), sorted_copy(registry.get_advisor_names())),
  "enum=" .. vim.inspect(sorted_copy(advisor_enum))
)
for _, name in ipairs(user_agents) do
  local agent = registry.get(name)
  if agent and agent.is_advisor then
    check(("consult tool enum contains advisor %q"):format(name), contains(advisor_enum, name))
  end
end

-- ============================================================================
-- 6. tools = "inherit" resolves to the parent chat's active toolset.
-- ============================================================================
local parent = { tool_registry = { in_use = { run_command = true, read_file = true } } }
local inherit_names = {}
for _, name in ipairs(user_agents) do
  local agent = agents.get(name)
  if agent and agent.tools == "inherit" then
    local resolved = agents._resolve_agent_tools(agent, parent)
    inherit_names[name] = resolved
    check(
      ("tools:inherit for %q resolves to parent toolset"):format(name),
      vim.deep_equal(resolved, { "read_file", "run_command" }),
      "resolved=" .. vim.inspect(resolved)
    )
  end
end
-- Built-in agents must never resolve to inherit.
for _, builtin in ipairs({ "build", "plan" }) do
  local agent = agents.get(builtin)
  check(
    ("builtin %q has explicit tool list"):format(builtin),
    agent and type(agent.tools) == "table" and #agent.tools > 0
  )
end

-- ============================================================================
-- 7. inherit agents must not register a bogus static tool group.
-- ============================================================================
for name, _ in pairs(inherit_names) do
  check(
    ("no static tool group for inherit agent %q"):format(name),
    cc_config.interactions.chat.tools.groups["agent_" .. name] == nil
  )
end
for _, name in ipairs(user_agents) do
  local agent = agents.get(name)
  if agent and type(agent.tools) == "table" and #agent.tools > 0 then
    check(
      ("static tool group registered for %q"):format(name),
      cc_config.interactions.chat.tools.groups["agent_" .. name] ~= nil
    )
  end
end

-- ============================================================================
-- Summary
-- ============================================================================
if #failures > 0 then
  print(string.format("VERIFY FAILED: %d check(s) failed", #failures))
  for _, name in ipairs(failures) do
    print("  - " .. name)
  end
  vim.cmd("cquit")
end

print("VERIFY OK: all checks passed")
vim.cmd("quitall!")
