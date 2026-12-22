local M = {}

---@class Hive.KeymapEntry
---@field modes table<string, string|string[]>
---@field desc string

---Build default keymap table with given prefix
---@param p string prefix character
---@return table<string, Hive.KeymapEntry|string>
local function _default_keymaps(p)
  return {
    prefix = p,
    -- stylua: ignore start 
    agent_switch     = { modes = { n = { p .. "o", p .. "A" } }, desc = "Switch agent" },
    agent_cycle      = { modes = { n = "<Tab>" },  desc               = "Cycle to next agent" },
    agent_manager    = { modes = { n = { "gA",     p .. "a" } }, desc = "Toggle agent manager" },
    next_subagent    = { modes = { n = p .. "s" }, desc               = "Next subagent" },
    prev_subagent    = { modes = { n = "[s" },     desc               = "Previous subagent" },
    parent_agent     = { modes = { n = p .. "p" }, desc               = "Parent agent" },
    list_subagents   = { modes = { n = { p .. "S", p .. "l" } }, desc = "List subagents" },
    todo_viewer      = { modes = { n = p .. "T" }, desc               = "View task list" },
    todo_split       = { modes = { n = p .. "t" }, desc               = "Toggle split task list" },
    subagent_model   = { modes = { n = p .. "m" }, desc               = "Configure subagents & models" },
    inherit_approval   = { modes = { n = { "gts" } }, desc             = "Toggle approval mode inheritance for subagents" },
    approve_blueprints = { modes = { n = p .. "c" },  desc             = "Review pending agent blueprints" },
    hive_keymap_help   = { modes = { n = p .. "?" },  desc             = "Hive keymap reference" },
    -- stylua: ignore end
  }
end

---@class Hive.Config
---@field modules table<string, { enabled: boolean }>
---@field spinner table Spinner configuration
---@field tools table<string, { enabled: boolean, opts?: table } | boolean | number> Tool configurations. Besides per-tool entries, supports tool-level options: `async_delivery` (boolean), `interrupt_grace_ms` (number), `grace_rearm_debounce_ms` (number), `child_max_duration_ms` (number), `approval_inherit` (boolean), `team_coalesce_ms` (number).
---@field agents Hive.AgentsConfig Agent system configuration
---@field sys_notify Hive.SysNotifyConfig System notification configuration
---@field debug? Hive.DebugConfig Debug logging configuration

