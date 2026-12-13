# Per-Agent Model Configuration, Subagent Allowlists, and Interactive Chat Agent Picker

**Date:** 2026-12-13
**Scope:** `task` subagents and `consult` advisors in `hive.nvim`

---

## 1. Intent & Why

Currently, `hive.nvim` supports only two global model slots for subagents: `small_model` (all `task` subagents) and `big_model` (all `consult` advisors), set via config or `vim.g.HIVE_SMALL_MODEL` / `vim.g.HIVE_BIG_MODEL`. Additionally:

1. Users cannot configure a specific `adapter`, `model`, and `reasoning_effort` directly inside an agent's Lua definition or Markdown frontmatter.
2. Users cannot override a specific subagent's model or restrict which subagents are available for a single chat session on the fly (especially useful when CodeCompanion blocks mid-chat adapter switches on the main chat, or when only a single provider/model is currently working and all agents should temporarily route to it).
3. Subagents that have access to the `task` tool (e.g., a custom `generic` agent) can call `task` with their own `subagent_type` and enter an infinite recursive delegation loop because there is no per-agent allowlist of spawnable subagents.
4. The existing `lua/hive/tools/subagent/model_picker.lua` calls legacy functions on `codecompanion.interactions.chat.keymaps.change_adapter` that moved to `codecompanion.adapters.ui` in CodeCompanion v20.4.0.

