# Configuration

Hive is configured through CodeCompanion's extension system:

```lua
{
  "olimorris/codecompanion.nvim",
  dependencies = { "bassamsdata/hive.nvim" },
  opts = {
    extensions = {
      hive = {
        enabled = true,
        opts = {
          -- All configuration goes here
        },
      },
    },
  },
}
```

## Full Default Configuration

```lua
{
  modules = {
    spinner = { enabled = true },
    notify = { enabled = true },
    tools = { enabled = true },
    agents = { enabled = true },
  },

  debug = {
    enabled = true,
  },

  agents = {
    keymap = {
      prefix = "]",
      agent_switch = { modes = { n = { "]o", "]A" } }, desc = "Switch agent" },
      agent_cycle = { modes = { n = "<Tab>" }, desc = "Cycle to next agent" },
      agent_manager = { modes = { n = { "gA", "]a" } }, desc = "Toggle agent manager" },
      next_subagent = { modes = { n = "]s" }, desc = "Next subagent" },
      prev_subagent = { modes = { n = "[s" }, desc = "Previous subagent" },
      parent_agent = { modes = { n = "]p" }, desc = "Parent agent" },
      list_subagents = { modes = { n = { "]S", "]l" } }, desc = "List subagents" },
      todo_viewer = { modes = { n = "]T" }, desc = "View task list" },
      todo_split = { modes = { n = "]t" }, desc = "Toggle split task list" },
      subagent_model = { modes = { n = { "gm", "]m" } }, desc = "Configure subagents & models" },
      inherit_approval = { modes = { n = { "gts" } }, desc = "Toggle approval mode inheritance for subagents" },
      approve_blueprints = { modes = { n = "]c" }, desc = "Review pending agent blueprints" },
      hive_keymap_help = { modes = { n = "]?" }, desc = "Hive keymap reference" },
    },
    small_model = nil,
    big_model = nil,
    confirm_expensive_models = { "claude-opus*" },
    definitions = {},
    model_prompts = {},
    disabled = {},
    default_task_subagent = "explorer",
    load_from_dir = nil,
    load_cwd_agents = true,
  },

  tools = {
    task = { enabled = true },
    consult = { enabled = true },
    team = { enabled = true },
    build_agent = { enabled = true },
    propose_agents = { enabled = true },
    team_coalesce_ms = 250,
    enter_plan_mode = { enabled = true },
    write_plan_file = { enabled = true },
    read_plan_file = { enabled = true },
    exit_plan_mode = { enabled = true },
    list_directory = { enabled = true },
    todowrite = { enabled = true },
    todoread = { enabled = true },
    -- Unified team worker tools (shared by team presets and swarm compat)
    claim_task = { enabled = true },
    complete_task = { enabled = true },
    block_task = { enabled = true },
    release_task = { enabled = true },
    lock_file = { enabled = true },
    unlock_file = { enabled = true },
    send_message = { enabled = true },
    get_team_status = { enabled = true },
    complete_team_task = { enabled = true },
    block_team_task = { enabled = true },
    send_team_update = { enabled = true },
    -- Legacy swarm compatibility tools
    swarm = { enabled = true },
    send_update = { enabled = true },
    send_to_peer = { enabled = true },
    read_messages = { enabled = true },
    get_swarm_status = { enabled = true },
    async_delivery = false,
    interrupt_grace_ms = 120000,
    grace_rearm_debounce_ms = 10000,
    child_max_duration_ms = 0,
    approval_inherit = false,
    status = {
      scroll_to_show = true,
      scroll_cursor_distance = 10,
    },
  },
}
```

## Overriding Keymaps

Override a single keymap:

```lua
agents = {
  keymap = {
    agent_switch = { modes = { n = "<leader>as" } },
  },
}
```

Change the prefix — all prefix-derived keymaps update automatically:

```lua
agents = {
  keymap = {
    prefix = "s", -- ]s becomes ss, ]t becomes st, etc.
  },
}
```

## Model Configuration

Models are resolved for `task` subagents, `consult` advisors, `team` presets, and `builder` (`agent_builder`) in the following priority order:

1. **Per-chat override** set via the interactive agent picker (`gm` / `]m`) — inherited down the spawned subagent/team tree.
2. **Per-agent definition / Markdown frontmatter** (`adapter`, `model`, `reasoning_effort`).
3. **Legacy global fallback** (`small_model` / `big_model` in config or `vim.g.HIVE_SMALL_MODEL` / `vim.g.HIVE_BIG_MODEL`). `team` presets and `agent_builder` use `small_model`; `consult` advisors use `big_model`.
4. **Parent chat** adapter and model.

Configure per-agent defaults in `agents.definitions` (or in `.md` frontmatter):

```lua
agents = {
  definitions = {
    explorer = {
      adapter = "openai",
      model = "gpt-5-mini",
      reasoning_effort = "low",
    },
    sage = {
      adapter = "openrouter",
      model = "anthropic/claude-opus-4",
      reasoning_effort = "high",
    },
    generic = {
      subagents = { "explorer", "analyzer" },
      team_presets = { "implementer", "tester" },
    },
  },
}
```

## Team & Agent Builder Options

- `tools.team` / `tools.build_agent` / `tools.propose_agents`: Enable or disable team orchestration (`team`), specialist blueprint assembly (`build_agent`), and `agent_builder`'s proposal submission tool (`propose_agents`).
- `tools.team_coalesce_ms` (default `250`): Coalesce window in milliseconds for batching non-urgent `<team_events>` deliveries to the leader chat. Urgent events (blockers, questions, failures, shutdown) flush immediately.
- `agents.keymap.approve_blueprints` (default `]c`): Opens the queued blueprint approval picker (also accessible via `:Hive approve` or Chat Hub `gA`).
- **Unified Team Worker Tools**: `claim_task`, `complete_task`, `block_task`, `release_task`, `lock_file`, `unlock_file`, `send_message`, `get_team_status` (plus legacy aliases `complete_team_task`, `block_team_task`, `send_team_update`) can be toggled under `tools`.

## Agent Frontmatter Fields

In addition to `type`, `tools`, `permissions`, `adapter`, `model`, `reasoning_effort`, and `subagents`, Markdown agent definitions (`.md` YAML frontmatter) and `agents.definitions` support:

- `team_presets` (`string[]`): Allowlist of `team` preset names a primary agent may spawn (`nil` = unrestricted, `[]` = none).
- `is_team` (`boolean`): Marks a `subagent` definition as a `team` preset (selectable by `team` and listed under `team` in `gm`).
- `is_builder` (`boolean`): Marks a `subagent` definition as a blueprint builder (used by `build_agent` and listed under `builder` in `gm`).
- `skills` (`string[]`): List of skill names from `codecompanion-agentskills.nvim` (`codecompanion._extensions.agentskills`) to attach to the agent's chat context (`<editor_context>skill:...`).

Legacy global fallback overrides are still supported:

```lua
vim.g.HIVE_SMALL_MODEL = "openai/gpt-4.1-mini"
vim.g.HIVE_BIG_MODEL = "openai/o3"
```

Or at runtime:

```vim
:Hive model small openai/gpt-4.1-mini
:Hive model big openai/o3
```

## Disabling Features

Disable individual tools or modules:

```lua
{
  tools = {
    swarm = { enabled = false },
  },
  spinner = {
    window = { enabled = false },
  },
}
```

## Full Reference

See [`lua/hive/config.lua`](https://github.com/bassamsdata/hive.nvim/blob/main/lua/hive/config.lua) for the complete configuration with all options and type annotations.