---@class Hive.SysNotifyConfig
---@field enabled boolean Enable system notifications
---@field only_when_unfocused boolean Only show notifications when Neovim is unfocused
---@field notify_on table<string, boolean> Which events to notify on (e.g., completed
---@field title string Notification title
---@field fallback boolean Whether to fallback to vim.notify if system notifications fail

---@class Hive.AgentsConfig
---@field keymap? table<string, Hive.KeymapEntry|string> Keymap configuration. Keys are keymap names, values are { modes, desc } entries. 'prefix' is a string.
---@field picker? table<string, { keys?: table<string, string|string[]|boolean|{ list?: string|string[]|boolean, input?: string|string[]|boolean }>, win?: table }> Keymap configuration for Hive snacks.picker UIs (model_picker, blueprint_review, skills_picker).
---@field definitions? table<string, Hive.Agent> Custom agent definitions
---@field load_from_dir? string Directory to load agents from markdown files
---@field load_cwd_agents? boolean Load agents from .codecompanion/agents under current working directory
---@field disabled string[] Names of built-in agents to remove (e.g. {'explorer','general','analyzer','sage','reviewer','security','performance'}). Markdown agents from load_from_dir are not affected unless they share a name.
---@field default_task_subagent string Subagent name used when the task tool is called without a valid subagent_type. Must be one of the enabled task subagents.
---@field small_model? string Model for subagents. Format: "adapter/model" or "adapter/provider/model". If nil, inherits from parent chat. Can be overridden by vim.g.HIVE_SMALL_MODEL
---@field big_model? string Model for consultant agents. Format: "adapter/model" or "adapter/provider/model". If nil, inherits from parent chat. Can be overridden by vim.g.HIVE_BIG_MODEL
---@field model_prompts? table<string, table<string, string|fun(chat: table): string>> Per-agent model-specific system prompts. Outer key is agent name, inner key is model substring.

---@class Hive.DebugConfig
---@field enabled boolean Write debug logs to file

---@type Hive.Config
M.defaults = {
  modules = {
    spinner = { enabled = true },
    notify = { enabled = true },
    tools = { enabled = true },
    agents = { enabled = true },
  },

  debug = {
    enabled = true,
  },

  spinner = {
    spinner = {
      frames = "moon",
      interval = 120,
    },
    display = {
      show_model = true,
      show_tool_name = false,
      show_tool_status = true,
      show_timestamps = true,
      completion_display_time = 3000,
    },
    window = {
      max_width_percent = 0.35,
      blend = 100,
      right_offset = 1,
      enabled = true,
    },
    winbar = {
      enabled = true,
      format = "model_adapter",
    },
  },

  sys_notify = {
    enabled = true,
    only_when_unfocused = true,
    notify_on = {
      completed = true,
      error = true,
      cancelled = false,
      question = true,
      approval = true,
    },
    title = "Hive",
    fallback = true,
  },

  tools = {
    task = { enabled = true },
    -- Deliver task batch results as separate messages when the parent chat is
    -- idle, instead of blocking the tool call until the batch finishes.
    async_delivery = false,
    -- Grace window (ms) a task batch gives an interrupted child (stopped by
    -- the user, or an API/network error) to be resumed, in async mode. The
    -- child can be re-submitted within this window; if not, it is reported
    -- as a failure ("not resumed"). 0 = disabled (the error is delivered
    -- immediately, legacy behavior).
    interrupt_grace_ms = 120000,
    -- Debounce (ms) for the "user is typing in the child chat" grace
    -- re-arm (InsertCharPre). InsertEnter re-arms immediately. The LLM's
    -- own streaming writes are NOT user activity and never re-arm.
    -- 0 = no debounce (every typed char re-arms).
    grace_rearm_debounce_ms = 10000,
    -- Hard cap (ms) for a single working session of a task/consult child.
    -- Not an idle detector: the timer starts at spawn and is only restarted
    -- on a user resume (out of the grace window) — tool activity does NOT
    -- reset it. 0 = disabled (no timer; a hung child must be stopped
    -- manually, which goes through the grace window).
    child_max_duration_ms = 0,
    -- Default initial state for per-chat approval-mode inheritance (`ask`/`auto`/`yolo`)
    -- on new non-child chats. Toggleable per chat via `gts` (`inherit_approval`).
    -- While enabled on a chat, newly spawned `task`/`consult` subagents inherit
    -- the parent's effective mode and any parent mode change (`gty`/`gtx`/API)
    -- live-syncs to running `task`/`consult` descendants.
    -- Default false = inheritance is disabled per chat until toggled on with `gts`.
    approval_inherit = false,
    consult = { enabled = true },
    team = { enabled = true },
    build_agent = { enabled = true },
    propose_agents = { enabled = true },
    -- Coalesce window (ms) for batching non-urgent `<team_events>` deliveries to the leader chat.
    team_coalesce_ms = 250,
    enter_plan_mode = { enabled = true },
    write_plan_file = { enabled = true },
    read_plan_file = { enabled = true },
    exit_plan_mode = { enabled = true },
    list_directory = { enabled = true },
    todowrite = { enabled = true },
    todoread = { enabled = true },
    -- [[ Swarm Tools ]]
    swarm = { enabled = true },
    claim_task = { enabled = true },
    complete_task = { enabled = true },
    release_task = { enabled = true },
    lock_file = { enabled = true },
    unlock_file = { enabled = true },
    send_update = { enabled = true },
    send_to_peer = { enabled = true },
    read_messages = { enabled = true },
    get_swarm_status = { enabled = true },
    -- [[ Team Tools ]]
    block_task = { enabled = true },
    send_message = { enabled = true },
    complete_team_task = { enabled = true },
    block_team_task = { enabled = true },
    send_team_update = { enabled = true },
    get_team_status = { enabled = true },
    status = {
      scroll_to_show = true,
      scroll_cursor_distance = 10, -- lines from bottom to trigger scroll
    },
  },

  agents = {
    keymap = _default_keymaps("]"),

    -- Configurable keymaps for Hive snacks.picker UIs.
    -- Each action accepts:
    --   "k"                           -> list key only
    --   { "k1", "k2" }                -> multiple list keys
    --   { list = "k", input = "<C-k>" } -> list and/or input keys (use false to disable either)
    --   false                         -> disable action keymap completely
    -- Optional `win = { list = { keys = ... }, input = { keys = ... } }` merges raw snacks.picker overrides.
    picker = {
      model_picker = {
        keys = {
          toggle_agent = { list = { "<Space>", "<CR>" }, input = "<CR>" },
          set_model = { list = "m" },
          all_to_chat_model = { list = "p" },
          set_model_for_all = { list = "M" },
          clear_override = { list = "x" },
          reset_chat = { list = "r" },
        },
        win = nil,
      },
      blueprint_review = {
        keys = {
          toggle_tool = { list = "<Space>" },
          select_next = { list = "<Tab>" },
          toggle_skills = { list = "s" },
          override_model = { list = "m" },
          approve = { list = { "<CR>", "a" }, input = "<CR>" },
          reject = { list = { "x", "R" } },
          defer = { list = { "q", "<Esc>" }, input = "<Esc>" },
        },
        win = nil,
      },
      skills_picker = {
        keys = {
          toggle_skill = { list = "<Space>" },
          select_next = { list = "<Tab>" },
          done = { list = { "<CR>", "a", "q", "<Esc>" }, input = { "<CR>", "<Esc>" } },
        },
        win = nil,
      },
    },

    -- Model for subagents/primary agents. Format: "adapter/model" or "adapter/provider/model"
    -- Examples:
    --   "openai/gpt-4o-mini"          -> adapter: openai, model: gpt-4o-mini
    --   "anthropic/claude-sonnet-4"   -> adapter: anthropic, model: claude-sonnet-4
    -- If nil, agents inherit adapter/model from parent chat.
    -- Can be overridden at runtime via vim.g.HIVE_SMALL_MODEL or vim.g.HIVE_BIG_MODEL
    -- Or interactively via :Hive model small/big <spec>
    small_model = nil,
    big_model = nil,

    -- Model patterns that trigger a confirmation dialog before spawning subagents.
    -- Prevents accidental high-cost usage when parent chat uses an expensive model.
    -- Patterns are glob-like: * matches any chars, ? matches single char.
    -- Formats:
    --   "adapter/model*" - match specific adapter (e.g., "copilot/gpt*")
    --   "model*" - match any adapter with this model (e.g., "claude-opus*")
    --   "*/model*" - explicitly match any adapter
    confirm_expensive_models = { "claude-opus*" },

    -- Override built-in agents or add custom ones
    -- Built-in agents: build, plan (primary), explorer, general, analyzer (subagents)
    definitions = {},

    -- Model-specific system prompts per agent.
    -- When the chat uses a model matching a substring key, the corresponding prompt
    -- completely replaces the agent's default system_prompt.
    -- Outer key = agent name, inner key = model name substring (case-insensitive).
    -- Value = string or function(chat) -> string.
    -- Example:
    --   model_prompts = {
    --     build = {
    --       ["gpt"] = "You are a coding agent optimized for OpenAI models...",
    --       ["qwen"] = function(chat) return "Custom prompt for Qwen..." end,
    --     },
    --   }
    -- The default (claude) prompt is the one defined in each agent's system_prompt field.
    model_prompts = {},

    -- Names of built-in agents to remove from the registry (upsert-only
    -- sync never deletes, so this is the explicit removal path).
    -- Markdown agents from load_from_dir are not affected unless they
    -- share a name with a disabled agent.
    disabled = {},

    -- Subagent name used when the task tool is called without a valid
    -- subagent_type. Must be one of the enabled task subagents; if it is
    -- not, the first enabled task subagent is used (with a warning).
    default_task_subagent = "explorer",

    load_from_dir = nil,
    load_cwd_agents = true,
  },
}

---@type Hive.Config
M.config = vim.deepcopy(M.defaults)

---Merge user config with defaults
---@param user_opts table?
---@return Hive.Config
function M.setup(user_opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user_opts or {})

  local user_keymap = user_opts and user_opts.agents and user_opts.agents.keymap
  if user_keymap then
    if user_keymap.prefix and user_keymap.prefix ~= "]" then
      local new_defaults = _default_keymaps(user_keymap.prefix)
      M.config.agents.keymap = vim.tbl_deep_extend("force", new_defaults, user_keymap)
    end
    for name, entry in pairs(user_keymap) do
      if type(entry) == "table" and entry.modes and M.config.agents.keymap[name] then
        M.config.agents.keymap[name] = vim.tbl_deep_extend("force", M.config.agents.keymap[name] --[[@as table]], entry)
        M.config.agents.keymap[name].modes = entry.modes
      end
    end
  end

  return M.config
end

---Get current config
---@return Hive.Config
function M.get()
  return M.config
end

---Check if a module is enabled
---@param module_name string
---@return boolean
function M.is_module_enabled(module_name)
  local module_config = M.config.modules[module_name]
  if module_config == nil then return false end
  if type(module_config) == "boolean" then return module_config end
  return module_config.enabled ~= false
end

---Get the keymap prefix for chat keymaps
---@return string
function M.keymap_prefix()
  local agents = M.config.agents
  local km = agents and agents.keymap
  local prefix = km and km.prefix
  if type(prefix) == "string" then return prefix end
  return "]"
end

---Get resolved modes for a keymap name
---@param name string
---@return table|nil
function M.keymap_modes(name)
  local km = M.config.agents and M.config.agents.keymap and M.config.agents.keymap[name]
  if type(km) == "table" and km.modes then return km.modes end
  return nil
end

---Get resolved picker configuration by name
---@param name "model_picker"|"blueprint_review"|"skills_picker"
---@return table|nil
function M.picker_config(name)
  local picker = M.config.agents and M.config.agents.picker
  if type(picker) == "table" and picker[name] then return picker[name] end
  local def_picker = M.defaults.agents and M.defaults.agents.picker
  return def_picker and def_picker[name] or nil
end

return M
