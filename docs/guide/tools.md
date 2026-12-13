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

### list_directory

List directory contents with type indicators and optional depth/pattern filtering.

### swarm

Orchestrate multiple persistent agents working in parallel on a shared task queue. Unlike `task` (fire-and-forget subagents), swarm agents coordinate via messages and file locking.

Swarm is more powerful and more invasive than normal delegation. In the current beta, it should only be started when the user explicitly asks for a swarm.
