# Tools

Hive extends CodeCompanion with additional tools that agents can use during conversations alongside CodeCompanion's built-in tools (`run_command`, `get_diagnostics`, `grep_search`, `ask_questions`, etc.).

## Available Tools

### task

Delegate work to subagents. Supports single sequential tasks or multiple parallel tasks.

In the current beta, this should be used only when the user explicitly asks for subagents or parallel delegation.

```lua
-- Agent spawns parallel exploration
task({
  { type = "explorer", prompt = "Find auth files" },
  { type = "analyzer", prompt = "Check API errors" },
})
```

### consult

Get expert advice from specialist advisors (sage, reviewer, security, performance). Unlike task delegation, consult is for getting opinions, not completing work.

### todowrite / todoread

Track progress on multi-step tasks. Agents create task lists and update them as work progresses.

| Status | Meaning |
|--------|---------|
| `pending` | Not started |
| `in_progress` | Currently working (one at a time) |
| `completed` | Done |
| `cancelled` | No longer needed |

Press `]T` to view the task list in a floating window, or `]t` to toggle a split view.

### team

Orchestrate a non-blocking, event-driven team of persistent teammates with DAG-validated task dependencies, peer/leader messaging, and optional advisory file locks.

- **Fast path:** Spawn registered team presets (`team_worker`, `implementer`, `tester`, `validator`) via `preset`.
- **Custom specialists:** Pair with `build_agent` to spawn user-approved `blueprint_id` specialists (`bp_1`, ...). Caller-supplied `tools` on `team` members are rejected.
- **Commands:** `create`, `add_member`, `add_tasks`, `assign_task`, `create_task`, `update_task`, `send_message`, `list_tasks`, `read_inbox`, `status`, `shutdown`.

See [Team & Swarm Orchestration](/guide/swarm) for full details.

### build_agent

Delegate assembly of one or more custom specialist teammate blueprints to the read-only `agent_builder` subagent.

- Returns immediately with a background `job_id`.
- `agent_builder` inspects the live catalog of tools, tool groups, MCP servers, enabled team presets, and `codecompanion-agentskills.nvim` skills, then queues validated proposals via `propose_agents` (internal to `agent_builder`).
- You review and approve/reject proposals via `]c`, `:Hive approve`, or Chat Hub `gA`. Approved blueprints become immutable `blueprint_id` entries (`bp_1`, ...) for `team`.

### list_directory

List directory contents with type indicators and optional depth/pattern filtering.

### swarm

Thin, non-blocking compatibility shim over `team` (`start`, `status`, `add_tasks`, `send_message`, `stop`). Worker tools requested via `swarm` are capped to safe teammate tools. Prefer `team` and `build_agent` for new workflows.
