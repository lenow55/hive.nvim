# Keymaps

All keymaps are active in CodeCompanion chat buffers. Press `]?` to see the full reference inside Neovim.

## Chat Buffer Keymaps

All keymaps are configurable through `agents.keymap` in the [config](/reference/config). The default prefix is `]`.

### Agent Controls

| Keymap | Name | Description |
|--------|------|-------------|
| `]o` / `]A` | `agent_switch` | Open agent picker |
| `<Tab>` | `agent_cycle` | Cycle to next agent |
| `gA` / `]a` | `agent_manager` | Toggle agent manager sidebar |

### Navigation

| Keymap | Name | Description |
|--------|------|-------------|
| `]s` | `next_subagent` | Jump to next subagent chat |
| `[s` | `prev_subagent` | Jump to previous subagent chat |
| `]p` | `parent_agent` | Jump to parent agent chat |
| `]S` / `]l` | `list_subagents` | List all subagents (picker) |

### Tools

| Keymap | Name | Description |
|--------|------|-------------|
| `]T` | `todo_viewer` | View task list (floating window) |
| `]t` | `todo_split` | Toggle task list (split) |
| `gm` / `]m` | `subagent_model` | Configure subagents & models (per-chat picker) |
| `]c` | `approve_blueprints` | Review pending agent blueprints (also `:Hive approve`) |
| `gts` | `inherit_approval` | Toggle approval mode inheritance for subagents |

### Debug

| Keymap | Name | Description |
|--------|------|-------------|
| `]?` | `hive_keymap_help` | Hive keymap reference |

## Agent Manager Keymaps

These are active in the agent manager sidebar (`gA`):

| Key | Action |
|-----|--------|
| `j` / `k` | Navigate up/down |
| `<CR>` | Open selected chat |
| `x` | Close selected chat |
| `f` | Toggle fold |
| `R` | Refresh |
| `q` | Close sidebar |

## Todo Viewer Keymaps

These are active in the floating todo viewer (`]T`):

| Key | Action |
|-----|--------|
| `q` / `<Esc>` / `<CR>` | Close viewer |
| `R` | Refresh |

## Subagent & Model Picker Keymaps

These are active inside the `snacks.picker` opened by `gm` / `]m` (covering `task`, `consult`, `team`, and `builder` agents):

| Key | Action |
|-----|--------|
| `<Space>` / `<CR>` | Toggle agent availability for this chat |
| `<Tab>` / `<S-Tab>` | Multi-select agents for batch toggle or model override |
| `m` / `<M-m>` | Set adapter, model & reasoning effort for agent(s) |
| `p` / `<M-p>` | Switch all agents (`task`/`consult`/`team`/`builder`) to current chat model (1 keypress) |
| `M` / `<M-a>` | Pick one adapter, model & reasoning effort for all agents |
| `x` / `<M-x>` | Clear model override for agent(s) |
| `r` / `<M-r>` | Reset all restrictions and model overrides for this chat |
| `/` | Fuzzy search agents |
| `q` / `<Esc>` | Close picker |

## Blueprint Approval Queue Keymaps (`]c` / `:Hive approve`)

These are active inside the `snacks.picker` opened by `]c` (or `:Hive approve`) when reviewing pending `build_agent` proposals:

| Key | Action |
|-----|--------|
| `<Space>` | Toggle tool or tool group in blueprint |
| `<Tab>` | Multi-select tools/groups for batch toggle |
| `s` / `<M-s>` | Open skills checklist (`codecompanion-agentskills.nvim`) |
| `m` / `<M-m>` | Override adapter, model & reasoning effort for blueprint |
| `a` / `<CR>` / `<M-a>` | Approve and freeze blueprint (`bp_N`) |
| `x` / `R` / `<M-x>` | Reject blueprint (prompts for optional reason) |
| `q` / `<Esc>` | Defer decision (leave pending in queue) |

## Changing the Prefix

Set `prefix` in your config to change all prefix-derived keymaps at once:

```lua
agents = {
  keymap = {
    prefix = "s", -- ]s → ss, ]t → st, ]p → sp, etc.
  },
}
```

Keymaps with `g` prefixes (like `gA`) are independent of the prefix setting. Override them individually if needed.
