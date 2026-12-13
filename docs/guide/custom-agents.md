# Custom Agents

You can define your own agents with custom system prompts, tool sets, and model configurations.

## Agent Definition

Agents are defined in the Hive config under `agents.definitions`:

```lua
{
  agents = {
    definitions = {
      my_agent = {
        description = "My custom agent",
        system_prompt = "You are a specialized agent for ...",
        tools = { "run_command", "get_diagnostics", "task" },
        model = "big", -- or "small"
      },
    },
  },
}
```

## Loading from Files

For complex system prompts, load agents from Lua files:

```lua
{
  agents = {
    load = {
      "~/.config/nvim/agents/my_agent.lua",
    },
  },
}
```

Each file should return a table with the agent definition:

```lua
-- ~/.config/nvim/agents/my_agent.lua
return {
  name = "my_agent",
  description = "My custom agent",
  system_prompt = [[
    You are a specialized agent for ...
  ]],
  tools = { "run_command", "get_diagnostics" },
}
```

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
