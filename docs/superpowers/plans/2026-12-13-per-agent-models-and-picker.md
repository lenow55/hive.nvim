# Per-Agent Model Configuration, Subagent Allowlists & Interactive Chat Agent Picker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable per-agent `adapter`, `model`, `reasoning_effort`, and `subagents` allowlists (in Lua definitions and `.md` frontmatter), per-chat overrides with dynamic `task`/`consult` tool schemas and runtime enforcement, and a unified interactive `snacks.picker` (with `vim.ui.select` fallback) including one-keypress switching of all agents to a single model.

**Architecture:** A new `hive.agents.chat_config` store tracks per-chat `allowed_agents` and `model_overrides` (inherited down the parent→child hierarchy and cleaned up on `CodeCompanionChatClosed`). `hive.tools.subagent.models` and `lifecycle.lua` resolve models in strict priority (`override [incl. inherit] > agent > legacy small/big > parent`) and map `reasoning_effort` onto each CodeCompanion adapter's native schema key via `codecompanion.schema.get_default`. `task.lua` and `consult.lua` expose fresh per-chat `build_schema(allowed_names)` functions synced into `chat.tool_registry.schemas` plus atomic runtime validation, and `hive.tools.subagent.model_picker` provides the interactive `snacks.picker` UI.

**Tech Stack:** Lua 5.1 (Neovim >= 0.11), `codecompanion.nvim` v20.4.0 (vendored in `deps/codecompanion.nvim`), optional `snacks.nvim` picker (`vim.ui.select` fallback), `mini.test` (`make test`, `make testFile FILE=...`).

**Spec:** [docs/superpowers/specs/2026-12-13-per-agent-models-and-picker-design.md](../../specs/2026-12-13-per-agent-models-and-picker-design.md)

## Global Constraints

- Scope is strictly `task` subagents and `consult` advisors; `swarm` (`is_swarm = true`) and `team` (`is_team = true`) agents are excluded from the picker, restrictions, and allowlists.
- Target CodeCompanion release is `v20.4.0` (`deps/codecompanion.nvim`): `codecompanion.chat(opts)` does not forward `opts.settings`; adapter/model UI helpers live in `codecompanion.adapters.ui` (with fallback to `codecompanion.interactions.chat.keymaps.change_adapter`).
- Reasoning effort schema keys across CodeCompanion HTTP adapters are checked in order: `"reasoning.effort"`, `"reasoning_effort"`, `"thinking_level"`, `"thinkingLevel"`. Unsupported models/adapters silently ignore `reasoning_effort`.
- Never mutate module-level `task.schema` / `consult.schema`; always write deep copies into `chat.tool_registry.schemas["<tool>task</tool>"]` / `["<tool>consult</tool>"]`.
- Never emit `enum = {}` in tool JSON schemas when zero subagents/advisors are allowed; omit `enum` and describe that none are enabled.
- Preserve backwards compatibility for `config.agents.small_model`, `config.agents.big_model`, `vim.g.HIVE_SMALL_MODEL`, `vim.g.HIVE_BIG_MODEL`, and `:Hive model` as lower-priority fallbacks.
- Do not inject `<agent>` context tags into chat buffers; agent restrictions live in `chat_config`.
- Avoid `<C-m>` in picker keymaps (collides with `<CR>` in terminals without CSI-u).
- `snacks.nvim` is optional: always provide a working `vim.ui.select` fallback.

## Review Focus

1. **Multi-slash model IDs (e.g. OpenRouter `adapter = "openrouter"`, `model = "anthropic/claude-sonnet-4"`):** Must pass `model` verbatim without splitting on `/`. (Pinned in Task 1 & Task 3)
2. **YAML `subagents: []` vs omitted `subagents` vs mixed-case/whitespace names in `.md`:** Omitted `subagents` is unrestricted (`nil`); explicit empty list `{}` disallows ALL subagents; entries like `" Explorer "` normalize to `"explorer"`. (Pinned in Task 1 & Task 4)
3. **Schema isolation between concurrent chats:** Restricting agents in Chat A must never mutate Chat B's `chat.tool_registry.schemas` or module-level `task.schema`/`consult.schema`. (Pinned in Task 4)
4. **Single-agent `x` clear after bulk `p`/`M`, and `"(inherit from parent chat)"` overriding `.md`:** Clearing one agent after bulk-switching all agents must revert only that agent to its `.md`/config default; picking `"(inherit from parent chat)"` must store `{ inherit = true }` to bypass `.md`/legacy and follow the parent chat. (Pinned in Task 2, Task 3 & Task 5)
5. **`reasoning_effort` on unsupported models/adapters or narrower `choices` (e.g. `anthropic`, non-reasoning OpenAI model, or `deepseek` receiving `"low"` from bulk override):** Must safely no-op / fall back to schema default without errors or invalid API params. (Pinned in Task 3)

---

## File Structure

