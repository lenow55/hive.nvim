-- Per-chat agent configuration store for Hive.
-- Tracks per-chat allowed task/consult/team/builder agents and per-agent model overrides,
-- inherited down the parent->child chat hierarchy and cleared on chat close.

local M = {}

---@class Hive.ModelSpec
---@field adapter? string
---@field model? string
---@field reasoning_effort? string
---@field inherit? boolean

---@class Hive.ChatAgentConfig
---@field allowed_agents? table<string, boolean> nil = all configurable agents allowed
---@field model_overrides table<string, Hive.ModelSpec>

---@type table<number, Hive.ChatAgentConfig>
M._configs = {}

---@param bufnr number
---@return Hive.ChatAgentConfig
local function ensure_config(bufnr)
  local cfg = M._configs[bufnr]
  if not cfg then
    cfg = {
      allowed_agents = nil,
      model_overrides = {},
    }
    M._configs[bufnr] = cfg
  end
  return cfg
end

---@return string[]
local function all_configurable_agent_names()
  local registry = require("hive.agents.registry")
  local names = {}
  local seen = {}
  for _, list in ipairs({
    registry.get_task_subagent_names(),
    registry.get_advisor_names(),
    registry.get_team_names(),
    registry.get_builder_names(),
  }) do
    for _, name in ipairs(list) do
      if not seen[name] then
        seen[name] = true
        table.insert(names, name)
      end
    end
  end
  return names
end

---Normalize a single agent name for case-insensitive allowlist matching.
---@param name string
---@return string
local function norm_name(name)
  return vim.trim(name):lower()
end

---Normalize a list of agent names into a lowercase set.
---@param names string[]
---@return table<string, boolean>
local function to_name_set(names)
  local set = {}
  for _, name in ipairs(names or {}) do
    if type(name) == "string" then
      local normalized = norm_name(name)
      if normalized ~= "" then set[normalized] = true end
    end
  end
  return set
end

---Normalize allowed_agents back to nil if every registered task/consult agent is enabled.
---@param cfg Hive.ChatAgentConfig
local function maybe_normalize_all_allowed(cfg)
  if cfg.allowed_agents == nil then return end
  local all_names = all_configurable_agent_names()
  for _, name in ipairs(all_names) do
    if not cfg.allowed_agents[norm_name(name)] then return end
  end
  cfg.allowed_agents = nil
end

---Drop empty config entry to keep state table tidy.
---@param bufnr number
local function prune_if_empty(bufnr)
  local cfg = M._configs[bufnr]
  if not cfg then return end
  if cfg.allowed_agents == nil and vim.tbl_isempty(cfg.model_overrides) then M._configs[bufnr] = nil end
end

---Get raw per-chat config table (or nil if untouched).
---@param bufnr number
---@return Hive.ChatAgentConfig|nil
function M.get(bufnr)
  if not bufnr then return nil end
  return M._configs[bufnr]
end

---Clear all config for a buffer (called on CodeCompanionChatClosed).
---@param bufnr number
function M.clear(bufnr)
  if not bufnr then return end
  M._configs[bufnr] = nil
end

---Clear all stored configs across all buffers (for tests).
function M.clear_all()
  M._configs = {}
end

---Reset allowed_agents and model_overrides for a chat back to defaults.
---@param bufnr number
function M.reset(bufnr)
  M.clear(bufnr)
end

---Check whether an agent is allowed by this chat's own allowed_agents filter
---(ignoring parent/agent.subagents intersection — use get_allowed_subagents for effective set).
---@param bufnr number
---@param agent_name string
---@return boolean
function M.is_agent_allowed(bufnr, agent_name)
  local cfg = bufnr and M._configs[bufnr]
  if not cfg or cfg.allowed_agents == nil then return true end
  if type(agent_name) ~= "string" then return false end
  return cfg.allowed_agents[norm_name(agent_name)] == true
end

---Set explicit allowed agents list for a chat, or nil to allow all.
---@param bufnr number
---@param names_or_nil string[]|nil
function M.set_allowed_agents(bufnr, names_or_nil)
  if not bufnr then return end
  if names_or_nil == nil then
    local cfg = M._configs[bufnr]
    if cfg then
      cfg.allowed_agents = nil
      prune_if_empty(bufnr)
    end
    return
  end

  local cfg = ensure_config(bufnr)
  cfg.allowed_agents = to_name_set(names_or_nil)
  maybe_normalize_all_allowed(cfg)
  prune_if_empty(bufnr)
end

---Toggle a single agent's enabled state for a chat.
---Initializes the allowlist with all currently registered task/consult agents on first toggle off,
---and normalizes back to nil when all registered task/consult agents are enabled again.
---@param bufnr number
---@param agent_name string
---@return boolean now_enabled
function M.toggle_agent(bufnr, agent_name)
  if not bufnr then return true end
  local cfg = ensure_config(bufnr)

  if cfg.allowed_agents == nil then
    cfg.allowed_agents = {}
    for _, name in ipairs(all_configurable_agent_names()) do
      cfg.allowed_agents[norm_name(name)] = true
    end
  end

  local key = norm_name(agent_name)
  local now_enabled = not (cfg.allowed_agents[key] == true)
  if now_enabled then
    cfg.allowed_agents[key] = true
  else
    cfg.allowed_agents[key] = nil
  end

  maybe_normalize_all_allowed(cfg)
  prune_if_empty(bufnr)
  return now_enabled
end

