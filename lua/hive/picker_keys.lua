-- Configurable keymap resolver for Hive's snacks.picker UIs
-- Translates action-based user config (agents.picker.<name>.keys + optional .win)
-- into snacks.picker list/input keymaps, dynamic title hints, and keymap_help entries.

local fmt = string.format

local M = {}

---@class Hive.PickerActionSpec
---@field action string Config key under agents.picker.<name>.keys
---@field snacks_action? string Action name in snacks.picker (defaults to `action`)
---@field desc string Human-readable description
---@field hint? string Short label shown in picker title (omit to hide from title)
---@field input_mode? string|string[] Vim modes for input window bindings (default { "n", "i" })

---@type table<string, { group: string, specs: Hive.PickerActionSpec[] }>
M.SPECS = {
  model_picker = {
    group = "Picker: Agents",
    specs = {
      { action = "toggle_agent", desc = "Toggle agent availability", hint = "toggle" },
      { action = "set_model", desc = "Set model for agent(s)", hint = "model" },
      { action = "all_to_chat_model", desc = "Switch all agents to current chat model", hint = "all→chat" },
      { action = "set_model_for_all", desc = "Pick one model for all agents", hint = "all pick" },
      { action = "clear_override", desc = "Clear model override for agent(s)", hint = "clear" },
      { action = "reset_chat", desc = "Reset all overrides & restrictions", hint = "reset" },
    },
  },
  blueprint_review = {
    group = "Picker: Blueprint",
    specs = {
      { action = "toggle_tool", desc = "Toggle tool/group", hint = "toggle" },
      { action = "select_next", snacks_action = "select_and_next", desc = "Select item for multi-toggle" },
      { action = "toggle_skills", desc = "Toggle skills", hint = "skills" },
      { action = "override_model", desc = "Override model / reasoning", hint = "model" },
      { action = "approve", desc = "Approve & freeze blueprint", hint = "approve" },
      { action = "reject", desc = "Reject blueprint", hint = "reject" },
      { action = "defer", desc = "Defer (decide later)", hint = "defer", input_mode = { "n" } },
    },
  },
  skills_picker = {
    group = "Picker: Skills",
    specs = {
      { action = "toggle_skill", desc = "Toggle skill", hint = "toggle" },
      { action = "select_next", snacks_action = "select_and_next", desc = "Select skill for multi-toggle" },
      { action = "done", desc = "Apply skills and return", hint = "back", input_mode = { "n", "i" } },
    },
  },
}

---@param val any
---@return string[]
local function normalize_key_list(val)
  if val == nil or val == false then return {} end
  if type(val) == "string" then
    return val ~= "" and { val } or {}
  end
  if type(val) == "table" and vim.islist(val) then
    local out = {}
    for _, k in ipairs(val) do
      if type(k) == "string" and k ~= "" then table.insert(out, k) end
    end
    return out
  end
  return {}
end

---@param binding any
---@return string[] list_lhs, string[] input_lhs
local function normalize_binding(binding)
  if binding == nil or binding == false then return {}, {} end
  if type(binding) == "string" then return normalize_key_list(binding), {} end
  if type(binding) == "table" then
    if vim.islist(binding) then return normalize_key_list(binding), {} end
    return normalize_key_list(binding.list), normalize_key_list(binding.input)
  end
  return {}, {}
end

---Resolve configured keymaps, dynamic title hints, and help entries for a Hive snacks.picker.
---@param picker_name "model_picker"|"blueprint_review"|"skills_picker"
---@return { list_keys: table, input_keys: table, hints: string, entries: table[] }
function M.resolve(picker_name)
  local hive_config = require("hive.config")
  local def = M.SPECS[picker_name]
  if not def then
    return { list_keys = {}, input_keys = {}, hints = "", entries = {} }
  end

  local cfg = hive_config.picker_config(picker_name) or {}
  local user_keys = cfg.keys or {}

  local list_keys = {}
  local input_keys = {}
  local hint_parts = {}
  local entries = {}

  for _, spec in ipairs(def.specs) do
    local list_lhs, input_lhs = normalize_binding(user_keys[spec.action])
    local target_action = spec.snacks_action or spec.action

    for _, lhs in ipairs(list_lhs) do
      list_keys[lhs] = { target_action, desc = spec.desc }
    end
    for _, lhs in ipairs(input_lhs) do
      input_keys[lhs] = { target_action, mode = spec.input_mode or { "n", "i" }, desc = spec.desc }
    end

    if spec.hint then
      local primary = list_lhs[1] or input_lhs[1]
      if primary then
        table.insert(hint_parts, fmt("%s %s", primary, spec.hint))
      end
    end

    if #list_lhs > 0 or #input_lhs > 0 then
      local help_keys = {}
      for _, lhs in ipairs(list_lhs) do
        table.insert(help_keys, "list:" .. lhs)
      end
      for _, lhs in ipairs(input_lhs) do
        table.insert(help_keys, "input:" .. lhs)
      end
      table.insert(entries, {
        keys = help_keys,
        description = spec.desc,
        group = def.group,
      })
    end
  end

  -- Apply optional raw snacks.picker win overrides (supports `false` to disable snacks defaults)
  local raw_win = cfg.win
  if type(raw_win) == "table" then
    if type(raw_win.list) == "table" and type(raw_win.list.keys) == "table" then
      for lhs, rhs in pairs(raw_win.list.keys) do
        list_keys[lhs] = rhs
      end
    end
    if type(raw_win.input) == "table" and type(raw_win.input.keys) == "table" then
      for lhs, rhs in pairs(raw_win.input.keys) do
        input_keys[lhs] = rhs
      end
    end
  end

  return {
    list_keys = list_keys,
    input_keys = input_keys,
    hints = table.concat(hint_parts, " | "),
    entries = entries,
  }
end

---Collect keymap_help entries for all Hive snacks pickers.
---@return table[]
function M.get_help_entries()
  local all = {}
  for _, name in ipairs({ "model_picker", "blueprint_review", "skills_picker" }) do
    local resolved = M.resolve(name)
    for _, entry in ipairs(resolved.entries) do
      table.insert(all, entry)
    end
  end
  return all
end

return M
