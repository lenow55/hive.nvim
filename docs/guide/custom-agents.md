# Custom Agents

You can define your own agents with custom system prompts, tool sets, and model configurations.

## Agent Definition

Agents are defined in the Hive config under `agents.definitions`:

```lua
{
  agents = {
    definitions = {
      my_agent = {
        type = "subagent",
        description = "My custom agent",
        adapter = "openrouter",
        model = "anthropic/claude-sonnet-4",
        reasoning_effort = "medium",
        subagents = { "explorer", "analyzer" },
        system_prompt = "You are a specialized agent for ...",
        tools = { "run_command", "get_diagnostics", "task" },
      },
    },
  },
}
```

### Per-Agent Model & Subagent Allowlist Fields

Each agent definition (in `agents.definitions` or Markdown frontmatter) supports:

- `adapter` — CodeCompanion adapter name (e.g. `"openai"`, `"openrouter"`, `"gemini"`, `"anthropic"`). If omitted when `model` is set, inherits the parent chat's adapter.
- `model` — Model ID for that adapter (multi-slash IDs like `"anthropic/claude-sonnet-4"` for OpenRouter are passed verbatim).
- `reasoning_effort` — Unified reasoning effort level (e.g. `"none"`, `"minimal"`, `"low"`, `"medium"`, `"high"`, `"xhigh"`, `"max"`). Automatically mapped to each CodeCompanion adapter's schema key (`reasoning.effort`, `reasoning_effort`, `thinking_level`) and ignored when the model/adapter does not support reasoning.
- `subagents` — Allowlist of `task`/`consult` subagent names this agent may spawn (`nil` = unrestricted, `{}` = none). Useful for preventing recursive delegation loops when a subagent has access to the `task` tool.

## Loading from Markdown Files

Place `.md` files with YAML frontmatter in `~/.config/nvim/codecompanion/agents/`, `.codecompanion/agents/`, or `agents.load_from_dir`:

```markdown
---
name: generic
type: subagent
description: Multi-step worker that can delegate exploration
adapter: openai
model: gpt-5-mini
reasoning_effort: low
tools:
  - read_file
  - grep_search
  - task
subagents:
  - explorer
  - analyzer
---

You are a focused worker. Delegate broad codebase exploration to `explorer` and diagnostics to `analyzer`.
```

With `subagents: [explorer, analyzer]`, `generic` cannot spawn itself recursively — both its per-chat `task` tool schema and runtime validation block disallowed calls.

## Tool Access

Each agent gets a specific set of tools. When switching agents, the old tools are removed and the new tools are loaded. This provides tool isolation — a plan agent can't accidentally run destructive commands.

Available tools to assign:

| Tool | Description |
|------|-------------|
| `run_command` | Run shell commands (CodeCompanion built-in) |
| `get_diagnostics` | LSP diagnostics (CodeCompanion built-in) |
| `task` | Delegate to subagents |
| `consult` | Expert advisor consultation |
| `ask_questions` | Ask the user clarifying questions (CodeCompanion built-in) |
| `todowrite` | Create/update task lists |
| `todoread` | Read task lists |
| `list_directory` | Directory listing |
| `swarm` | Multi-agent swarm orchestration |
