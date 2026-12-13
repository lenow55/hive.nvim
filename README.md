# Hive.nvim

A multi-agent system for Neovim with parallel subagent orchestration and extended tooling, built on [codecompanion.nvim](https://github.com/olimorris/codecompanion.nvim) for long-running, autonomous coding workflows.




https://github.com/user-attachments/assets/fc161d5d-71a5-42cb-a9ce-e8a59fbbc9f5


Screenshot showing subagents + task list + spinner
 <img width="765" height="950" alt="Screenshot 2026-04-02 at 11 09 34 PM" src="https://github.com/user-attachments/assets/4608818a-cbad-47e2-af61-bac50c6f6779" />


Requires Neovim >= 0.11 and a working codecompanion.nvim installation.

## Features

- **Multi-agent system** — role-based agents (build, plan) with tool isolation, parallel subagent delegation, and expert advisor consultations
- **Extended tools** — task delegation, consult, plan workflow, todo tracking, directory listing, and swarm orchestration (while using CodeCompanion's built-in `run_command`, `get_diagnostics`, `grep_search`, and `ask_questions` directly)
- **Spinner and notifications** for long-running operations

## Installation

Using `lazy.nvim`:

```lua
{
  "olimorris/codecompanion.nvim",
  dependencies = {
    "bassamsdata/hive.nvim",
  },
}
```

Using built-in `vim.pack` (Neovim 0.12+):

```lua
vim.pack.add({
  "https://github.com/olimorris/codecompanion.nvim",
  "https://github.com/bassamsdata/hive.nvim",
})
```

For either installation method, enable Hive in your CodeCompanion setup:

```lua
require("codecompanion").setup({
  extensions = {
    hive = {
      enabled = true,
      opts = {
        -- your config overrides here
      },
    },
  },
})
```

## Agents

The agent system provides structured tool access through named agents. Each agent defines which tools are available, what actions are permitted, and carries its own system prompt.

### Primary Agents

These are the agents you interact with directly in the chat buffer.

**build** -- Autonomous coding agent with full tool access. Can read, write, and delete files, run shell commands, spawn subagents, and consult advisors. This is the default agent for implementation work.

**plan** -- Read-only research agent. Can explore the codebase and delegate to subagents but cannot modify files or run commands. Use it for analysis, planning, and investigation before committing to changes.

Switch between agents with `]o` (select) or `<Tab>` (cycle).

### Subagents

Subagents are fire-and-forget workers spawned by the primary agent through the task tool. They run in isolated chat sessions, complete their work, and return results to the parent. The user can navigate to subagent chats to inspect their progress.

**explorer** -- Fast codebase exploration. Read-only. Uses file search, grep, directory listing, and file reading in parallel.

**general** -- Multi-step research with command execution. Can run shell commands for information gathering (git log, test output) but cannot modify files.

**analyzer** -- Code analysis and diagnostics. Runs LSP diagnostics, reads code, and produces structured reports on errors, warnings, and code quality.

Subagents can run in parallel. The parent agent can spawn multiple subagents simultaneously and receive consolidated results.

### Advisors

Advisors are specialized subagents spawned through the consult tool. They provide expert opinions and return to the parent with recommendations.

**sage** -- Strategic and architectural guidance. For complex decisions, unfamiliar patterns, or when you need a second opinion.

**reviewer** -- Code review. Gets feedback on correctness, maintainability, and patterns after completing implementation.

**security** -- Security analysis. For authentication, authorization, input validation, and data protection concerns.

**performance** -- Performance optimization. For bottlenecks, scaling decisions, and efficiency improvements.

### Custom Agents via Markdown

Define custom agents as markdown files with YAML frontmatter. Place them in `.codecompanion/agents/` in your project root, in `~/.config/nvim/codecompanion/agents/` for global agents, or in a custom directory via `agents.load_from_dir`.

Each agent can declare its own `adapter`, `model`, `reasoning_effort`, and `subagents` allowlist:

```markdown
---
name: generic
type: subagent
description: Multi-step worker with scoped delegation
adapter: openrouter
model: anthropic/claude-sonnet-4
reasoning_effort: low
subagents:
  - explorer
  - analyzer
tools:
  - read_file
  - grep_search
  - file_search
  - task
permissions:
  can_spawn_subagents: true
  can_edit_files: false
  can_run_commands: false
opts:
  include_default_system_prompt: false
  include_tools_system_prompt: true
  hidden: true
  auto_submit_errors: true
  auto_submit_success: true
---

Your system prompt goes here as markdown content.
```

- `adapter` / `model`: per-agent CodeCompanion adapter and model ID (multi-slash IDs like OpenRouter's `anthropic/claude-sonnet-4` are preserved verbatim). If `model` is set without `adapter`, the parent chat's adapter is inherited.
- `reasoning_effort`: unified reasoning effort (`none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`). Mapped automatically to each CodeCompanion adapter's schema key (`reasoning.effort`, `reasoning_effort`, `thinking_level`) and ignored automatically when the model/adapter does not support reasoning.
- `subagents`: allowlist of `task`/`consult` subagent names this agent is permitted to spawn (enforced in both the per-chat tool schema and at runtime, preventing recursive loops such as `generic → task(generic)`). Omit `subagents` (or leave `subagents:` blank) for no restriction; set `subagents: []` to disallow spawning any subagents.

### Model Configuration & Per-Chat Agent Picker

Models for `task` subagents and `consult` advisors are resolved in the following priority order:

1. **Per-chat override** set in the interactive agent picker (`gm` / `]m`) — inherited down the spawned subagent tree.
2. **Per-agent definition / Markdown frontmatter** (`adapter`, `model`, `reasoning_effort`).
3. **Legacy global fallback** (`agents.small_model` / `agents.big_model` or `vim.g.HIVE_SMALL_MODEL` / `vim.g.HIVE_BIG_MODEL`).
4. **Parent chat** adapter and model.

Configure per-agent defaults in Lua under `agents.definitions` (or in `.md` frontmatter):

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
  },
  -- Optional legacy global fallbacks:
  small_model = nil,
  big_model = nil,
  confirm_expensive_models = { "claude-opus*", "gpt-5*" },
}
```

Press `gm` or `]m` in any CodeCompanion chat buffer to open the per-chat **Subagent & Model Picker** (uses `snacks.picker` when installed, with a `vim.ui.select` fallback). All `task` and `consult` agents are enabled by default; from the picker you can:

| Key | Action |
|-----|--------|
| `<Space>` / `<CR>` | Toggle agent availability for this chat (updates per-chat `task`/`consult` schemas & winbar `agents: N/M` badge) |
| `<Tab>` / `<S-Tab>` | Multi-select agents for batch toggle or model override |
| `m` / `<M-m>` | Set `adapter` + `model` + `reasoning_effort` for agent(s) (or choose `(inherit from parent chat)`) |
| `p` / `<M-p>` | Switch **all** `task`/`consult` agents to the current chat's model in one keypress |
| `M` / `<M-a>` | Pick one `adapter` + `model` + `reasoning_effort` and apply to **all** `task`/`consult` agents |
| `x` / `<M-x>` | Clear per-chat model override for agent(s) |
| `r` / `<M-r>` | Reset all restrictions and model overrides for this chat |
| `/` | Fuzzy search agents |
| `q` / `<Esc>` | Close picker |

Legacy global overrides via `vim.g.HIVE_SMALL_MODEL`, `vim.g.HIVE_BIG_MODEL`, and `:Hive model small|big|clear` remain supported as fallbacks.

## Tools

Hive adds multi-agent and workflow tools on top of CodeCompanion's built-in tools (`read_file`, `edit_file`, `grep_search`, `file_search`, `run_command`, `get_diagnostics`, `ask_questions`, etc.).

### task

Delegates work to specialized subagents. Supports single or parallel execution. The parent agent waits for all subagents to complete and receives consolidated results. Real-time status updates appear in the chat buffer showing which subagents are running, their tool usage, and elapsed time.

### consult

Spawns advisor subagents for expert guidance. Unlike task delegation (for work completion), consult is for getting opinions and recommendations. Supports follow-up questions to an existing consultation.

### todowrite / todoread

Task tracking during complex operations. The agent creates and updates a task list that appears in a floating viewer or a persistent split below the chat buffer. Only the build agent can write; subagents can read.

### list_directory

Lists directory contents with type indicators (directories, symlinks, regular files). Supports depth control, hidden files, and pattern filtering.

### swarm

Orchestrates multiple persistent worker agents operating in parallel on a shared task queue. Workers claim tasks, coordinate via messages, and use file locking to avoid conflicts. Use for large multi-file operations that benefit from autonomous parallel execution.

<!-- Screenshot: swarm workers operating in parallel -->

## Context Management

Long-session context management is handled by CodeCompanion's built-in `context_management`:

- **Editing** (at 65% of the context window) clears aged tool results, keeping the last few cycles.
- **Compaction** (at 85%) replaces the conversation history with an LLM-generated summary, preserving system messages, rules, and recent context.
- A manual `/compact` slash command triggers compaction on demand.

Tune these under `interactions.chat.opts.context_management` in your CodeCompanion config.

## Keymaps

All keymaps are configurable through `agents.keymap` in the config. The default prefix is `]`. Press `]?` in any chat buffer to see the full keymap reference.

| Keymap | Description |
|--------|-------------|
| `]o` / `]A` | Switch agent (select) |
| `<Tab>` | Cycle to next agent |
| `gA` / `]a` | Toggle agent manager sidebar |
| `]s` | Next subagent |
| `[s` | Previous subagent |
| `]p` | Parent agent |
| `]S` / `]l` | List subagents |
| `]T` | View task list (floating) |
| `]t` | Toggle task list (split) |
| `gm` / `]m` | Configure subagents & models (per-chat picker) |
| `gts` | Toggle live approval mode inheritance for `task`/`consult` subagents |
| `]?` | Keymap help |

## Approval mode inheritance

CodeCompanion's tool approval mode (`ask` / `auto` / `yolo`) is per chat buffer — `gty` in a chat switches it manually. Hive lets you toggle live approval-mode inheritance per chat for `task` and `consult` subagents (default OFF):

- `gts` (`inherit_approval`): toggles approval inheritance ON/OFF for the current chat.
  - Turning **ON** immediately syncs existing `task`/`consult` subagents to the parent's current mode and shows a `⇄ <mode>` badge in the chat winbar.
  - While **ON**, newly spawned `task`/`consult` subagents automatically inherit the parent's mode, and changing the parent's mode (`gty`, `gtx`, or CC's approvals API) live-syncs to all running `task`/`consult` subagents (last-write-wins over manual child overrides).
  - Turning **OFF** leaves existing subagents' current modes unchanged and stops further spawn inheritance and live-sync.
- `tools.approval_inherit = false` (default `false`): sets the initial toggle state for new non-child chats (can still be overridden per chat via `gts`).

## Configuration

Full default configuration:

```lua
{
  modules = {
    spinner = { enabled = true },
    notify = { enabled = true },
    tools = { enabled = true },
    agents = { enabled = true },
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
    async_delivery = false,
    interrupt_grace_ms = 120000,
    grace_rearm_debounce_ms = 10000,
    child_max_duration_ms = 0,
    approval_inherit = false,
  },
}
```

See `lua/hive/config.lua` for the complete configuration reference with all options.

To override a single keymap, set only the entry you want to change:

```lua
agents = {
  keymap = {
    agent_switch = { modes = { n = "<leader>as" } },
  },
}
```

To change the prefix, set `prefix` and all prefix-derived keymaps update automatically:

```lua
agents = {
  keymap = {
    prefix = "s", -- ]s becomes ss, ]t becomes st, etc.
  },
}
```

<!-- ## Screenshots -->

<!-- Screenshot: agent switching -->
<!-- Screenshot: subagent status in chat -->
<!-- Screenshot: task list split viewer -->
<!-- Screenshot: consult advisor session -->
<!-- Video: full workflow demo -->
