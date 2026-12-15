# Agents

Hive provides a multi-agent system where each agent has a specific role, tool set, and system prompt.

## Primary Agents

### Build

The default agent. Designed for implementation work — editing files, running commands, fixing errors, writing code, and orchestrating persistent teams.

**Tools available:** `read_file`, `grep_search`, `file_search`, `list_directory`, `edit_file`, `create_file`, `delete_file`, `run_command`, `get_diagnostics`, `task`, `consult`, `enter_plan_mode`, `read_plan_file`, `write_plan_file`, `exit_plan_mode`, `ask_questions`, `fetch_webpage`, `web_search`, `todowrite`, `todoread`, `team`, `build_agent`

### Plan

Architecture and planning agent. Helps think through design decisions, break down tasks, and create implementation plans before coding.

**Tools available:** `consult`, `task` (read-only subagents), `todowrite`, `todoread`

## Switching Agents

| Keymap | Action |
|--------|--------|
| `]o` | Select agent from list |
| `<Tab>` | Cycle to next agent |
| `gA` / `]a` | Toggle agent manager sidebar |

When you switch agents, the previous agent's tools are removed and the new agent's tools are loaded. The chat context is preserved.

## Agent Manager

Press `gA` or `]a` to open the agent manager sidebar. It shows all active chats grouped by agent, with subagent relationships. Finished subagents stay listed until the subagent's own chat is closed.

| Key | Action |
|-----|--------|
| `j` / `k` | Navigate |
| `<CR>` | Open selected chat |
| `x` | Close selected chat |
| `f` | Toggle fold |
| `R` | Refresh |
| `q` | Close sidebar |

## Subagents

Primary agents can delegate work to subagents using the `task` tool. Subagents run in their own chat context with focused tools and return results when complete.

In the current beta, subagents should only be spawned when the user explicitly asks for delegation or parallel exploration.

### Subagent Types

| Type | Purpose | Tools |
|------|---------|-------|
| **explorer** | Fast codebase exploration | `read_file`, `grep_search`, `file_search`, `list_directory` |
| **analyzer** | Code analysis and diagnostics | `read_file`, `grep_search`, `get_diagnostics`, `file_search` |
| **general** | Multi-step research | `read_file`, `grep_search`, `run_command`, `file_search`, `list_directory` |

Subagents can run in parallel, but they should only be started when the user specifically wants that delegation.

### Navigation

| Keymap | Action |
|--------|--------|
| `]s` | Next subagent |
| `[s` | Previous subagent |
| `]p` | Parent agent |
| `]S` / `]l` | List all subagents |

See [Subagents](/guide/subagents) for details.

## Advisors

The `consult` tool lets agents get expert opinions from specialist advisors:

| Advisor | Expertise |
|---------|-----------|
| **sage** | Architecture, strategy, complex decisions |
| **reviewer** | Code review, correctness, maintainability |
| **security** | Vulnerabilities, auth, data protection |
| **performance** | Bottlenecks, scaling, optimization |

Advisors read relevant files and provide informed guidance without making changes.

## Team Presets & Agent Builder

For multi-step or multi-file coordination, primary agents with `team` and `build_agent` access can spawn persistent teammates:

| Preset / Agent | Kind | Purpose |
|----------------|------|---------|
| **team_worker** | `team` | General-purpose persistent teammate |
| **implementer** | `team` | Focused implementation specialist |
| **tester** | `team` | Test authoring and verification specialist |
| **validator** | `team` | Read-only code review and verification specialist |
| **agent_builder** | `builder` | Read-only specialist assembler (`propose_agents`) for custom toolsets & skills |

Custom blueprints assembled by `agent_builder` are queued for your explicit approval via `]c`, `:Hive approve`, or Chat Hub `gA` before they can be spawned. See [Team & Swarm Orchestration](/guide/swarm) for details.

## Per-Chat Subagent & Model Picker (`gm` / `]m`)

Press `gm` or `]m` in any CodeCompanion chat buffer to open the interactive agent & model picker (`snacks.picker`, with a `vim.ui.select` fallback when `snacks.nvim` is not installed).

All `task`, `consult`, `team`, and `builder` (`agent_builder`) agents are enabled by default. From the picker you can:

- Restrict which `task`, `consult`, `team`, and `builder` agents are available in the current chat (`<Space>` / `<CR>`, with `<Tab>` multi-select). Changes immediately update the chat's `task`, `consult`, `team`, and `build_agent` tool schemas and show an `agents: N/M` badge in the winbar.
- Override `adapter`, `model`, and `reasoning_effort` per agent (or for multiple `<Tab>`-selected agents) scoped to the current chat and its spawned subagent/team tree (`m` / `<M-m>`).
- Switch **all** `task`, `consult`, `team`, and `builder` agents to the current chat's model in a single keypress (`p` / `<M-p>`), or pick one model for all agents (`M` / `<M-a>`).
- Clear an individual agent's override (`x` / `<M-x>`) or reset all restrictions and overrides for the chat (`r` / `<M-r>`).

## Custom Agents

See [Custom Agents](/guide/custom-agents) for creating your own agents.