This design replaces the coarse global `small`/`big` picker workflow with per-agent model & allowlist definitions, per-chat runtime overrides, dynamic per-chat tool schemas, and a unified interactive `snacks.picker` interface.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- Allow defining `adapter`, `model`, `reasoning_effort`, and `subagents` directly in Lua agent definitions (`agents.definitions`) and Markdown agent frontmatter (`.md`).
- Automatically ignore `reasoning_effort` when the resolved adapter/model does not support reasoning, leveraging CodeCompanion's schema `enabled(adapter)` mechanism.
- Provide a chat keymap opening a picker listing all available `task` and `consult` agents:
  - Restrict which `task`/`consult` agents are available in the current chat (all enabled by default).
  - Override `adapter` + `model` + `reasoning_effort` per agent (or for multiple `<Tab>`-selected agents) scoped to the current chat and its spawned subagent tree.
  - Switch **all** `task`/`consult` agents in the current chat to a single working model in one action (either matching the current chat's model in one keypress, or picking one adapter/model/effort to apply to all).
- Enforce per-agent `subagents` allowlists and per-chat restrictions both in the per-chat `task`/`consult` JSON schemas sent to the LLM and at runtime inside `task.lua` / `consult.lua`.

### Non-Goals
- `swarm` workers (`is_swarm = true`) and `team` workers (`is_team = true`) are explicitly out of scope for now.
- Changing the parent/primary chat's own adapter/model mid-conversation (CodeCompanion itself intentionally blocks cross-vendor adapter swaps after tool calls/reasoning).
- Persisting per-chat overrides across Neovim restarts.

### Anti-Goals
- **No silent coercion of disallowed subagents:** If a chat or agent restricts allowed subagents and the LLM requests a disallowed agent (such as `generic` calling `generic`), silently substituting `explorer` would hide the violation or break user intent. It must return an explicit error.
- **No mutating shared global tool schemas:** Per-chat schema filtering must operate on deep copies in `chat.tool_registry.schemas`, never mutating module-level `task.schema` / `consult.schema` tables.
- **No invalid JSON schemas:** When all `task` or `consult` agents are disabled for a chat/agent, never emit `enum = {}` (rejected by OpenAI/Gemini APIs).
- **No chat buffer context clutter:** Unlike `/skills`, enabling/restricting agents must not inject `<agent>` tags into the chat buffer's visible context section.

---

## 3. Constraints

- **Target CodeCompanion version:** pinned in `Makefile` (`CC_BRANCH ?= v20.4.0`, vendored in `deps/codecompanion.nvim`).
  - `codecompanion.chat(opts)` resolves `opts.params = { adapter = ..., model = ... }`, but does **not** forward `opts.settings` to `Chat.new()`. Settings overrides (like `reasoning_effort`) must be applied after chat creation via `child_chat:apply_settings(schema.get_default(child_chat.adapter, overrides))`.
  - Different HTTP adapters in CodeCompanion v20.4.0 use different schema keys for reasoning effort:
    - `["reasoning.effort"]`: `openai`, `openrouter`
    - `reasoning_effort`: `openai_legacy`, `deepseek`, `kimi` (and custom OpenAI-compatible adapters)
    - `thinking_level`: `gemini`
    - `thinkingLevel`: `gemini_legacy`
    - Adapters without any of these keys (e.g. `anthropic`, which uses `extended_thinking`/`thinking_budget`) safely ignore `reasoning_effort`.
  - Adapter and model listing UI helpers live in `codecompanion.adapters.ui` (`get_adapters_list`, `list_http_models`), with fallback to `codecompanion.interactions.chat.keymaps.change_adapter` for older CodeCompanion versions if needed.
  - Per-chat tool schemas live in `chat.tool_registry.schemas["<tool>task</tool>"]` and `chat.tool_registry.schemas["<tool>consult</tool>"]`. Adding a tool fires `User` event `CodeCompanionChatToolAdded`.
- **Optional `snacks.nvim` dependency:** Primary picker uses `snacks.picker` when installed (`pcall(require, "snacks")`); a `vim.ui.select` fallback must work when `snacks` is unavailable.
- **Backwards compatibility:** Existing `config.agents.small_model`, `config.agents.big_model`, `vim.g.HIVE_SMALL_MODEL`, `vim.g.HIVE_BIG_MODEL`, and `:Hive model` continue to work as lower-priority fallbacks so existing user configs and tests remain green.

---

## 4. Approaches Considered

### Approach 1 — Dynamic Per-Chat Tool Schemas + Interactive `snacks.picker` *(Selected)*
- Maintain a dedicated per-chat configuration store (cleaned up on `CodeCompanionChatClosed`) holding per-chat `allowed_agents` and `model_overrides` (including one-action bulk population for all agents).
- Inherit overrides and intersect restrictions down the spawned child-chat tree.
- Dynamically update deep-copied per-chat `chat.tool_registry.schemas` for `task` and `consult` whenever an agent activates, `task`/`consult` is added to a chat, or the user edits restrictions in the picker — backed by strict runtime validation in `task.lua` / `consult.lua`.
- Single interactive `snacks.picker` window with live refresh (`picker:refresh()`) for toggling availability, setting per-agent or multi-selected models, one-key "all → current chat model", "pick model for all", and reset.
- **Tradeoff:** Relies on `chat.tool_registry.schemas` structure in CodeCompanion (mitigated by pinning and testing it in `tests_compat/test_cc_api_compat.lua`). In return, the LLM never sees disallowed subagents in its tool schema and users can configure multiple agents in one pass without reopening the picker.

### Approach 2 — Static Global Schemas + System-Reminder Filtering + Multi-Step `/skills`-Style Picker *(Rejected)*
- Leave `task`/`consult` JSON schemas globally static; inject restrictions via a hidden `<system-reminder>` message and enforce at runtime.
- Picker closes after every action (confirm selection like `/skills`, separate action to change a single agent's model).
- **Why rejected:** The LLM still sees disallowed/recursive subagents in `enum` and wastes turns attempting invalid calls; configuring several agents requires reopening the picker repeatedly.

---

## 5. Detailed Design

### 5.1 Agent Definition & Markdown Frontmatter Schema

Extend `Hive.Agent` (in `lua/hive/agents/registry.lua`) and `Hive.MarkdownAgent` (in `lua/hive/agents/markdown.lua`) with four optional fields:

```lua
---@field adapter? string           -- CodeCompanion adapter name (e.g. "openai", "openrouter", "gemini")
---@field model? string             -- Model ID for that adapter (e.g. "gpt-5-mini", "anthropic/claude-sonnet-4")
---@field reasoning_effort? string  -- Reasoning effort level (e.g. "none"|"minimal"|"low"|"medium"|"high"|"xhigh"|"max")
---@field subagents? string[]       -- Allowlist of task/consult subagent names this agent may spawn (nil = unrestricted, {} = none)
```

Markdown frontmatter example:

```yaml
---
name: generic
type: subagent
description: General multi-step worker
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
```

**Parsing & validation rules (designer call):**
- `markdown.parse_file` and `markdown.register_from_dir` must preserve `adapter`, `model`, `reasoning_effort`, `subagents`, and `is_advisor` (fixing the current omission of `is_advisor` and `hooks` in `register_from_dir` if touched).
- Explicit `adapter` + `model` are separate fields because adapters like `openrouter` use slashes inside model IDs (e.g. `model: anthropic/claude-sonnet-4`).
- If an agent specifies `model` without `adapter`, the adapter is inherited from the parent chat and only `model` is overridden.
- If an agent specifies `adapter` without `model`, the adapter's own default model is used.
- If an agent specifies `reasoning_effort` without `adapter`/`model`, it applies on top of the inherited parent adapter/model.
- If `subagents` is present in frontmatter as a YAML list (including an empty list), store it as a `string[]` (normalized to trimmed lowercase names to match agent registry names). If omitted (`nil`), the agent imposes no own allowlist restriction.
- Note: YAML empty list `subagents: []` must be handled cleanly by both CodeCompanion's YAML parser and test stubs.

### 5.2 Per-Chat Configuration Store (`lua/hive/agents/chat_config.lua`)

Create a new focused module `hive.agents.chat_config` storing per-buffer state, cleaned up automatically on `CodeCompanionChatClosed` (wired in `lua/hive/agents/init.lua`):

```lua
---@class Hive.ModelSpec
---@field adapter? string
---@field model? string
---@field reasoning_effort? string
---@field inherit? boolean -- when true, bypasses agent/.md/legacy config and dynamically inherits parent chat adapter/model

---@class Hive.ChatAgentConfig
---@field allowed_agents? table<string, boolean>        -- nil = all task/consult agents allowed; table = explicit allowlist set
---@field model_overrides table<string, Hive.ModelSpec> -- per-agent overrides by agent name
```

**Key operations:**
- `get(bufnr)` / `clear(bufnr)`
- `is_agent_allowed(bufnr, agent_name)`: returns `true` when `allowed_agents == nil` or `allowed_agents[agent_name] == true`.
- `set_allowed_agents(bufnr, names_or_nil)`: sets the allowlist (passing `nil` resets to "all allowed").
- `toggle_agent(bufnr, agent_name)`: if `allowed_agents == nil`, initializes the set with all currently registered `task` + `consult` agent names first, then toggles `agent_name`. If toggling re-enables all registered `task` + `consult` agents, normalizes back to `nil` ("all allowed").
- `set_agent_model(bufnr, agent_name, spec_or_nil)`: sets/clears a per-agent override (`nil` clears the override so the agent reverts to its `.md`/definitions/legacy/parent default; `{ inherit = true }` explicitly forces dynamic inheritance from the parent chat, bypassing `.md`/definitions/legacy).
- `set_all_models(bufnr, spec_or_nil)`: *(designer call)* materializes `vim.deepcopy(spec)` into `model_overrides[name]` for every currently registered `task`/`consult` agent (or clears all entries when `spec == nil`). Because bulk application populates `model_overrides` per agent rather than a separate global slot, pressing `x` ("Clear override") on a single agent cleanly reverts just that agent back to its `.md`/config default while leaving the rest on the bulk model.
- `reset(bufnr)`: clears `allowed_agents` and `model_overrides`.

**Inheritance down the subagent tree (designer call):**
- When `lifecycle.spawn_child` creates a child chat from `parent_chat`:
  - The child's effective model overrides are looked up from its own `bufnr`, falling back up the hierarchy via `hierarchy.get_parent(bufnr)` (or inherited into the child's `chat_config` at spawn time — **inheriting a snapshot/reference or walking up `hierarchy.get_parent`?** Walking up `hierarchy.get_parent` dynamically is better: if the user changes an agent's model in the root chat while subagents are alive, any subsequent grandchild spawn immediately sees the updated override, and there is no stale copy to sync).
  - Similarly, the chat-level `allowed_agents` restriction walks up to the nearest ancestor with a non-nil `allowed_agents` (or intersects ancestor chat restrictions if a child chat itself was also edited via the picker).

### 5.3 Model Resolution Priority & `reasoning_effort` Application

#### Effective Model Resolution (`hive.tools.subagent.models` + `lifecycle.lua`)

Given `{ parent_chat, agent_name, model_type }`:

1. **Per-agent chat override** (walking up `parent_chat` → ancestors): `cfg.model_overrides[agent_name]`
   - If `override.inherit == true`, skip tiers (2)–(3) and jump directly to tier (4) (**Parent chat adapter/model**, with `source = "override"`).
2. **Agent definition / `.md` fields**: `agent.adapter`, `agent.model`, `agent.reasoning_effort`
3. **Legacy global `small_model` / `big_model`** (`vim.g.HIVE_{TYPE}_MODEL` / `config.agents.{type}_model`) — used only when none of (1)–(2) supplied an `adapter` or `model`.
4. **Parent chat adapter/model** (`parent_chat.adapter` name and resolved current model).

**Partial override filling (designer call):**
- If the winning tier specifies `model` without `adapter`, fill `adapter` from the parent chat's adapter.
- If the winning tier specifies `reasoning_effort` without `adapter`/`model` (for example, an `.md` agent that only sets `reasoning_effort: high`), fill `adapter` and `model` from the next tier down (legacy `small`/`big` or parent chat) while keeping `reasoning_effort`.
- If the winning tier specifies `adapter` without `model`, pass `adapter = <name>` with `model = nil` so CodeCompanion uses that adapter's default model.
- Retain `models.is_expensive_model(adapter, model)` warning check for the final resolved `(adapter, model)`.

**Helper API for UI & runtime:**
Expose `models.resolve_agent_model(agent_name, parent_chat)` returning:
```lua
{
  adapter = string|nil,
  model = string|nil,
  reasoning_effort = string|nil,
  source = "override" | "agent" | "legacy" | "parent",
}
```
Both `lifecycle.get_adapter_params` and the picker UI call this single source of truth so what the picker displays is guaranteed to match what gets spawned.

#### Applying `reasoning_effort` to Child Chats (`lifecycle.lua`)

Create a helper `models.apply_reasoning_effort(chat, reasoning_effort)` called in `lifecycle.create_child_chat` right after `codecompanion.chat(chat_opts)` returns `child_chat`:

1. If `not reasoning_effort` or `not child_chat.adapter` or `child_chat.adapter.type ~= "http"` or `not child_chat.adapter.schema`, return (no-op).
2. Find the reasoning effort schema key in `child_chat.adapter.schema` checking in order:
   `{ "reasoning.effort", "reasoning_effort", "thinking_level", "thinkingLevel" }`.
3. If no matching key exists, return (no-op).
4. Evaluate `schema_entry.enabled`: if `schema_entry.enabled == false` or (`type(schema_entry.enabled) == "function"` and not `schema_entry.enabled(child_chat.adapter)`), return (no-op — model does not support reasoning).
5. Check `schema_entry.choices` (calling it if function): if a non-empty list of valid choices is returned and `reasoning_effort` is not in that list, log a debug warning and do not force an invalid value (let schema default apply).
6. Apply via CodeCompanion's `schema.get_default`:
   ```lua
   local cc_schema = require("codecompanion.schema")
   local settings = cc_schema.get_default(child_chat.adapter, { [schema_key] = reasoning_effort })
   child_chat:apply_settings(settings)
   ```
7. Also expose `models.get_reasoning_choices(adapter_name, model_id)` (resolving the adapter with `{ model = model_id }` and checking the same schema keys + `enabled(adapter)` + `choices`) so the picker only prompts for `reasoning_effort` when the chosen adapter+model actually supports it, and shows the exact choices supported by that adapter+model.

### 5.4 Subagent Allowlist Resolution, Dynamic Tool Schemas & Runtime Enforcement

#### Effective Allowed Subagents (`hive.agents.chat_config`)

Provide a single resolver:
`chat_config.get_allowed_subagents(bufnr, kind)` where `kind` is `"task"` or `"consult"`.

Algorithm:
1. Start with all registered subagents of `kind`:
   - `"task"` → `registry.get_task_subagent_names()`
   - `"consult"` → `registry.get_advisor_names()`
2. Intersect with the active agent's `subagents` field on `bufnr` (if `agents.active(bufnr)` has an agent definition with `agent.subagents ~= nil`).
   - Note: `agent.subagents` is a unified list of allowed subagent names across both `task` and `consult` (so listing `explorer` and `sage` in `subagents` allows `explorer` for `task` and `sage` for `consult`, while disallowing `general`, `generic`, `reviewer`, etc.).
   - If `agent.subagents` is `{}` (empty table), the intersection is `{}` (cannot spawn any `task` or `consult` subagents).
3. Intersect with chat-level `allowed_agents` restrictions from `bufnr` and any ancestor buffers (via `hierarchy.get_parent`).
4. Return the sorted `string[]` of effective allowed names, plus a boolean `is_restricted` (`true` if either agent `subagents` or chat `allowed_agents` narrowed the set).

#### Dynamic Per-Chat Tool Schema Synchronization

Provide schema builder functions in `task.lua` (`build_schema(allowed_names)`) and `consult.lua` (`build_schema(allowed_names)`):
- Always returns a fresh deep-copied schema table.
- Description embeds the roster built **only** from `allowed_names` (via `registry.subagent_roster` filtered to `allowed_names`).
- If `#allowed_names > 0`:
  - `task`: sets `subagent_type.enum = allowed_names`, and `subagent_type.default` to `config.agents.default_task_subagent` if present in `allowed_names`, else `allowed_names[1]`.
  - `consult`: sets `advisor_type.enum = allowed_names`.
- If `#allowed_names == 0`:
  - Removes `enum` (never sends `enum = {}` to LLM APIs) and sets description to explicitly state that no `task` subagents / `consult` advisors are currently enabled for this chat/agent and the tool must not be called.

Provide `agents.sync_tool_schemas(chat)`:
- Checks `chat.tool_registry` (`in_use` and `schemas`).
- If `chat.tool_registry.in_use.task` is truthy, replaces `chat.tool_registry.schemas["<tool>task</tool>"]` with `task_tool.build_schema(allowed_task_names)`.
- If `chat.tool_registry.in_use.consult` is truthy, replaces `chat.tool_registry.schemas["<tool>consult</tool>"]` with `consult_tool.build_schema(allowed_consult_names)`.

**When `sync_tool_schemas(chat)` runs:**
1. Inside `agents._apply_agent` (right after `M._add_agent_tools`), so primary agents AND child subagents (like `generic`) immediately get their filtered schemas before their first submit.
2. Whenever the user changes `allowed_agents` or resets config in the picker for `chat`.
3. On `User` autocmd `CodeCompanionChatToolAdded` when `event.data.tool == "task"` or `"consult"` (covers chats where `task`/`consult` is added manually without `agents.activate`).

#### Runtime Enforcement in `task.lua` and `consult.lua`

- **`task.lua`:**
  - **Atomic pre-flight validation (designer call):** Validate *every* entry in `args.tasks` against `chat_config.get_allowed_subagents(parent_chat.bufnr, "task")` inside `execute_tasks` **before** `TaskBatch.new` and before spawning any child (applies identically to blocking and `async_delivery` modes, so a mixed parallel batch with any disallowed `subagent_type` fails immediately without spawning partial children).
  - If `subagent_type` is omitted/empty:
    - Pick `default_task_subagent` if it is in the allowed list, otherwise `allowed[1]`.
    - If `#allowed == 0`, immediately return error: `"No task subagents are allowed for this chat/agent."`
  - If `subagent_type` is explicitly provided and NOT in `allowed`:
    - When `is_restricted == true` (either agent `subagents` or chat picker restriction is active): immediately fail with a clear error listing the rejected subagent(s) and allowed subagents (e.g. `"Subagent 'generic' is not allowed for this chat/agent. Allowed subagents: explorer, analyzer"` or `"(none)"`). Do NOT fall back to `explorer`.
    - When `is_restricted == false`: preserve legacy behavior (if unknown name, fall back to `resolve_default_subagent_type()` with warning).
- **`consult.lua`:**
  - Validate `args.advisor_type` against `chat_config.get_allowed_subagents(parent_chat.bufnr, "consult")`.
  - If not allowed (and not a `follow_up` to an already-started consultation), immediately return error: `"Advisor '<name>' is not allowed for this chat/agent. Allowed advisors: ..."` (or `"No advisors are allowed for this chat/agent."`).

### 5.5 Interactive Agent & Model Picker (`lua/hive/tools/subagent/model_picker.lua` or `lua/hive/agents/picker.lua`)

We will replace the broken `model_picker.lua` implementation (keeping the module path or forwarding from `model_picker.lua` so existing requires/tests don't break) and bind it to the chat keymap `subagent_model` (`gm` / `]m`, description updated to `"[Agent] Configure subagents & models"`).

#### Items Displayed
All registered `task` subagents and `consult` advisors (excluding primary agents, `is_swarm`, `is_team`), sorted by kind (`task` first, then `consult`) and name.

Each row displays:
- Enabled checkbox: `[✓]` (highlighted `DiagnosticOk`) or `[ ]` (highlighted `Comment`)
- Agent name (`SnacksPickerLabel`)
- Kind badge: `task` / `consult`
- Effective model string from `models.resolve_agent_model(name, chat)`:
  - e.g. `openai/gpt-5-mini [low]` or `(inherit: copilot/claude-sonnet-4)`
  - Visual marker `*` (or distinct highlight like `DiagnosticWarn` / `Special`) when overridden for this chat (`source == "override"`).

#### Preview Pane (`snacks.picker`)
Custom preview function (or file preview when the agent was loaded from a `.md` file + metadata header):
- Shows agent metadata: `name`, `kind` (`task`/`consult`), `enabled` status, effective `adapter`/`model`/`reasoning_effort` (and its source), configured `subagents` allowlist, `tools`, and `system_prompt` (or `.md` file contents).

#### Keymaps & Actions Inside `snacks.picker`
Start with `focus = "list"` so single-key actions work immediately in every terminal (even without `<M-...>` or CSI-u support), while `/` switches to input fuzzy search. Note: avoid `<C-m>` since terminals without CSI-u equate `<C-m>` and `<CR>`.

| Key (`n` / `i`) | Action | Behavior |
|---|---|---|
| `<Space>` / `<CR>` (`n`), `<CR>` (`i`) | **Toggle availability** | Toggles enabled/disabled for `<Tab>`-selected items (or current item if none selected), syncs `chat.tool_registry.schemas`, calls `picker:refresh()`. |
| `<Tab>` / `<S-Tab>` (`n`/`i`) | **Multi-select** | Built-in `snacks.picker` `select_and_next` / `select_and_prev` for batch toggle or batch model change. |
| `m` (`n`), `<M-m>` (`n`/`i`) | **Set model for agent(s)** | Closes/suspends picker → runs Adapter → Model → Reasoning Effort (only if supported by chosen adapter+model) flow → applies override to the target agent(s) in `chat_config` → re-opens the agent picker with updated state. |
| `p` (`n`), `<M-p>` (`n`/`i`) | **All → current chat model** | **One-keypress action:** Reads `chat.adapter` + current chat model (and current chat reasoning effort if set in `chat.settings`), sets `chat_config.set_all_models(chat.bufnr, spec)`, notifies user, and calls `picker:refresh()`. |
| `M` (`n`), `<M-a>` (`n`/`i`) | **Pick one model for ALL agents** | Runs Adapter → Model → Reasoning Effort flow → applies to ALL `task`/`consult` agents via `chat_config.set_all_models(chat.bufnr, spec)` → re-opens agent picker. |
| `x` (`n`), `<M-x>` (`n`/`i`) | **Clear override for agent(s)** | Clears per-chat model override (`model_overrides[name] = nil`) for target agent(s) so they revert to their `.md`/config/legacy/parent default, calls `picker:refresh()`. |
| `r` (`n`), `<M-r>` (`n`/`i`) | **Reset all for this chat** | Resets `allowed_agents` (all enabled) and clears all model overrides for this chat, syncs schemas, calls `picker:refresh()`. |
| `q` / `<Esc>` (`n`) | **Close** | Closes picker (all changes are already live on the chat). |

**Adapter → Model → Reasoning Effort selection flow (fixing CC v20.4.0):**
1. Load `codecompanion.adapters.ui` (falling back to `codecompanion.interactions.chat.keymaps.change_adapter` if absent).
2. **Adapter selection:** `adapters_ui.get_adapters_list(current_adapter)` via `vim.ui.select` (which `snacks.nvim` automatically renders with its picker when `ui_select = true`). Include a top option `"(inherit from parent chat)"` which stores `{ inherit = true }` (explicitly forcing dynamic inheritance from the parent chat, bypassing `.md`/definitions/legacy; use `x` instead to revert to `.md`/config defaults).
3. **Model selection:** Resolve selected adapter via `codecompanion.adapters.resolve(selected_adapter)`, list models via `adapters_ui.list_http_models(resolved)`. If `< 2` models, use adapter default model directly without extra prompt.
4. **Reasoning effort selection:** Call `models.get_reasoning_choices(selected_adapter, selected_model)`.
   - If supported choices exist (e.g. `{"xhigh", "high", "medium", "low", "none"}`), prompt via `vim.ui.select` with `"(adapter default)"` first followed by the supported choices.
   - If not supported by that adapter+model, skip this step automatically (`reasoning_effort = nil`).

**Fallback when `snacks.nvim` is not installed (designer call):**
- Present a `vim.ui.select` menu with actions:
  - Toggle available agents (lists each agent with `[✓]`/`[ ]`)
  - Set model for an agent
  - Switch all agents to current chat model
  - Pick one model for all agents
  - Reset all chat overrides

### 5.6 UI Indicators & Diagnostics (Designer Calls)
- **Winbar (`lua/hive/agents/navigation.lua`):** No invasive changes required; optionally show a compact indicator when the current chat has restricted agents (e.g. `filtered: 2/7`) or keep winbar clean. *Call: leave winbar uncluttered unless restricted, and show a subtle `agents: N/M` badge only when `allowed_agents ~= nil`.*
- **Debug window (`lua/hive/agents/init.lua` `_setup_debug_keymap`):** Include per-chat active agent restriction count and model overrides alongside existing debug lines when present.
- **Keymap help (`lua/hive/keymap_help.lua`):** Automatically picks up the updated description of `subagent_model`.

### 5.7 Testing Strategy
- **Unit tests (MiniTest):**
  1. Markdown frontmatter & Lua `definitions` parsing of `adapter`, `model`, `reasoning_effort`, `subagents` (including empty list `subagents: []`, `model` without `adapter`, OpenRouter-style `provider/model` IDs).
  2. Model resolution priority chain (`override [including inherit sentinel] > agent > legacy small/big > parent`) and inheritance down parent → child → grandchild.
  3. `reasoning_effort` cross-adapter mapping (`reasoning.effort`, `reasoning_effort`, `thinking_level`), automatic ignoring when `enabled(adapter)` returns `false` or adapter lacks the key, and invalid-choice safety.
  4. `subagents` allowlist + per-chat `allowed_agents` intersection, dynamic per-chat `task`/`consult` schema generation (including empty-allowlist no-`enum` safety and non-mutation of global schemas), and runtime rejection of disallowed / recursive calls (e.g. `generic` attempting `task(generic)`).
  5. Picker action handlers (toggle, multi-select model set, one-key all-to-chat-model, pick model for all, reset) using mocked `snacks` and `vim.ui.select` fallback.
  6. Cleanup on `CodeCompanionChatClosed`.
- **Compat tests (`tests_compat/test_cc_api_compat.lua`):**
  - Pin `codecompanion.adapters.ui` (`get_adapters_list`, `list_http_models`), `codecompanion.schema.get_default`, `chat:apply_settings`, `chat.tool_registry.schemas`, and `CodeCompanionChatToolAdded` against vendored CodeCompanion v20.4.0.

---

## 6. What's Left to the Builder

- Exact module layout under `lua/hive/agents/` vs `lua/hive/tools/subagent/` (keeping `hive.tools.subagent.model_picker` as a working entry point so existing callers and test mocks don't break).
- Exact highlight group names and column alignment in the `snacks.picker` formatter and previewer.
- Whether `markdown.parse_file` also stores source file path (`agent.source_path`) on markdown agents to enhance the picker preview.
- Exact wording of user notifications and error messages (as long as disallowed-subagent errors clearly name the rejected agent and list the allowed ones).
- How `picker:refresh()` vs re-opening the picker behaves after the nested `vim.ui.select` adapter/model/effort prompts finish (must return cleanly to the updated agent picker without focus bugs).