| Action | File | Responsibility |
|---|---|---|
| Modify | `lua/hive/agents/registry.lua` | Extend `Hive.Agent` annotations (`adapter`, `model`, `reasoning_effort`, `subagents`); add optional `allowed_names` filter to `subagent_roster` |
| Modify | `lua/hive/agents/markdown.lua` | Parse `adapter`, `model`, `reasoning_effort`, `subagents`, `source_path` from frontmatter; normalize `subagents`; forward all fields in `register_from_dir` |
| Create | `lua/hive/agents/chat_config.lua` | Per-chat `allowed_agents` and `model_overrides` state, parent-tree inheritance/intersection, `get_allowed_subagents(bufnr, kind)`, `get_restriction_counts(bufnr)` |
| Modify | `lua/hive/tools/subagent/models.lua` | `resolve_agent_model`, `find_reasoning_schema_key`, `apply_reasoning_effort`, `get_reasoning_choices`, `get_chat_model_spec` |
| Modify | `lua/hive/tools/subagent/lifecycle.lua` | Resolve per-agent model via `models.resolve_agent_model` and apply `reasoning_effort` after `codecompanion.chat()` |
| Modify | `lua/hive/tools/task.lua` | Per-chat `build_schema(allowed_names)` and atomic pre-flight allowlist validation in `execute_tasks` |
| Modify | `lua/hive/tools/consult.lua` | Per-chat `build_schema(allowed_names)` and allowlist validation in `cmds`/`execute_consultation` |
| Modify | `lua/hive/agents/init.lua` | `sync_tool_schemas(chat)`, wire into `_apply_agent`, `CodeCompanionChatToolAdded`, `CodeCompanionChatClosed` cleanup, and debug window output |
| Modify | `lua/hive/tools/subagent/model_picker.lua` | Unified `snacks.picker` + `vim.ui.select` fallback for toggling `task`/`consult` agents, per-agent/multi-select model overrides, 1-key `p` all→chat model, `M` pick for all, `x` clear, `r` reset |
| Modify | `lua/hive/agents/navigation.lua` | Subtle `agents: N/M` winbar badge when chat has active agent restrictions |
| Create | `tests/test_chat_config.lua` | Unit tests for `hive.agents.chat_config` |
| Create | `tests/test_agent_models.lua` | Unit tests for per-agent model resolution, `reasoning_effort` mapping, and `lifecycle` integration |
| Create | `tests/test_subagent_restrictions.lua` | Unit tests for `subagents` allowlists, dynamic schemas, isolation, and runtime enforcement |
| Create | `tests/test_agent_picker.lua` | Unit tests for `model_picker` (`snacks.picker` actions + `vim.ui.select` fallback + winbar badge) |
| Modify | `tests/test_markdown_agents.lua` | Add tests for frontmatter `adapter`, `model`, `reasoning_effort`, `subagents`, `subagents: []`, and filtered `subagent_roster` |
| Modify | `tests_compat/test_cc_api_compat.lua` | Pin `codecompanion.adapters.ui`, `codecompanion.schema.get_default`, `Chat:apply_settings`, `tool_registry.schemas`, `ChatToolAdded` |
| Modify | `docs/guide/custom-agents.md`, `docs/guide/agents.md`, `docs/reference/config.md`, `docs/reference/keymaps.md` | Document new agent fields, `subagents` allowlist, and interactive agent/model picker |

---

### Task 1: Agent Definition & Markdown Frontmatter Fields + Filtered Roster

**Files:**
- Modify: `lua/hive/agents/registry.lua:28-40,809-831`
- Modify: `lua/hive/agents/markdown.lua:46-56,125-205`
- Test: `tests/test_markdown_agents.lua`

**Interfaces:**
- Consumes: `codecompanion.utils.yaml`
- Produces:
  - `Hive.Agent` fields: `adapter?: string`, `model?: string`, `reasoning_effort?: string`, `subagents?: string[]`, `source_path?: string`
  - `registry.subagent_roster(filter, allowed_names?) -> string` (when `allowed_names` is a `string[]`, includes only subagents whose name is in `allowed_names`; when `nil`, behaves as before)
  - `markdown.parse_file(path) -> Hive.MarkdownAgent|nil` preserving `adapter`, `model`, `reasoning_effort`, `subagents` (normalized trimmed lowercase `string[]`, preserving explicit empty `{}`), `source_path = path`

- [ ] **Step 1: Write failing tests in `tests/test_markdown_agents.lua`**

Add tests covering:
1. Frontmatter with `adapter: openrouter`, `model: anthropic/claude-sonnet-4`, `reasoning_effort: high`, and `subagents:` list with whitespace/mixed case (`" Explorer "`, `"Analyzer"`) parses `adapter == "openrouter"`, `model == "anthropic/claude-sonnet-4"`, `reasoning_effort == "high"`, `subagents == { "explorer", "analyzer" }`, `source_path == <file path>`.
2. Frontmatter with explicit empty `subagents: []` (update minimal YAML test stub in `test_markdown_agents.lua` to recognize `[]` as `{}`) parses `agent.subagents` as `{}` (not `nil`), while omitted `subagents` parses as `nil`.
3. `agents.setup` preserves `adapter`, `model`, `reasoning_effort`, `subagents` from both markdown files and `config.agents.definitions` overrides.
4. `registry.subagent_roster({ advisor = false, swarm = false, team = false }, { "explorer" })` returns only the `explorer` line, and passing `{}` returns `""`.

- [ ] **Step 2: Run test file to verify failures**

Run: `make testFile FILE=tests/test_markdown_agents.lua`
Expected: FAIL on the new assertions (`adapter`, `model`, `reasoning_effort`, `subagents` are nil; `subagent_roster` ignores second argument).

- [ ] **Step 3: Implement frontmatter parsing and filtered roster**

