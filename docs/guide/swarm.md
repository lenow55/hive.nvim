# Team & Swarm Orchestration

Hive provides a unified, non-blocking, event-driven **team orchestration** system (`team`) paired with an on-demand **Agent Builder** (`build_agent`) for custom specialist teammates. Persistent teammates execute tasks from a DAG-validated queue, communicate via peer/leader mailboxes, use optional advisory file locks, and sleep at **0 tokens** when idle.

The legacy `swarm` tool and `hive.swarm` module remain available as a thin, non-blocking compatibility shim over `hive.team`. Prefer `team` and `build_agent` for new workflows.

## When to Use Team Orchestration

Use `team` instead of one-shot `task` subagents when:

- Multiple files or modules need coordinated work by persistent specialists
- Tasks have explicit dependencies (Task B unlocks automatically when Task A completes)
- Work requires back-and-forth messaging or validation gates between roles
- You want a persistent teammate to handle follow-up instructions without re-explaining the codebase

For simple one-shot parallel reads or analysis, use `task` instead.

## How It Works

### 1. Fast Path: Registered Team Presets

For standard workflows, the leader creates a team immediately using registered team presets (`is_team: true`):

- `team_worker` — general-purpose persistent teammate
- `implementer` — focused implementation specialist
- `tester` — test authoring and verification specialist
- `validator` — read-only code review and verification specialist

Teammates start in `waiting` state and are woken automatically as tasks become ready or when `send_message` targets them.

### 2. Custom Specialists: `build_agent` & Blueprint Approval (`]c`)

When a role requires a custom toolset (such as MCP servers, shell commands, or a restricted set of file tools), `codecompanion-agentskills.nvim` skills, or bespoke instructions, the leader cannot pass raw `tools` directly to `team` (caller-supplied `tools` on `team` members are rejected).

Instead:

1. The leader calls `build_agent({ requests = { { role, purpose, suggested_preset?, context? } } })`, which returns immediately with a background `job_id`.
2. A read-only `agent_builder` child chat inspects the live catalog of currently available tools, tool groups, MCP servers, enabled team presets, and skills from `codecompanion-agentskills.nvim` (`codecompanion._extensions.agentskills`).
3. `agent_builder` calls `propose_agents` to validate and queue the proposed blueprint(s) for user review.
4. You review the queued blueprints on demand by pressing **`]c`** in the chat buffer, running **`:Hive approve`**, or selecting the pending chat in the Chat Hub (`gA`).
5. Inside the approval UI (`snacks.picker` or `vim.ui.select` fallback), you can toggle tools/groups (`<Space>`), toggle skills (`s`), override adapter/model/`reasoning_effort` (`m`), approve & freeze (`a` / `<CR>`), reject with an optional reason (`x` / `R`), or defer (`q` / `<Esc>`).
6. Once the batch is resolved, Hive delivers an `[agent_blueprint batch=...]` notification with frozen `blueprint_id` values (`bp_1`, ...), which the leader passes to `team` (`create` or `add_member`).

> Approval is strictly user-triggered via the review queue (`]c`, `:Hive approve`, or Chat Hub `gA`). Hive never interrupts typing by auto-opening approval dialogs.

### 3. Event-Driven Execution & Coalesced Delivery

- **Zero polling:** Every `team` and `build_agent` call returns immediately. Teammates never poll for work; when no ready tasks remain, they end their turn and sleep at 0 tokens.
- **DAG dependencies:** Tasks support `dependencies` (task IDs or 1-based batch indices) with cycle validation. Completing a task automatically unlocks downstream tasks and wakes eligible teammates.
- **Coalesced `<team_events>`:** Non-urgent updates (wave completions, task completions) are batched over `tools.team_coalesce_ms` (default `250` ms) and delivered cleanly to the leader chat when idle. Urgent events (blockers, questions, failures, shutdown) flush immediately.
- **Paused steering:** If a teammate is stopped or paused mid-turn, `send_message` queues follow-up instructions for its next wake or resume.

## Team Commands (`team`)

| Command | Description |
|---------|-------------|
| `create` | Create a team with `members` (`preset` or `blueprint_id`) and optional initial DAG `tasks` |
| `add_member` | Add a new teammate to the active team |
| `add_tasks` | Atomically add a DAG-validated batch of tasks (supports `dependencies` & `priority`) |
| `assign_task` | Assign an explicit task to one teammate |
| `create_task` | Create a single task (assigned or pool) |
| `update_task` | Reassign or update an existing task |
| `send_message` | Send instructions to a teammate by name or `"*"` broadcast |
| `list_tasks` | Inspect all team tasks and dependencies |
| `read_inbox` | Read leader-facing messages |
| `status` | Inspect active team status and member states |
| `shutdown` | Stop the active team and clean up |

## Teammate Worker Tools

Teammates receive team coordination tools alongside their preset or blueprint-approved tools:

| Tool | Description |
|------|-------------|
| `claim_task` | Claim the highest-priority ready task matching the teammate's role/category |
| `complete_task` | Mark the active task completed and release held file locks |
| `block_task` | Mark the active task blocked with a reason (alerts the leader immediately) |
| `release_task` | Return a task to `pending` so another teammate can claim it |
| `send_message` | Message `"leader"`, a named peer, or `"*"` broadcast |
| `get_team_status` | Snapshot current tasks, members, and active file locks |
| `lock_file` / `unlock_file` | Optional advisory locks for shared files edited concurrently |

## Model & Allowlist Configuration (`gm` / `]m`)

Press `gm` or `]m` in a chat buffer to open the per-chat agent & model picker across all four agent kinds: `task`, `consult`, **`team`**, and **`builder`** (`agent_builder`). You can restrict which team presets or builder agents are enabled for that chat, and override `adapter`, `model`, and `reasoning_effort` per preset or globally.

## Skills Integration (`codecompanion-agentskills.nvim`)

Hive integrates exclusively with [`codecompanion-agentskills.nvim`](https://github.com/cymako/codecompanion-agentskills.nvim) via `codecompanion._extensions.agentskills`. Skills attached via agent markdown frontmatter (`skills:`) or approved in a `build_agent` blueprint (`]c`) are injected into the teammate's `chat.context_items` (`<editor_context>skill:...`) with `load_skill_file` enabled when approved.

## Legacy `swarm` Compatibility Shim

Existing workflows calling the `swarm` tool (`start`, `status`, `add_tasks`, `send_message`, `stop`) or `hive.swarm` APIs continue to work non-blockingly on top of `hive.team`. Worker tools requested through the `swarm` shim are automatically capped to safe teammate capabilities (excluding manager/plan/question tools).