---Set or clear a per-agent model override for a chat.
---@param bufnr number
---@param agent_name string
---@param spec_or_nil Hive.ModelSpec|nil
function M.set_agent_model(bufnr, agent_name, spec_or_nil)
  if not bufnr or not agent_name then return end
  if spec_or_nil == nil then
    local cfg = M._configs[bufnr]
    if cfg then
      cfg.model_overrides[agent_name] = nil
      prune_if_empty(bufnr)
    end
    return
  end

  local cfg = ensure_config(bufnr)
  cfg.model_overrides[agent_name] = vim.deepcopy(spec_or_nil)
end

---Apply a single model spec to all registered task and consult agents in this chat.
---Materializes into per-agent entries so clearing one agent later leaves the rest intact.
---Passing nil clears all per-agent overrides for this chat.
---@param bufnr number
---@param spec_or_nil Hive.ModelSpec|nil
function M.set_all_models(bufnr, spec_or_nil)
  if not bufnr then return end
  if spec_or_nil == nil then
    local cfg = M._configs[bufnr]
    if cfg then
      cfg.model_overrides = {}
      prune_if_empty(bufnr)
    end
    return
  end

  local cfg = ensure_config(bufnr)
  cfg.model_overrides = {}
  for _, name in ipairs(all_configurable_agent_names()) do
    cfg.model_overrides[name] = vim.deepcopy(spec_or_nil)
  end
end

---Look up a per-agent model override for bufnr, walking up parent chats via hierarchy.
---@param bufnr number|nil
---@param agent_name string|nil
---@return Hive.ModelSpec|nil
function M.get_model_override(bufnr, agent_name)
  if not bufnr or not agent_name then return nil end

  local ok_h, hierarchy = pcall(require, "hive.agents.hierarchy")
  local cur = bufnr
  local visited = {}

  while cur and not visited[cur] do
    visited[cur] = true
    local cfg = M._configs[cur]
    if cfg and cfg.model_overrides and cfg.model_overrides[agent_name] ~= nil then
      return cfg.model_overrides[agent_name]
    end
    cur = (ok_h and type(hierarchy.get_parent) == "function") and hierarchy.get_parent(cur) or nil
  end

  return nil
end

---Resolve the effective allowed subagent/preset names for a chat buffer and tool kind.
---Intersects:
---  1. All registered subagents of `kind` ("task", "consult", "team", or "builder")
---  2. Active agent's allowlist on `bufnr`: `subagents` for "task"/"consult",
---     `team_presets` for "team", and none for "builder"
---  3. Chat-level `allowed_agents` restrictions on `bufnr` and its ancestors
---@param bufnr number|nil
---@param kind "task"|"consult"|"team"|"builder"
---@return string[] allowed
---@return boolean is_restricted
function M.get_allowed_subagents(bufnr, kind)
  local registry = require("hive.agents.registry")
  local candidates
  if kind == "consult" then
    candidates = registry.get_advisor_names()
  elseif kind == "team" then
    candidates = registry.get_team_names()
  elseif kind == "builder" then
    candidates = registry.get_builder_names()
  else
    candidates = registry.get_task_subagent_names()
  end

  local allowed_set = {}
  for _, name in ipairs(candidates) do
    allowed_set[name] = true
  end

  local is_restricted = false

  -- 1. Active agent's allowlist (`subagents` for task/consult; `team_presets` for team; none for builder)
  if bufnr and kind ~= "builder" then
    local ok_agents, agents = pcall(require, "hive.agents")
    local active_name = ok_agents and agents.active and agents.active(bufnr) or nil
    if active_name then
      local agent_def = (ok_agents and agents.get and agents.get(active_name)) or registry.get(active_name)
      if agent_def then
        local agent_list
        if kind == "team" then
          agent_list = agent_def.team_presets
        else
          agent_list = agent_def.subagents
        end
        if agent_list ~= nil then
          is_restricted = true
          local agent_allowed = to_name_set(agent_list)
          for name in pairs(allowed_set) do
            if not agent_allowed[norm_name(name)] then allowed_set[name] = nil end
          end
        end
      end
    end
  end

  -- 2. Chat-level allowed_agents across bufnr and ancestors
  if bufnr then
    local ok_h, hierarchy = pcall(require, "hive.agents.hierarchy")
    local cur = bufnr
    local visited = {}

    while cur and not visited[cur] do
      visited[cur] = true
      local cfg = M._configs[cur]
      if cfg and cfg.allowed_agents ~= nil then
        is_restricted = true
        for name in pairs(allowed_set) do
          if not cfg.allowed_agents[norm_name(name)] then allowed_set[name] = nil end
        end
      end
      cur = (ok_h and type(hierarchy.get_parent) == "function") and hierarchy.get_parent(cur) or nil
    end
  end

  local result = {}
  for name in pairs(allowed_set) do
    table.insert(result, name)
  end
  table.sort(result)
  return result, is_restricted
end

---Get enabled / total counts of configurable (task + consult + team + builder) agents for UI display.
---@param bufnr number|nil
---@return number enabled
---@return number total
---@return boolean is_restricted
function M.get_restriction_counts(bufnr)
  local all_names = all_configurable_agent_names()
  local total = #all_names
  local cfg = bufnr and M._configs[bufnr]

  if not cfg or cfg.allowed_agents == nil then return total, total, false end

  local enabled = 0
  for _, name in ipairs(all_names) do
    if cfg.allowed_agents[norm_name(name)] then enabled = enabled + 1 end
  end
  return enabled, total, true
end

return M