- In `lua/hive/agents/markdown.lua`:
  - Add a local `normalize_subagents(raw)` helper: if `raw == nil` return `nil`; if `type(raw) ~= "table"` return `nil`; iterate `ipairs(raw)`, trim and lowercase non-empty strings into a fresh list (preserving `{}` when `raw` is an empty table).
  - In `M.parse_file(path)`, populate `adapter = frontmatter.adapter`, `model = frontmatter.model`, `reasoning_effort = frontmatter.reasoning_effort`, `subagents = normalize_subagents(frontmatter.subagents)`, `source_path = path`.
  - In `M.register_from_dir(dir)`, forward `is_advisor`, `adapter`, `model`, `reasoning_effort`, `subagents`, `hooks`, `source_path`.
- In `lua/hive/agents/registry.lua`:
  - Update `Hive.Agent` doc annotations with `adapter?`, `model?`, `reasoning_effort?`, `subagents?`, `source_path?`.
  - Update `M.subagent_roster(filter, allowed_names)`: build a lookup set from `allowed_names` when `allowed_names ~= nil` and skip agents not in the set. Also tolerate `filter == nil` (`filter = filter or {}`).

- [ ] **Step 4: Run tests to verify pass**

Run: `make testFile FILE=tests/test_markdown_agents.lua`
Expected: PASS (all existing + new cases green).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agents/registry.lua lua/hive/agents/markdown.lua tests/test_markdown_agents.lua
git commit -m "feat(agents): parse adapter, model, reasoning_effort, and subagents fields"
```

---

### Task 2: Per-Chat Configuration Store (`hive.agents.chat_config`)

**Files:**
- Create: `lua/hive/agents/chat_config.lua`
- Modify: `lua/hive/agents/init.lua:178-190` (cleanup on `CodeCompanionChatClosed`)
- Test: `tests/test_chat_config.lua`

**Interfaces:**
- Consumes: `hive.agents.registry` (`get_task_subagent_names`, `get_advisor_names`, `get`), `hive.agents.hierarchy` (`get_parent`), `hive.agents` (`active`, `get`)
- Produces:
  - `chat_config.get(bufnr) -> Hive.ChatAgentConfig|nil`
  - `chat_config.clear(bufnr)` / `chat_config.clear_all()` (for test reset)
  - `chat_config.reset(bufnr)`
  - `chat_config.is_agent_allowed(bufnr, agent_name) -> boolean`
  - `chat_config.set_allowed_agents(bufnr, names_or_nil)`
  - `chat_config.toggle_agent(bufnr, agent_name) -> boolean now_enabled`
  - `chat_config.set_agent_model(bufnr, agent_name, spec_or_nil)` where `spec` is `{ adapter?: string, model?: string, reasoning_effort?: string, inherit?: boolean }`
  - `chat_config.set_all_models(bufnr, spec_or_nil)` (materializes `vim.deepcopy(spec)` into `model_overrides[name]` for every registered `task` + `consult` agent; `nil` clears `model_overrides`)
  - `chat_config.get_model_override(bufnr, agent_name) -> Hive.ModelSpec|nil` (walks `bufnr` → `hierarchy.get_parent` ancestors with cycle guard)
  - `chat_config.get_allowed_subagents(bufnr, kind) -> string[] allowed, boolean is_restricted` (`kind` is `"task"` or `"consult"`)
  - `chat_config.get_restriction_counts(bufnr) -> number enabled, number total, boolean is_restricted`

- [ ] **Step 1: Write failing tests in `tests/test_chat_config.lua`**

Test cases:
1. Default state: `is_agent_allowed(bufnr, "explorer")` is `true`; `get_allowed_subagents(bufnr, "task")` returns all task subagents and `is_restricted == false`; `get_restriction_counts(bufnr)` returns `(total, total, false)`.
2. `toggle_agent`: toggling `"explorer"` off restricts `allowed_agents`, returns `false`, `get_allowed_subagents` excludes `"explorer"` with `is_restricted == true`; toggling `"explorer"` back on normalizes `allowed_agents` back to `nil` (`is_restricted == false`).
3. `set_all_models` + single-agent `set_agent_model(bufnr, "explorer", nil)`: bulk-setting `{ adapter = "openai", model = "gpt-5-mini" }` applies to all `task` and `consult` agents; clearing `"explorer"` reverts ONLY `"explorer"` (`get_model_override(bufnr, "explorer") == nil`) while `"sage"` and `"analyzer"` retain the bulk override.
4. `{ inherit = true }` sentinel: `set_agent_model(bufnr, "explorer", { inherit = true })` is stored and returned verbatim by `get_model_override`.
5. Hierarchy inheritance: child chat inherits `model_overrides` from parent/grandparent via `hierarchy.get_parent`; child's own override wins over parent's; cycle in parent pointers terminates safely.
6. `get_allowed_subagents` intersection:
   - Agent `generic` with `subagents = { "explorer", "sage" }` → `get_allowed_subagents(child, "task")` returns `{ "explorer" }, true` and `get_allowed_subagents(child, "consult")` returns `{ "sage" }, true`.
   - Agent with `subagents = {}` → returns `{}, true` for both `"task"` and `"consult"`.
   - Parent chat restricts `allowed_agents` to `{ explorer = true, analyzer = true }` and child agent `generic` has `subagents = { "analyzer", "general" }` → intersection for child is `{ "analyzer" }, true`.
7. `reset(bufnr)` clears both `allowed_agents` and `model_overrides`; `CodeCompanionChatClosed` clears `chat_config` for the closed buffer.

- [ ] **Step 2: Run test file to verify failures**

Run: `make testFile FILE=tests/test_chat_config.lua`
Expected: FAIL with `module 'hive.agents.chat_config' not found`.

- [ ] **Step 3: Implement `lua/hive/agents/chat_config.lua` and wire close cleanup in `lua/hive/agents/init.lua`**

- Implement `lua/hive/agents/chat_config.lua` using the exact signatures above.
  - Helper `all_configurable_agent_names()` concatenates `registry.get_task_subagent_names()` and `registry.get_advisor_names()` (never `swarm`/`team`/primary agents).
  - In `get_allowed_subagents(bufnr, kind)`:
    1. Start with `registry.get_task_subagent_names()` (for `"task"`) or `registry.get_advisor_names()` (for `"consult"`).
    2. Check active agent on `bufnr` via `agents.active(bufnr)` → `agent = agents.get(active_name)` (or `registry.get(active_name)`). If `agent and agent.subagents ~= nil`, mark `is_restricted = true` and intersect with normalized `agent.subagents` set.
    3. Walk `cur = bufnr` up `hierarchy.get_parent(cur)` (with a `visited` set guard): whenever `M._configs[cur] and M._configs[cur].allowed_agents ~= nil`, mark `is_restricted = true` and intersect with `allowed_agents`.
    4. Sort and return `allowed, is_restricted`.
  - In `lua/hive/agents/init.lua` (`CodeCompanionChatClosed` handler), call `require("hive.agents.chat_config").clear(bufnr)`.

- [ ] **Step 4: Run tests to verify pass**

Run: `make testFile FILE=tests/test_chat_config.lua` and `make testFile FILE=tests/test_agents.lua`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agents/chat_config.lua lua/hive/agents/init.lua tests/test_chat_config.lua
git commit -m "feat(agents): add per-chat agent config store with hierarchy inheritance"
```

---

### Task 3: Per-Agent Model Resolution & Cross-Adapter `reasoning_effort` Application

**Files:**
- Modify: `lua/hive/tools/subagent/models.lua`
- Modify: `lua/hive/tools/subagent/lifecycle.lua:23-163`
- Test: `tests/test_agent_models.lua`

**Interfaces:**
- Consumes: `hive.agents.chat_config` (`get_model_override`), `hive.agents.registry` (`get`), `hive.config`, `codecompanion.schema` (`get_default`), `codecompanion.adapters` (`resolve`)
- Produces:
  - `models.REASONING_SCHEMA_KEYS = { "reasoning.effort", "reasoning_effort", "thinking_level", "thinkingLevel" }`
  - `models.resolve_agent_model(agent_name, parent_chat, model_type?) -> { adapter?: string, model?: string, reasoning_effort?: string, source: "override"|"agent"|"legacy"|"parent" }`
  - `models.find_reasoning_schema_key(adapter) -> string|nil, table|nil`
  - `models.apply_reasoning_effort(chat, reasoning_effort) -> boolean applied`
  - `models.get_reasoning_choices(adapter_name, model_id?) -> string[]|nil`
  - `models.get_chat_model_spec(chat) -> { adapter?: string, model?: string, reasoning_effort?: string }|nil`
  - `lifecycle.get_adapter_params(args)` accepts optional `agent_name?: string`, returns `{ adapter: string, model?: string, reasoning_effort?: string }|nil` (when `reasoning_effort` is nil, returns `{ adapter, model }` to stay 100% compatible with existing `test_subagent_tools.lua` equality assertions!)

- [ ] **Step 1: Write failing tests in `tests/test_agent_models.lua`**

Test cases:
1. Priority chain for `resolve_agent_model`:
   - Chat override beats agent `.md`/definition, legacy `small_model`/`big_model`, and parent chat (`source == "override"`).
   - Chat override with `{ inherit = true }` skips agent `.md`/definition and legacy `small_model`, resolving to parent chat's adapter+model (`source == "override"`).
   - Agent definition (`adapter = "openrouter"`, `model = "anthropic/claude-sonnet-4"`, `reasoning_effort = "high"`) beats legacy `small_model` and parent, preserving multi-slash model ID verbatim (`source == "agent"`).
   - Partial overrides:
     - Agent with only `model = "gpt-5-mini"` (no `adapter`) inherits parent's `adapter` + uses `model = "gpt-5-mini"`.
     - Agent with only `adapter = "gemini"` (no `model`) returns `adapter = "gemini", model = nil`.
     - Agent with only `reasoning_effort = "low"` inherits `adapter` + `model` from legacy/parent while keeping `reasoning_effort = "low"`.
   - Legacy `small_model`/`big_model` fallback works when agent has no model fields (`source == "legacy"`).
   - Parent fallback works when neither override, agent, nor legacy is set (`source == "parent"`).
2. `apply_reasoning_effort`:
   - OpenAI/OpenRouter adapter (`schema["reasoning.effort"]`, `enabled = function() return true end`, `choices = {"xhigh","high","medium","low","none"}`) → calls `chat:apply_settings` with `["reasoning.effort"] = "low"`, returns `true`.
   - DeepSeek/Kimi adapter (`schema.reasoning_effort`) → applies `reasoning_effort = "high"`, returns `true`; when given unsupported `"low"` (not in `choices = {"high", "max"}`), logs debug and returns `false` without applying invalid value.
   - Gemini adapter (`schema.thinking_level`) → applies `thinking_level = "medium"`, returns `true`.
   - Non-reasoning model (`enabled = function() return false end`) → no-op, returns `false`.
   - Anthropic adapter (no reasoning effort key in schema) → no-op, returns `false`.
   - ACP adapter (`adapter.type == "acp"`) → no-op, returns `false`.
3. `get_reasoning_choices`: returns choices list when enabled, `nil` when disabled or adapter lacks key.
4. `get_chat_model_spec(chat)`: extracts `{ adapter, model, reasoning_effort }` from `chat.adapter` and `chat.settings` (reading whichever `REASONING_SCHEMA_KEYS` entry is present).
5. `lifecycle.create_child_chat`: passes `{ adapter, model }` in `chat_opts.params` from agent definition / chat override and calls `apply_reasoning_effort` on the created `child_chat` (with `reasoning_effort` NOT leaked into `chat_opts.params` if undesired, or applied cleanly via `child_chat:apply_settings`).

- [ ] **Step 2: Run test file to verify failures**

Run: `make testFile FILE=tests/test_agent_models.lua`
Expected: FAIL (`resolve_agent_model` / `apply_reasoning_effort` nil).

- [ ] **Step 3: Implement model resolution & `reasoning_effort` in `models.lua` and wire into `lifecycle.lua`**

- In `lua/hive/tools/subagent/models.lua`:
  - Helper `extract_parent_adapter_model(parent_chat)` reads `parent_chat.adapter.name` and current model (`chat.settings.model`, `adapter.model.name`, or `adapter.schema.model.default` invoking if function).
  - Implement `M.resolve_agent_model(agent_name, parent_chat, model_type)`:
    - Determine default `model_type` from `agent.is_advisor and "big" or "small"` when not provided.
    - Check `chat_config.get_model_override(parent_chat.bufnr, agent_name)` first.
      - If `override.inherit == true`: resolve `{ adapter, model }` from `parent_chat` (plus `override.reasoning_effort` if set) with `source = "override"`.
      - Else: use `override`'s `adapter`, `model`, `reasoning_effort` (`source = "override"`), filling missing `adapter`/`model` as specified in Spec §5.3.
    - Next check `agent.adapter`, `agent.model`, `agent.reasoning_effort` (`source = "agent"`), filling missing `adapter` from parent if `model` set without `adapter`, or filling both `adapter`+`model` from legacy/parent if only `reasoning_effort` is set.
    - Next check legacy `M.get_model(model_type)` (`source = "legacy"`).
    - Finally inherit from `parent_chat` (`source = "parent"`).
  - Implement `M.find_reasoning_schema_key(adapter)`, `M.apply_reasoning_effort(chat, reasoning_effort)`, `M.get_reasoning_choices(adapter_name, model_id)`, and `M.get_chat_model_spec(chat)`.
- In `lua/hive/tools/subagent/lifecycle.lua`:
  - Update `M.get_adapter_params(args)` to resolve via `models.resolve_agent_model(args.agent_name, args.parent_chat, args.model_type)`, preserve expensive-model warning notification, and return `{ adapter = ..., model = ... }` (plus `reasoning_effort` only when non-nil — or return `params` without extra keys and resolve `reasoning_effort` cleanly in `create_child_chat` via `resolve_agent_model`). Keeping `get_adapter_params` returning `{ adapter, model }` (and attaching `reasoning_effort` only when present, omitted when `nil`) keeps all existing `test_subagent_tools.lua` assertions green!
  - In `M.create_child_chat(args)`: pass `agent_name = args.agent_name` into `M.get_adapter_params`, strip `reasoning_effort` before assigning `chat_opts.params = { adapter = ..., model = ... }`, call `codecompanion.chat(chat_opts)`, and then call `models.apply_reasoning_effort(child_chat, reasoning_effort)` if `child_chat` and `reasoning_effort`.

- [ ] **Step 4: Run new and existing tests**

Run: `make testFile FILE=tests/test_agent_models.lua && make testFile FILE=tests/test_subagent_tools.lua`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lua/hive/tools/subagent/models.lua lua/hive/tools/subagent/lifecycle.lua tests/test_agent_models.lua
git commit -m "feat(models): add per-agent model resolution and cross-adapter reasoning_effort"
```

---

### Task 4: Dynamic Per-Chat Tool Schemas & Runtime Enforcement (`task` and `consult`)

**Files:**
- Modify: `lua/hive/tools/task.lua:237-285,1498-1655`
- Modify: `lua/hive/tools/consult.lua:515-535,742-870`
- Modify: `lua/hive/agents/init.lua:199-225,798-812`
- Test: `tests/test_subagent_restrictions.lua`

**Interfaces:**
- Consumes: `hive.agents.chat_config` (`get_allowed_subagents`), `hive.agents.registry` (`subagent_roster`, `get_task_subagent_names`, `get_advisor_names`)
- Produces:
  - `task_tool.build_schema(allowed_names?) -> table` (deep-copied schema; omits `enum` when `#allowed_names == 0`)
  - `consult_tool.build_schema(allowed_names?) -> table` (deep-copied schema; omits `enum` when `#allowed_names == 0`)
  - `agents.sync_tool_schemas(chat)` (updates `chat.tool_registry.schemas["<tool>task</tool>"]` and `["<tool>consult</tool>"]` when those tools are in `chat.tool_registry.in_use`)

- [ ] **Step 1: Write failing tests in `tests/test_subagent_restrictions.lua`**

Test cases:
1. **Recursive loop prevention (`generic` with `subagents = { "explorer", "analyzer" }`):**
   - Activating `generic` on a chat updates `chat.tool_registry.schemas["<tool>task</tool>"]` so `enum == { "analyzer", "explorer" }` and description excludes `"generic"`.
   - Module-level `task.schema` and another chat's `tool_registry.schemas["<tool>task</tool>"]` remain unmodified (schema isolation).
   - Calling `task` with `subagent_type = "generic"` from `generic`'s chat returns an error naming `"generic"` and listing allowed subagents, spawning 0 children.
2. **Mixed parallel `task` batch atomic rejection:**
   - With restriction `{ "explorer" }`, calling `task` with `tasks = { { subagent_type = "explorer", ... }, { subagent_type = "analyzer", ... } }` rejects the entire batch upfront (0 children spawned, error returned) in BOTH blocking (`async_delivery = false`) and async (`async_delivery = true`) modes.
3. **Empty allowlist (`subagents = {}` or all agents toggled off in picker):**
   - `task.build_schema({})` has `enum == nil` and description states no task subagents are allowed; `consult.build_schema({})` has `enum == nil` and description states no advisors are allowed.
   - Calling `task` (with or without `subagent_type`) or `consult` immediately returns a clear error, spawning 0 children.
4. **Omitted `subagent_type` under restriction:**
   - When `allowed = { "analyzer" }` (and `default_task_subagent = "explorer"` is excluded), calling `task` with `subagent_type = nil` defaults to `"analyzer"` (not `"explorer"`).
5. **Unrestricted legacy fallback preserved:**
   - When `is_restricted == false`, calling `task` with `subagent_type = "UNKNOWN"` still falls back to `default_task_subagent` (`explorer`).
6. **`consult` advisor restriction + follow-up exemption:**
   - Restricting chat to `{ "sage" }` updates `consult` schema `enum == { "sage" }`, rejects `advisor_type = "reviewer"` with clear error, allows `advisor_type = "sage"`.
   - Sending `follow_up = true` to an existing `consultation_id` is not blocked by new-consultation advisor checks.
7. **`CodeCompanionChatToolAdded` event:**
   - On a chat with `chat_config` restriction already set, firing `User CodeCompanionChatToolAdded` with `{ bufnr = chat.bufnr, tool = "task" }` syncs `chat.tool_registry.schemas["<tool>task</tool>"]`.

- [ ] **Step 2: Run test file to verify failures**

Run: `make testFile FILE=tests/test_subagent_restrictions.lua`
Expected: FAIL (`build_schema` / `sync_tool_schemas` missing, `generic` not blocked).

- [ ] **Step 3: Implement dynamic schemas, sync hooks, and runtime enforcement**

- In `lua/hive/tools/task.lua`:
  - Update `build_task_description(allowed_names)` to call `registry.subagent_roster({ advisor = false, swarm = false, team = false }, allowed_names)`; when `allowed_names and #allowed_names == 0`, return a short clear message stating no task subagents are currently enabled for this chat/agent and the tool must not be called.
  - Add `build_task_schema(allowed_names)` building a fresh table; when `names` is empty, omit `enum` and `default` on `subagent_type`; when non-empty, set `enum = vim.deepcopy(names)` and `default` to `default_task_subagent` if in `names` else `names[1]`. Expose as `build_schema = build_task_schema` on the returned tool table, and initialize `schema = build_task_schema(nil)`.
  - Add `validate_and_normalize_tasks(raw_tasks, parent_chat)` called at the top of `execute_tasks` (before `TaskBatch.new`):
    - Fetches `allowed, is_restricted = chat_config.get_allowed_subagents(parent_chat.bufnr, "task")`.
    - Checks every task atomically: if `#allowed == 0` → error; if `subagent_type` omitted/blank → pick `default_task_subagent` if in `allowed` else `allowed[1]`; if explicit `subagent_type` not in `allowed` and `is_restricted` → collect rejected names and return error listing rejected & allowed names; if not `is_restricted` → fall back to `resolve_default_subagent_type()`.
    - Note: update `TaskBatch.new` so it does not re-coerce already-validated tasks when passed `normalized = true` (or reuse `normalize_tasks` only when unvalidated, e.g., from `output.cmd_string`/`prompt`).
- In `lua/hive/tools/consult.lua`:
  - Update `build_consult_description(allowed_names)` and add `build_consult_schema(allowed_names)` (deep-copied, omits `enum` when `#allowed_names == 0`). Expose `build_schema = build_consult_schema` on the returned tool table.
  - In `execute_consultation(args, parent_chat, callback, async_delivery)`, check `allowed, is_restricted = chat_config.get_allowed_subagents(parent_chat.bufnr, "consult")`. If `#allowed == 0` or not `vim.tbl_contains(allowed, args.advisor_type)`, return error naming `args.advisor_type` and listing allowed advisors (or `"No advisors are allowed for this chat/agent."`). Follow-ups (`args.follow_up and args.consultation_id`) bypass `execute_consultation` and continue working untouched.
- In `lua/hive/agents/init.lua`:
  - Add `M.sync_tool_schemas(chat)` checking `chat.tool_registry.in_use.task` and `chat.tool_registry.in_use.consult` and assigning `task_tool.build_schema(allowed_task)` / `consult_tool.build_schema(allowed_consult)` to `chat.tool_registry.schemas["<tool>task</tool>"]` / `["<tool>consult</tool>"]`.
  - Call `M.sync_tool_schemas(chat)` inside `M._apply_agent` right after `M._add_agent_tools(...)`.
  - Add a `User` autocmd for `"CodeCompanionChatToolAdded"` in `M._setup_chat_events()` that calls `M.sync_tool_schemas(chat)` when `event.data.tool == "task" or event.data.tool == "consult"`.

- [ ] **Step 4: Run restriction tests + existing subagent/agent tests**

Run: `make testFile FILE=tests/test_subagent_restrictions.lua && make testFile FILE=tests/test_subagent_tools.lua && make testFile FILE=tests/test_agents.lua`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lua/hive/tools/task.lua lua/hive/tools/consult.lua lua/hive/agents/init.lua tests/test_subagent_restrictions.lua
git commit -m "feat(subagents): enforce per-agent allowlists and per-chat tool schemas"
```

---

### Task 5: Interactive Agent & Model Picker (`snacks.picker` + Fallback), Winbar/Debug, and CC v20 Compat Tests

**Files:**
- Modify: `lua/hive/tools/subagent/model_picker.lua`
- Modify: `lua/hive/agents/navigation.lua:46-120`
- Modify: `lua/hive/agents/init.lua:344-358`
- Modify: `tests_compat/test_cc_api_compat.lua`
- Test: `tests/test_agent_picker.lua`

**Interfaces:**
- Consumes:
  - `hive.agents.registry` (`get_task_subagent_names`, `get_advisor_names`, `get`)
  - `hive.agents.chat_config` (`is_agent_allowed`, `toggle_agent`, `set_agent_model`, `set_all_models`, `reset`, `get_restriction_counts`, `get`)
  - `hive.tools.subagent.models` (`resolve_agent_model`, `get_reasoning_choices`, `get_chat_model_spec`)
  - `hive.agents` (`sync_tool_schemas`)
  - `hive.agents.navigation` (`refresh_winbar`)
  - `codecompanion.adapters.ui` (`get_adapters_list`, `list_http_models`) with fallback to `codecompanion.interactions.chat.keymaps.change_adapter`
  - Optional `snacks` (`snacks.picker.pick`)
- Produces:
  - `model_picker.open(chat)` / `model_picker.callback(chat)`
  - `model_picker.setup()` (registers `subagent_model` keymap with description `"[Agent] Configure subagents & models"`)
  - Testable helpers: `model_picker._build_items(chat)`, `model_picker._toggle_agents(chat, names)`, `model_picker._apply_chat_model_to_all(chat)`, `model_picker._clear_overrides(chat, names)`, `model_picker._reset_chat(chat)`, `model_picker._pick_model_spec(chat, opts, on_done)`

- [ ] **Step 1: Write failing tests in `tests/test_agent_picker.lua` and compat assertions in `tests_compat/test_cc_api_compat.lua`**

In `tests/test_agent_picker.lua`:
1. `_build_items(chat)` returns only `task` and `consult` agents (excludes `build`, `plan`, `swarm_worker`, `team_worker`), sorted `task` then `consult` alphabetically, with `enabled`, `kind`, `resolved` model info, and `overridden` flag.
2. `snacks.picker` integration (with mocked `package.loaded["snacks"]`):
   - `model_picker.callback(chat)` calls `snacks.picker.pick(opts)` with `focus = "list"`, non-colliding keymaps (`<CR>`/`<Space>` for toggle, `m`/`<M-m>` for set model, `p`/`<M-p>` for all→chat model, `M`/`<M-a>` for pick model for all, `x`/`<M-x>` for clear, `r`/`<M-r>` for reset; NO `<C-m>` key!).
   - Invoking the toggle action toggles availability in `chat_config`, syncs `chat.tool_registry.schemas`, refreshes winbar, and calls `picker:refresh()`.
   - Invoking the `p` action sets every `task`/`consult` agent to `models.get_chat_model_spec(chat)` in one call and refreshes the picker.
   - Invoking `x` on `"explorer"` after `p` reverts only `"explorer"` while keeping `"sage"` on the bulk model.
   - Invoking `r` resets `allowed_agents` and `model_overrides`, syncs schemas, and refreshes the picker.
   - Invoking `m` with `<Tab>`-selected items `{ "explorer", "analyzer" }` runs adapter → model → reasoning_effort (using `codecompanion.adapters.ui`) and applies the chosen spec to both agents; choosing `"(inherit from parent chat)"` stores `{ inherit = true }` and skips model/effort prompts; choosing a non-reasoning model skips the reasoning_effort prompt automatically.
3. Fallback when `snacks` is unavailable: `model_picker.callback(chat)` opens `vim.ui.select` action menu and handles "Switch all agents to current chat model" and "Reset all chat overrides".
4. Winbar (`navigation`): displays `agents: N/M` badge when `chat_config` has restricted agents, and omits the badge when unrestricted.

In `tests_compat/test_cc_api_compat.lua`:
- Add compat group pinning:
  - `codecompanion.adapters.ui` loads and exposes `get_adapters_list` and `list_http_models`.
  - `codecompanion.schema` loads and exposes `get_default` honoring `enabled(adapter)`.
  - `Chat.apply_settings` exists as a method on `codecompanion.interactions.chat`.
  - `ToolRegistry.tool_id("task")` returns `"<tool>task</tool>"` and `tool_registry.schemas` stores per-instance schemas.

- [ ] **Step 2: Run new tests to verify failures**

Run: `make testFile FILE=tests/test_agent_picker.lua`
Expected: FAIL (`_build_items` nil / legacy small/big picker behavior).

- [ ] **Step 3: Implement unified picker, winbar badge, and debug info**

- In `lua/hive/tools/subagent/model_picker.lua`:
  - Helper `get_adapters_ui()` tries `require("codecompanion.adapters.ui")` first, falling back to `require("codecompanion.interactions.chat.keymaps.change_adapter")`.
  - Implement `_build_items(chat)` collecting `task` and `consult` agents, resolving each via `models.resolve_agent_model(name, chat)`.
  - Implement `_pick_model_spec(chat, opts, on_done)`:
    1. Adapter select (`"(inherit from parent chat)"` as first item → calls `on_done({ inherit = true })`; otherwise proceed).
    2. Model select via `adapters_ui.list_http_models(resolved)` (auto-use default if `< 2` choices).
    3. Reasoning effort select via `models.get_reasoning_choices(adapter_name, model_id)` (skip automatically if `nil` or empty; otherwise offer `"(adapter default)"` + choices).
    4. Call `on_done({ adapter = adapter_name, model = model_id, reasoning_effort = effort })`.
  - Implement `_open_snacks(chat, snacks)` with:
    - `finder = function() return M._build_items(chat) end` (so `picker:refresh()` rebuilds live status/models!)
    - `format` showing `[✓]`/`[ ]`, aligned agent name, `task`/`consult`, and effective `adapter/model [effort]` (with `*` marker when `source == "override"`).
    - Custom `preview` rendering agent metadata (`name`, `kind`, `enabled`, effective model + source, `subagents`, `tools`) + system prompt (or `.md` file lines if `source_path` exists).
    - `focus = "list"`, non-colliding keymaps (`<Space>`, `<CR>`, `m`, `<M-m>`, `p`, `<M-p>`, `M`, `<M-a>`, `x`, `<M-x>`, `r`, `<M-r>`) in both `input.keys` and `list.keys` as appropriate.
    - Actions for `m` and `M` close the picker, run `_pick_model_spec`, apply via `chat_config`, notify, and re-open `M.open(chat)`.
  - Implement `_open_fallback(chat)` using `vim.ui.select` menu.
  - Update `M.setup()` description to `"[Agent] Configure subagents & models"`.
- In `lua/hive/agents/navigation.lua`:
  - In `build_winbar(bufnr)`, query `chat_config.get_restriction_counts(bufnr)`; if `is_restricted`, append a compact segment `fmt("%%#DiagnosticWarn#agents: %d/%d%%*", enabled, total)`.
- In `lua/hive/agents/init.lua`:
  - In `_setup_debug_keymap`, if `chat_config.get(chat.bufnr)` has active restrictions or `model_overrides`, append `-- Agents Allowed: N/M` and `-- Agent Overrides: ...` lines to the debug buffer.

- [ ] **Step 4: Run picker + compat + navigation tests**

Run:
```bash
make testFile FILE=tests/test_agent_picker.lua
nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests_compat/test_cc_api_compat.lua')"
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lua/hive/tools/subagent/model_picker.lua lua/hive/agents/navigation.lua lua/hive/agents/init.lua tests/test_agent_picker.lua tests_compat/test_cc_api_compat.lua
git commit -m "feat(picker): add interactive per-chat snacks agent & model picker"
```

---

### Task 6: Documentation & Full Verification

**Files:**
- Modify: `docs/guide/custom-agents.md`
- Modify: `docs/guide/agents.md`
- Modify: `docs/reference/config.md`
- Modify: `docs/reference/keymaps.md`

**Interfaces:**
- Documents all public config fields (`adapter`, `model`, `reasoning_effort`, `subagents`), per-chat picker keymaps (`gm` / `]m` and in-picker keys), and `small_model`/`big_model` fallback status.

- [ ] **Step 1: Update documentation files**

- Add `adapter`, `model`, `reasoning_effort`, and `subagents` frontmatter & Lua `definitions` examples (including preventing recursive `generic → generic` loops) to `docs/guide/custom-agents.md` and `docs/reference/config.md`.
- Document the interactive per-chat agent & model picker (`gm` / `]m`) and its keybindings (`<Space>`/`<CR>`, `<Tab>`, `m`, `p`, `M`, `x`, `r`) in `docs/guide/agents.md` and `docs/reference/keymaps.md`.

- [ ] **Step 2: Run the entire test suite, markdown verifier, and API compat suite**

Run:
```bash
make test
make verify-markdown
nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests_compat/test_cc_api_compat.lua')"
```
Expected: 100% PASS with 0 failures and 0 errors.

- [ ] **Step 3: Check formatting / git status and commit**

Run: `git status --short`
```bash
git add docs/guide/custom-agents.md docs/guide/agents.md docs/reference/config.md docs/reference/keymaps.md docs/superpowers/specs/2026-12-13-per-agent-models-and-picker-design.md docs/superpowers/plans/2026-12-13-per-agent-models-and-picker.md
git commit -m "docs: document per-agent models, subagent allowlists, and agent picker"
```
