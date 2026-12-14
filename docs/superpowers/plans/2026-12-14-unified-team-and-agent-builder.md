# Unified Team Orchestration and Agent Builder Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the split `swarm`/`team` runtimes in `hive.nvim` with one unified, non-blocking, event-driven `hive.team` engine (plus a thin non-blocking `swarm` shim), extend per-role model & `reasoning_effort` selection (`gm`) to team presets and `agent_builder`, and add a decoupled `hive.builder` (`build_agent`) workflow with queue-based tool approval (`]c`) and `codecompanion-agentskills.nvim` integration.

**Architecture:** `lua/hive/team/` becomes the single persistent, DAG-capable, event-driven orchestration runtime using an explicit in-process event bus (`events.lua`), coalesced `delivery.lua` leader pushes, shared `status_board.lua` rendering, and `approval.lua` (`gts`) inheritance; `lua/hive/swarm/` becomes a thin non-blocking compatibility facade delegating into `hive.team`. Agent assembly lives in a decoupled `lua/hive/builder/` module (`build_agent` + `propose_agents`) that inspects live tools/MCP, enabled presets, and `codecompanion._extensions.agentskills`, queues validated blueprints for user review via `]c`, and hands immutable `blueprint_id` references back to the orchestrator.

**Tech Stack:** Neovim 0.11+ (LuaJIT 2.1, `vim.uv`, `vim.api`), CodeCompanion.nvim (`v20.4.0` pinned in `deps/codecompanion.nvim`), `codecompanion-agentskills.nvim` (optional runtime extension), `snacks.nvim` (optional picker with `vim.ui.select` fallback), `mini.test` (unit & compat test runner).

**Spec:** `docs/superpowers/specs/2026-12-14-unified-team-and-agent-builder-design.md`

## Global Constraints

- **Target CodeCompanion version:** `v20.4.0` (`deps/codecompanion.nvim`).
- **Dynamic single tools MUST use `visible = true`:** `Chat:check_context()` silently drops `visible = false` single tools outside registered groups on first submit.
- **Exclusive skills backend:** Skills MUST be discovered and injected strictly through `pcall(require, "codecompanion._extensions.agentskills")`. Zero `require("codecompanion.skills")` calls anywhere in `hive.nvim`.
- **Non-blocking everywhere:** Neither `team`, `build_agent`, nor the `swarm` shim may hold `opts.output_cb` waiting for workers or user approval.
- **Zero polling:** Workers without ready work start in `waiting` (0 LLM submits); workers sleep at 0 tokens in `idle` and wake strictly on runtime events. Prompts forbid polling loops.
- **Strict tool security boundary:** `tools` is omitted from `lua/hive/tools/team.lua`'s public `MemberSpec` schema and explicitly rejected if passed. Presets always use their registered toolset; custom toolsets MUST go through `build_agent` + `]c` approval and frozen `blueprint_id`. Legacy `swarm` shim caps requested `tools` strictly to a subset of `team_worker`'s registered toolset.
- **Approval UX — Variant 1 ONLY:** Blueprint approval opens ONLY via user keymap (`]c`, `agents.keymap.approve_blueprints`) / `:Hive approve`. Zero auto-popups, zero `auto_open_approval` config option.
- **Fault isolation & `paused` steering:** Single-worker failure never kills the team. User stop enters `paused` with `config.tools.interrupt_grace_ms` + `InsertEnter`/`InsertCharPre` (`grace_rearm_debounce_ms`) re-arm; `paused` never auto-wakes on `send_message`/`reconcile()`; grace expiry emits `member_paused` and releases wave quiescence while keeping the worker alive and resumable.
- **Backwards-compatible `.md` allowlists:** Existing `subagents:` frontmatter stays scoped to `task`/`consult`; `team_presets:` restricts `team` presets on primary agents; `gm` toggles all 4 kinds (`task`, `consult`, `team`, `builder`). Never emit `enum = {}` in JSON schemas.
- **Optional `snacks.nvim`:** Both `gm` and `]c` work with `snacks.picker` when installed and degrade cleanly to `vim.ui.select`.

## Review Focus

1. **Stale/closed parent buffer during coalesced delivery or blueprint approval:** Closing the leader chat (`CodeCompanionChatClosed` / `BufWipeout`) while the 250ms coalesce timer is armed or blueprints sit in `]c` must cancel timers, purge pending/approved blueprints, and no-op safely without invalid-buffer or fast-context (`E5560`) errors. *(Tested in Tasks 4 & 5)*
2. **`codecompanion-agentskills.nvim` absent or skill disappearing after approval:** Missing `agentskills` must yield an empty catalog without error and never touch `codecompanion.skills`; a skill deleted between approval and spawn must log a warning and skip cleanly without aborting spawn. *(Tested in Task 5)*
3. **Partial batch approval & defer (`q` mid-batch):** In a 2-blueprint batch, approving blueprint 1 and pressing `q` (defer) on blueprint 2 must keep blueprint 2 pending without firing premature/duplicate delivery, and later rejecting blueprint 2 with a reason must deliver one consolidated summary covering both `bp_1` (approved) and blueprint 2 (rejected). *(Tested in Task 6)*
4. **Cascading dependency block/cancellation mid-DAG:** When Task A becomes `blocked` or `cancelled` and Task B depends on Task A, a worker waiting on Task B must not wake prematurely or hang silently; the runtime must emit a `deadlock` event to the leader while healthy teammates continue. *(Tested in Tasks 3 & 7)*
5. **Insert-mode guard buffer scoping & one-shot `InsertLeave` flush:** Typing in Insert mode in a *different* buffer must NOT defer leader delivery, while typing in Insert mode inside the leader buffer must defer until `InsertLeave` and flush queued results exactly once. *(Tested in Task 1)*

---

## File Structure

| Action | Path | Responsibility |
|---|---|---|
| Modify | `lua/hive/tools/subagent/delivery.lua` | Insert-mode guard (`user_is_typing_in`) + one-shot `InsertLeave` flush. |
| Modify | `lua/hive/tools/subagent/approval.lua` | Include `team`/`swarm`/`agent_builder` children in `gts` inheritance & live-sync. |
| Modify | `lua/hive/agents/registry.lua` | Built-in `implementer`, `tester`, `validator`, updated `team_worker`, `agent_builder` (`is_builder`), `get_builder_names()`; replace `"swarm"` with `"team"` + `"build_agent"` in `build`. |
| Modify | `lua/hive/agents/markdown.lua` | Parse & register `is_team`, `is_builder`, `skills`, `team_presets` (including explicit `team_presets: []`). |
| Modify | `lua/hive/agents/chat_config.lua` | Extend configurable agents & `get_allowed_subagents` to `task \| consult \| team \| builder` with `team_presets` isolation. |
| Modify | `lua/hive/tools/subagent/lifecycle.lua` | Accept optional `model_spec_override` in `create_child_chat` / `get_adapter_params`. |
| Modify | `lua/hive/tools/subagent/model_picker.lua` | Render `task`, `consult`, `team`, `builder` rows + `skills` in preview. |
| Modify | `lua/hive/team/state.lua` | Member states (`waiting\|running\|idle\|paused\|failed\|stopped`), preset/blueprint metadata, advisory file locks, role lookup. |
| Modify | `lua/hive/team/tasks.lua` | DAG `dependencies[]`, priority, positional ID normalization, cycle/missing-dep validation, atomic `claim_next`, broken-dep & validation-dep helpers. |
| Modify | `lua/hive/team/messages.lua` | Peer-to-peer + leader + broadcast messaging with `type` & `priority`. |
| Modify | `lua/hive/team/hooks.lua` | Gated `auto_validation` (live validator present + no downstream validation dep) and `TeammateIdle` auto-claim. |
| Create | `lua/hive/team/events.lua` | Synchronous `TeamEventBus` + 250ms coalescing `LeaderNotifier` pushing `<team_events>` via `delivery.lua`. |
| Modify | `lua/hive/team/runtime.lua` | Event-driven `TeamRuntime` & `TeammateRuntime` (0-token `waiting`, instant `wake`, `CHATDONE_DEDUP_MS`, fault isolation, `paused` + `interrupt_grace_ms`, `status_board` provider, `approval.lua`, blueprint spawn). |
| Modify | `lua/hive/team/worker.lua` | Unified worker tools (`claim_task`, `complete_task`, `block_task`, `release_task`, `send_message`, `get_team_status`, `lock_file`, `unlock_file`) + compat aliases. |
| Modify | `lua/hive/tools/team.lua` | Non-blocking leader `team` tool, dynamic `build_schema(allowed_presets)`, strict no-`tools` security boundary & immutable `blueprint_id`. |
| Create | `lua/hive/builder/skills.lua` | Exclusive `codecompanion._extensions.agentskills` discovery + `<agent-skill>` & `context_items` injection. |
| Create | `lua/hive/builder/catalog.lua` | Live tools/MCP + enabled `team` presets + `agentskills` snapshot, risk tags, hard exclusions, spec validation. |
| Create | `lua/hive/builder/blueprints.lua` | Per-chat `pending` queue + immutable `approved` store (`bp_N`), batch-settled delivery via `delivery.lua`, close cleanup. |
| Create | `lua/hive/builder/approval_ui.lua` | Variant 1 ONLY (`]c`) `snacks.picker` + `vim.ui.select` checklist (tools, skills, model/reasoning, approve/reject/defer). |
| Create | `lua/hive/builder/runner.lua` | Async `agent_builder` child-chat runner, `propose_agents` tool, `status_board` provider. |
| Create | `lua/hive/builder/init.lua` | Public facade & keymap registration (`setup()`, `open_approval(chat)`, `pending_count(bufnr)`, `clear(bufnr)`). |
| Create | `lua/hive/tools/build_agent.lua` | Non-blocking `build_agent` tool with dynamic `build_schema(enabled, allowed_presets)`. |
| Modify | `lua/hive/swarm/*.lua` | Thin non-blocking compatibility facade over `hive.team` with `team_worker` tool cap and `auto_validation = false`. |
| Modify | `lua/hive/tools/init.lua`, `lua/hive/config.lua`, `lua/hive/agents/init.lua`, `lua/hive/agents/navigation.lua`, `lua/hive/agent_manager.lua`, `lua/hive/agents/prompts/build/{default,openai}.md`, `plugin/hive.lua` | Tool registration, `]c` keymap, schema sync, winbar/Chat Hub/debug indicators, `:Hive approve`, updated `build` prompts. |
| Create/Modify | `tests/test_delivery_insert_guard.lua`, `tests/test_approval_inherit.lua`, `tests/test_markdown_agents.lua`, `tests/test_agent_models.lua`, `tests/test_agent_picker.lua`, `tests/test_chat_config.lua`, `tests/test_team.lua`, `tests/test_team_dag_and_events.lua`, `tests/test_team_leader_delivery.lua`, `tests/test_agent_builder.lua`, `tests/test_swarm.lua`, `tests_compat/test_cc_api_compat.lua` | Unit and CodeCompanion v20.4.0 API compatibility test coverage. |

---

### Task 1: Delivery Insert-Mode Deferral & Team Approval Inheritance

**Files:**
- Modify: `lua/hive/tools/subagent/delivery.lua:37-159`
- Modify: `lua/hive/tools/subagent/approval.lua:51-75`
- Create: `tests/test_delivery_insert_guard.lua`
- Modify: `tests/test_approval_inherit.lua`

**Interfaces:**
- Consumes: existing `hive.tools.subagent.delivery.request_delivery(chat, id, result, is_error, opts)` and `hive.tools.subagent.approval`.
- Produces:
  - `delivery.request_delivery(chat, id, result, is_error, opts)` — unchanged signature; now defers delivery when `nvim_get_current_buf() == chat.bufnr` and `nvim_get_mode().mode` starts with `i`/`R`/`s`/`S`, flushing once on `InsertLeave`.
  - `approval.on_child_spawned(parent_chat, child_bufnr)` and `approval.push_to_children(parent_bufnr)` — now include `team:*`, `swarm:*`, `team_worker`, `implementer`, `tester`, `validator`, and `agent_builder` descendants.

- [ ] **Step 1: Write failing tests for Insert-mode deferral and approval inheritance inclusion**

Create `tests/test_delivery_insert_guard.lua` testing:
1. `"defers delivery while user is in Insert mode in parent chat and flushes once on InsertLeave"` — stub `vim.api.nvim_get_current_buf` to return `chat.bufnr` and `vim.api.nvim_get_mode` to return `{ mode = "i" }`; call `delivery.request_delivery(chat, "b1", "done", false)`; assert `chat.submits == 0`; switch stubbed mode to `{ mode = "n" }` and trigger `nvim_exec_autocmds("InsertLeave", { buffer = chat.bufnr })`; wait via `vim.wait`; assert `chat.submits == 1`; trigger `InsertLeave` a second time and assert `chat.submits == 1` (no duplicate flush).
2. `"delivers immediately when user is in Insert mode in a different buffer"` — stub `nvim_get_current_buf` to return another buffer and `nvim_get_mode` to `{ mode = "i" }`; call `delivery.request_delivery`; assert `chat.submits == 1`.

Update `tests/test_approval_inherit.lua`: replace the legacy exclusion assertions (`swarm`/`team` excluded) with assertions that `team:backend`, `implementer`, and `agent_builder` children inherit parent mode on `on_child_spawned` and receive live updates on `push_to_children`.

- [ ] **Step 2: Run tests to verify they fail**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_delivery_insert_guard.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_approval_inherit.lua')"`
Expected: FAIL (delivery submits immediately during Insert mode; approval still skips `team:`/`agent_builder` children).

- [ ] **Step 3: Implement Insert-mode guard in `delivery.lua` and remove team/swarm exclusion in `approval.lua`**

- In `lua/hive/tools/subagent/delivery.lua`:
  - Add local `user_is_typing_in(bufnr)` checking `api.nvim_get_current_buf() == bufnr` and mode prefix `i|R|s|S`.
  - In `chat_is_idle(chat)`: return `false` when `user_is_typing_in(chat.bufnr)`.
  - Inside `request_delivery` when arming the per-chat augroup (and whenever `deliver_next` defers due to typing), ensure an `InsertLeave` autocmd on `chat.bufnr` (in the same `HiveTaskDelivery:<bufnr>` augroup, checking `pending_results[chat]` so idle `InsertLeave` is a no-op) schedules `deliver_next(current)` after verifying `api.nvim_buf_is_valid(chat.bufnr)` and `Chat.buf_get_chat(chat.bufnr) == chat`.
- In `lua/hive/tools/subagent/approval.lua`:
  - Remove `_is_excluded_child` filtering from `_collect_descendants` and `on_child_spawned` so all child chats (`task`, `consult`, `team`, `swarm`, `builder`) participate in `gts` inheritance and live-sync.

- [ ] **Step 4: Run tests to verify they pass**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_delivery_insert_guard.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_approval_inherit.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_async_task_delivery.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/tools/subagent/delivery.lua lua/hive/tools/subagent/approval.lua tests/test_delivery_insert_guard.lua tests/test_approval_inherit.lua
git commit -m "feat(subagent): defer delivery in Insert mode and inherit approvals for team/builder"
```

---

### Task 2: Built-In Team Presets, `agent_builder`, Markdown Frontmatter, `chat_config`, `lifecycle` & `gm` Picker

**Files:**
- Modify: `lua/hive/agents/registry.lua`
- Modify: `lua/hive/agents/markdown.lua`
- Modify: `lua/hive/agents/chat_config.lua`
- Modify: `lua/hive/tools/subagent/lifecycle.lua:23-160`
- Modify: `lua/hive/tools/subagent/model_picker.lua:82-360`
- Modify: `lua/hive/agents/init.lua:228-243,851-881`
- Modify: `tests/test_markdown_agents.lua`, `tests/test_agent_models.lua`, `tests/test_agent_picker.lua`, `tests/test_chat_config.lua`

**Interfaces:**
- Consumes: `hive.tools.subagent.models.resolve_agent_model`, `models.apply_reasoning_effort`.
- Produces:
  - `registry.agents`: built-ins `team_worker`, `implementer`, `tester`, `validator` (`is_team = true`) and `agent_builder` (`is_builder = true`).
  - `registry.get_builder_names() -> string[]` and `registry.get_subagent_names({ advisor?, swarm?, team?, builder? }) -> string[]`.
  - `markdown.parse_file(path)` parses optional `is_team`, `is_builder`, `skills` (`string[]|nil`), `team_presets` (`string[]|nil`, preserving explicit `team_presets: []` as `{}`).
  - `chat_config.get_allowed_subagents(bufnr, kind)` where `kind` is `"task" | "consult" | "team" | "builder"` (`"task"`/`"consult"` intersect `agent.subagents`; `"team"` intersects `agent.team_presets` only; `"builder"` does not intersect `agent.subagents`; all 4 intersect `gm` `allowed_agents`).
  - `lifecycle.create_child_chat({ parent_chat, auto_submit?, model_type?, agent_name?, model_spec_override? }) -> child_chat|nil` where `model_spec_override` (`Hive.ModelSpec`) takes top priority over `gm` override / `.md` / legacy / parent.
  - `model_picker._build_items(chat)` returns items sorted by kind (`task`, `consult`, `team`, `builder`) then alphabetically, with `skills` rendered in preview.
  - `agents.sync_tool_schemas(chat)` syncs `"task"`, `"consult"`, `"team"`, and `"build_agent"` when present in `in_use` and exposing `build_schema`.

- [ ] **Step 1: Write failing tests for presets, frontmatter, `chat_config` scoping, `model_spec_override`, and `gm` picker**

Add test cases across:
- `tests/test_markdown_agents.lua`: parsing `is_team: true`, `is_builder: true`, `skills: [tdd, postgres]`, `team_presets: [implementer, tester]`, explicit `team_presets: []` (returns `{}` vs bare/omitted returning `nil`), and verifying `register_from_dir` preserves all four fields.
- `tests/test_chat_config.lua`:
  - `get_allowed_subagents(bufnr, "team")` returns `implementer`, `team_worker`, `tester`, `validator`.
  - `get_allowed_subagents(bufnr, "builder")` returns `{ "agent_builder" }`.
  - An active primary agent with `subagents = { "explorer", "sage" }` restricts `"task"`/`"consult"` ONLY and leaves `"team"` and `"builder"` unrestricted; setting `team_presets = { "implementer" }` restricts `"team"` to `{ "implementer" }`; `team_presets = {}` restricts `"team"` to `{}`.
  - `set_all_models` and `toggle_agent` cover all 4 kinds.
- `tests/test_agent_models.lua`: `lifecycle.create_child_chat` with `model_spec_override = { adapter = "gemini", model = "gemini-2.5-pro", reasoning_effort = "high" }` overrides a per-chat `gm` override on `implementer` and calls `apply_reasoning_effort`.
- `tests/test_agent_picker.lua`: update `_build_items` test to expect `task`, `consult`, `team` (`implementer`, `team_worker`, `tester`, `validator`), and `builder` (`agent_builder`) in kind order, excluding `build`, `plan`, and `swarm_worker`; verify preview includes `Skills:` when configured on an agent.

- [ ] **Step 2: Run tests to verify they fail**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_markdown_agents.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_chat_config.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_models.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_picker.lua')"`
Expected: FAIL on all new assertions.

- [ ] **Step 3: Implement registry presets, markdown fields, `chat_config` 4-kind support, `lifecycle` override, `model_picker`, and `agents.sync_tool_schemas`**

- `lua/hive/agents/registry.lua`:
  - Add `is_builder?: boolean`, `skills?: string[]`, `team_presets?: string[]` fields to `Hive.Agent`.
  - Add built-ins `implementer`, `tester`, `validator` (`is_team = true`), update `team_worker` prompt (explicitly forbidding polling loops and referencing unified team worker tools `claim_task`, `complete_task`, `block_task`, `release_task`, `send_message`, `get_team_status`, `lock_file`, `unlock_file`), and add `agent_builder` (`type = "subagent"`, `is_builder = true`, read-only tools `read_file`, `file_search`, `list_directory`, `grep_search`, plus `propose_agents`).
  - Update `get_subagent_names(filter)` to handle `filter.builder`; update `get_task_subagent_names()` to pass `builder = false`; add `get_builder_names()`.
- `lua/hive/agents/markdown.lua`:
  - Parse `is_team = frontmatter.is_team == true`, `is_builder = frontmatter.is_builder == true`, `skills = normalize_name_list(frontmatter.skills)` (preserving original skill case/hyphenation, trimmed), and `team_presets = normalize_allowlist(frontmatter.team_presets, frontmatter_yaml, "team_presets")` (reusing the explicit `[]` check pattern from `normalize_subagents`).
  - Preserve `is_team`, `is_builder`, `skills`, `team_presets` in `register_from_dir`.
- `lua/hive/agents/chat_config.lua`:
  - Include `registry.get_team_names()` and `registry.get_builder_names()` in `all_configurable_agent_names()`.
  - Extend `get_allowed_subagents(bufnr, kind)` for `"team"` (intersect `agent_def.team_presets`, never `agent_def.subagents`) and `"builder"` (chat `allowed_agents` only).
- `lua/hive/tools/subagent/lifecycle.lua`:
  - In `get_adapter_params(args)` and `create_child_chat(args)`: if `args.model_spec_override` is present, resolve it first (supporting `{ inherit = true }`, partial `model`-only, or full `{ adapter, model, reasoning_effort }`) before falling through to `models.resolve_agent_model`.
- `lua/hive/tools/subagent/model_picker.lua`:
  - Append `registry.get_team_names()` (`"team"`) and `registry.get_builder_names()` (`"builder"`) in `_build_items(chat)`.
  - Render `Skills:` line in `build_preview_lines(item)` when `agent.skills` is non-empty.
- `lua/hive/agents/init.lua`:
  - In `CodeCompanionChatToolAdded` autocmd: trigger `M.sync_tool_schemas(chat)` for `"task"`, `"consult"`, `"team"`, and `"build_agent"`.
  - In `M.sync_tool_schemas(chat)`: sync `schemas["<tool>team</tool>"]` (using `hive.tools.team.build_schema(allowed_team)`) and `schemas["<tool>build_agent</tool>"]` (using `hive.tools.build_agent.build_schema(builder_enabled, allowed_team)`) when present.

- [ ] **Step 4: Run tests to verify they pass**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_markdown_agents.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_chat_config.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_models.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_picker.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agents/registry.lua lua/hive/agents/markdown.lua lua/hive/agents/chat_config.lua lua/hive/tools/subagent/lifecycle.lua lua/hive/tools/subagent/model_picker.lua lua/hive/agents/init.lua tests/test_markdown_agents.lua tests/test_chat_config.lua tests/test_agent_models.lua tests/test_agent_picker.lua
git commit -m "feat(agents): add team presets, agent_builder, markdown skills/team_presets, and 4-kind gm picker"
```

---

### Task 3: Unified Team State, Advisory Locks, DAG Task Store, Mailbox & Gated Hooks

**Files:**
- Modify: `lua/hive/team/state.lua`
- Modify: `lua/hive/team/tasks.lua`
- Modify: `lua/hive/team/messages.lua`
- Modify: `lua/hive/team/hooks.lua`
- Create: `tests/test_team_dag_and_events.lua`

**Interfaces:**
- Consumes: none (pure Lua data stores + `vim.uv.hrtime`).
- Produces:
  - `TeamState`: member fields `{ id, name, role, category, preset?, blueprint_id?, system_prompt, tools, status, bufnr?, current_task_id?, last_activity_at, tools_used, tasks_completed }`; lock methods `acquire_lock(member_name, path, timeout_ms?) -> boolean, string?`, `release_lock(member_name, path) -> boolean`, `release_agent_locks(member_name)`, `is_locked(path) -> boolean, string?`, `lock_count() -> number`; `has_live_member_with_role(role) -> boolean`, `increment_member_completed(name)`.
  - `TeamTaskStore`:
    - `normalize_batch(tasks, existing_ids?) -> table[]` (assigns `task_N`, maps positional `"1"`/`"2"` deps to resolved IDs).
    - `validate_dag(candidate_tasks, existing_tasks?) -> boolean has_err, string? err` (detects duplicate IDs, missing dependency IDs, and DFS cycles).
    - `add_batch(tasks) -> Hive.TeamTask[]|nil, string?` (atomic: validates entire batch before mutating).
    - `are_dependencies_met(task) -> boolean`, `has_broken_dependency(task) -> boolean, string?` (true if any dependency is `cancelled`, `blocked`, or `failed`).
    - `claim_next(member_name, role, category?) -> Hive.TeamTask|nil` (highest priority `critical > high > medium > low`, FIFO tiebreak, matching explicit `owner == member_name` or unowned matching `category`/`target_role`, deps met).
    - `has_claimable_for(member_name, role, category?) -> boolean`, `has_any_claimable() -> boolean`, `has_unresolved() -> boolean`, `get_blocking_deps(task) -> string[]`, `has_validation_for(source_task_id) -> boolean`.
  - `TeamMailbox`: `send({ from, to, type, content, priority, task_id? })`, `read(recipient, { mark_read?, include_broadcast? })`, `count_unread(recipient)`, `recent(recipient, limit?)` — now supports peer recipients and excludes sender from receiving their own broadcast (`"*"`).
  - `TeamHooks`: `TaskCompleted` auto-validation gated on `team:has_live_member_with_role(validator_role)` AND `not team.tasks:has_validation_for(task.id)`.

- [ ] **Step 1: Write failing unit tests for DAG store, locks, peer mailbox, and gated `auto_validation`**

Create `tests/test_team_dag_and_events.lua` with tests:
1. `"tasks: validates DAG cycles, missing deps, positional aliases, and priority ordering"` — rejects A↔B cycle and missing dep without mutating store; normalizes `dependencies = { "1" }` → `{ "task_1" }`; claims `critical` before `medium` only after dependencies complete.
2. `"tasks: detects broken dependency when upstream task is cancelled or blocked"` — Task B depends on Task A; blocking or cancelling Task A makes `has_broken_dependency(task_b) == true` and `claim_next` returns `nil` (Review Focus #4).
3. `"state: advisory file locks enforce mutual exclusion, timeout expiry, and release_agent_locks"` — `acquire_lock("a", "foo.lua")` blocks `"b"`, re-acquiring by `"a"` succeeds, `release_agent_locks("a")` frees `"foo.lua"`.
4. `"messages: peer-to-peer delivery and broadcast excludes sender"` — `send({ from = "a", to = "b", type = "peer", content = "hi" })` unread by `"b"` only; `send({ from = "a", to = "*", content = "all" })` readable by `"b"`, NOT `"a"`.
5. `"hooks: auto_validation fires only when live validator exists and no explicit downstream validation task exists"` — without a live `validator` teammate, `TaskCompleted` creates 0 validation tasks; with a live `validator` and an explicit downstream `kind = "validation"` task depending on `task_1`, creates 0 duplicate tasks; with a live `validator` and no downstream validation, creates 1 validation task.

- [ ] **Step 2: Run tests to verify they fail**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_dag_and_events.lua')"`
Expected: FAIL (missing DAG/lock/gating methods).

- [ ] **Step 3: Implement updates in `state.lua`, `tasks.lua`, `messages.lua`, and `hooks.lua`**

- `lua/hive/team/state.lua`: add `category`, `preset`, `blueprint_id`, `tasks_completed`, `locks` table (`LOCK_TIMEOUT_MS = 30000`), lock methods, `has_live_member_with_role`, `increment_member_completed`.
- `lua/hive/team/tasks.lua`: add `dependencies`, `category`, `PRIORITY_ORDER = { critical = 1, high = 2, medium = 3, low = 4 }` (default `"medium"`, accepting legacy `"normal"` → priority 3 and `"urgent"` → priority 1), `normalize_batch`, `validate_dag`, `add_batch`, `are_dependencies_met`, `has_broken_dependency`, `claim_next`, `has_claimable_for`, `has_any_claimable`, `has_unresolved`, `get_blocking_deps`, `has_validation_for`. Preserve backwards-compatible `add`, `assign`, `update`, `start`, `complete`, `block`, `get_next_unassigned_for_role`, `counts`.
- `lua/hive/team/messages.lua`: in `read(recipient, opts)`, when `message.to == "*"`, skip if `message.from == recipient`.
- `lua/hive/team/hooks.lua`: gate `auto_validation` on `(team.has_live_member_with_role and team:has_live_member_with_role(validator_role))` AND `not (team.tasks and team.tasks.has_validation_for and team.tasks:has_validation_for(task.id))`.

- [ ] **Step 4: Run tests to verify they pass**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_dag_and_events.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/team/state.lua lua/hive/team/tasks.lua lua/hive/team/messages.lua lua/hive/team/hooks.lua tests/test_team_dag_and_events.lua
git commit -m "feat(team): add DAG dependencies, advisory locks, peer mailbox, and gated auto_validation"
```

---

### Task 4: Synchronous Event Bus & 250ms Coalesced Leader Notifier

**Files:**
- Create: `lua/hive/team/events.lua`
- Create: `tests/test_team_leader_delivery.lua`

**Interfaces:**
- Consumes: `hive.tools.subagent.delivery.request_delivery(chat, id, result, is_error, opts)`.
- Produces:
  - `TeamEventBus.new() -> TeamEventBus`: `on(event_name, handler) -> unsub`, `emit(event_name, payload)`, `clear()`.
  - `LeaderNotifier.new({ team_id, team_name, manager_chat, coalesce_ms?, get_snapshot: fun(): table }) -> LeaderNotifier`:
    - `record_passive(summary_item)` — marks `dirty = true` without arming push timer.
    - `notify_attention(kind, summary, is_error?)` — enqueues active event (`task_blocked` | `member_failed` | `member_paused` | `deadlock` | `question` | `urgent`) and arms the `coalesce_ms` (default `250`) libuv timer.
    - `check_quiescence(snapshot)` — when `snapshot.running == 0 and snapshot.in_grace == 0 and snapshot.claimable == 0 and self._dirty`, queues a `wave_complete` summary and arms the coalesce timer; no-op if `not self._dirty` (anti-ack-loop!).
    - `flush_now()` — cancels timer and delivers batched `<team_events team="...">` once via `delivery.request_delivery(..., { tag_prefix = "[team_events team=%s]" })` if `manager_chat.bufnr` is still valid; clears pending & `_dirty`.
    - `destroy()` — safely closes libuv timer and clears buffered events.

- [ ] **Step 1: Write failing tests for event bus and coalesced leader delivery**

Create `tests/test_team_leader_delivery.lua` testing:
1. `"passive updates never wake leader; bare idle without changes never wakes leader (anti-ack-loop)"` — call `record_passive` while `running = 1` → 0 deliveries; call `check_quiescence` when `_dirty == false` → 0 deliveries.
2. `"coalesces multiple attention events within 250ms into a single <team_events> delivery"` — call `notify_attention("task_blocked", ...)` and `notify_attention("question", ...)` back-to-back with `coalesce_ms = 20`; wait 60ms; assert `delivery.request_delivery` called **once** with `tag_prefix == "[team_events team=%s]"` containing both events inside `<team_events>`.
3. `"wave quiescence waits while running > 0 or paused in_grace > 0, then delivers once settled"` — `record_passive` + `check_quiescence({ running = 0, in_grace = 1, claimable = 0 })` → 0 deliveries; then `check_quiescence({ running = 0, in_grace = 0, claimable = 0 })` → 1 delivery after coalesce window; repeating `check_quiescence` again → still 1 delivery.
4. `"closing parent buffer or destroy() while coalesce timer is armed cancels cleanly with 0 errors and 0 deliveries"` (Review Focus #1) — arm timer, delete buffer (or call `destroy()`), wait past coalesce window, assert 0 deliveries and no Lua error.

- [ ] **Step 2: Run tests to verify they fail**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_leader_delivery.lua')"`
Expected: FAIL (`module 'hive.team.events' not found`).

- [ ] **Step 3: Implement `lua/hive/team/events.lua`**

Implement `TeamEventBus` and `LeaderNotifier` with `vim.uv.new_timer()` + `vim.schedule_wrap` on flush (checking `vim.api.nvim_buf_is_valid(self.manager_chat.bufnr)` before calling `delivery.request_delivery`), formatting batched events + snapshot task counts inside `<team_events team="...">...</team_events>`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_leader_delivery.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/team/events.lua tests/test_team_leader_delivery.lua
git commit -m "feat(team): add synchronous event bus and coalesced LeaderNotifier"
```

---

### Task 5: `codecompanion-agentskills.nvim` Adapter, Live Catalog & Blueprint Store

**Files:**
- Create: `lua/hive/builder/skills.lua`
- Create: `lua/hive/builder/catalog.lua`
- Create: `lua/hive/builder/blueprints.lua`
- Create: `tests/test_agent_builder.lua`

**Interfaces:**
- Consumes: `codecompanion._extensions.agentskills` (via `pcall`), `hive.agents.registry`, `hive.agents.chat_config`, `hive.tools.subagent.models`, `hive.tools.subagent.delivery`.
- Produces:
  - `hive.builder.skills`:
    - `list_skills() -> { name: string, description: string, scripts_require_approval: boolean }[]`
    - `get_skill(name) -> table|nil`
    - `inject_into_chat(chat, skill_names) -> string[] injected` (injects `<agent-skill name="...">content</agent-skill>` + records `{ id = "<editor_context>skill:" .. name .. "</editor_context>" }` in `chat.context_items`; skips missing skills with warning).
  - `hive.builder.catalog`:
    - `EXCLUDED_TOOLS` (table set: `swarm`, `team`, `build_agent`, `propose_agents`, `enter_plan_mode`, `exit_plan_mode`, `ask_questions`, plus team worker tools).
    - `build_snapshot(parent_chat) -> { tools: CatalogTool[], groups: CatalogGroup[], presets: CatalogPreset[], skills: CatalogSkill[], tool_index: table, group_index: table, skill_index: table, preset_index: table }`.
    - `validate_spec(spec, snapshot) -> ValidatedSpec|nil, string? err` (validates `base_preset`, `tools`, `skills`; auto-adds `load_skill_file` when `#skills > 0` and available in catalog; never auto-adds `run_skill_script`).
    - `format_for_prompt(snapshot) -> string`.
  - `hive.builder.blueprints`:
    - `enqueue_batch(parent_chat, specs, snapshot, opts?) -> { batch_id: string, pending_ids: string[] }`.
    - `get_pending(bufnr) -> PendingBlueprint[]`, `pending_count(bufnr) -> number`, `get_pending_by_id(bufnr, pending_id) -> PendingBlueprint|nil`.
    - `approve(bufnr, pending_id, edits?) -> FrozenBlueprint|nil, string? err` (freezes deep copy under `bp_N`; when batch completes, delivers summary via `delivery.request_delivery`).
    - `reject(bufnr, pending_id, reason?) -> boolean` (marks rejected; when batch completes, delivers summary via `delivery.request_delivery`).
    - `get_approved(bufnr, bp_id) -> FrozenBlueprint|nil` (returns deep copy), `list_approved(bufnr) -> FrozenBlueprint[]`.
    - `clear(bufnr)`, `clear_all()`.

- [ ] **Step 1: Write failing tests for `agentskills`-only adapter, catalog validation, and blueprint store**

Create `tests/test_agent_builder.lua` with tests:
1. `"skills: reads exclusively from codecompanion._extensions.agentskills and never loads codecompanion.skills"` — set a trap in `package.preload["codecompanion.skills"] = function() error("FORBIDDEN") end`; mock `codecompanion._extensions.agentskills`; verify `list_skills()` returns sorted skills and `inject_into_chat(chat, { "tdd" })` adds `<agent-skill name="tdd">` message and `<editor_context>skill:tdd</editor_context>` in `chat.context_items`.
2. `"skills: handles absent agentskills extension and missing skill at spawn time cleanly"` (Review Focus #2) — with `agentskills` absent, `list_skills()` returns `{}` without error; when a skill disappears before `inject_into_chat`, logs warning and returns only existing injected skills without throwing.
3. `"catalog: discovers tools/MCP groups, excludes forbidden manager tools, validates specs, and couples load_skill_file without run_skill_script"` — verifies `swarm`, `team`, `build_agent`, `propose_agents`, `agent_*` are excluded; MCP group & `[shell]`/`[danger]`/`[mcp]`/`[skills]` tags present; unknown tool/skill returns descriptive error; spec with `skills = { "tdd" }` auto-includes `load_skill_file` in validated tools while leaving `run_skill_script` unchecked unless explicitly requested.
4. `"blueprints: enqueue -> approve freezes immutable bp_N, delivers on batch settle, and clear(bufnr) purges on chat close"` (Review Focus #1) — verifies mutating caller table after `approve()` cannot mutate stored blueprint; closing/wiping `parent_bufnr` calls `clear` and prevents delivery to invalid buffer.

- [ ] **Step 2: Run tests to verify they fail**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
Expected: FAIL (`module 'hive.builder.skills' not found`).

- [ ] **Step 3: Implement `lua/hive/builder/skills.lua`, `catalog.lua`, and `blueprints.lua`**

- Follow exact signatures above; in `catalog.build_snapshot`, inspect `parent_chat.tools:refresh({ adapter = parent_chat.adapter }).tools_config` (fallback to `cc_config.interactions.chat.tools`) and `hive.tools`; ensure hidden `activate_skill`, `load_skill_file`, `run_skill_script` from `agentskills` ARE included in `catalog.tools` tagged `[skills]` (with `run_skill_script` additionally tagged `[shell]`).
- In `blueprints.lua`, attach `BufWipeout` cleanup autocmd on `parent_bufnr` and check `vim.api.nvim_buf_is_valid(batch.parent_chat.bufnr)` before calling `delivery.request_delivery(..., { tag_prefix = "[agent_blueprint batch=%s]" })`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/builder/skills.lua lua/hive/builder/catalog.lua lua/hive/builder/blueprints.lua tests/test_agent_builder.lua
git commit -m "feat(builder): add agentskills adapter, live catalog validator, and immutable blueprint store"
```

---

### Task 6: Queue-Based Blueprint Approval UI (`]c`), `agent_builder` Runner & `build_agent` Tool

**Files:**
- Create: `lua/hive/builder/approval_ui.lua`
- Create: `lua/hive/builder/runner.lua`
- Create: `lua/hive/builder/init.lua`
- Create: `lua/hive/tools/build_agent.lua`
- Modify: `lua/hive/tools/init.lua`
- Modify: `tests/test_agent_builder.lua`

**Interfaces:**
- Consumes: `hive.builder.{catalog,blueprints,skills}`, `hive.tools.subagent.{lifecycle,status_board,delivery,approval,model_picker}`, `hive.notify_controller`, `hive.agents.navigation`.
- Produces:
  - `hive.builder.runner.start(parent_chat, requests) -> { job_id: string }|nil, string? err` (non-blocking; spawns `agent_builder` child chat with live catalog prompt & `propose_agents` tool; updates `status_board`).
  - `hive.builder.runner.get_propose_tool() -> CodeCompanion.Tool` (`propose_agents`).
  - `hive.builder.approval_ui.open(chat)` (Variant 1 ONLY — never auto-called by runner; opens `snacks.picker` with `vim.ui.select` fallback for pending queue).
  - `hive.builder.init`: `setup()`, `open_approval(chat)`, `pending_count(bufnr)`, `clear(bufnr)`, `clear_all()`.
  - `lua/hive/tools/build_agent.lua`: `build_schema(enabled, allowed_presets) -> table`, non-blocking `cmds` returning immediately with `job_id`.

- [ ] **Step 1: Write failing tests for async runner, `propose_agents`, Variant 1 `]c` UI (snacks + fallback), and partial batch defer/reject**

Append tests to `tests/test_agent_builder.lua`:
1. `"build_agent returns immediately without blocking parent and never auto-opens approval UI"` — spy on `approval_ui.open`; run `build_agent` + simulate `agent_builder` calling `propose_agents`; assert `build_agent` returned `{ status = "success" }` synchronously, `approval_ui.open` called **0 times**, `blueprints.pending_count == 1`, `status_board` section contains `"awaiting approval"`, and `notify_controller` notified `"approval"`.
2. `"propose_agents rejects invalid tools and lets builder self-correct before enqueueing"` — first call with unknown tool `"fake_tool"` returns `{ status = "error" }` and `pending_count == 0`; second call with valid tools returns `{ status = "success" }` and `pending_count == 1`.
3. `"approval_ui snacks.picker toggles tools, overrides model, and handles partial approve + defer + later reject"` (Review Focus #3) — enqueue 2-blueprint batch; open via `approval_ui.open(chat)`; toggle `run_command` off and approve blueprint 1 (`bp_1`), press `q` (defer) on blueprint 2; assert 0 deliveries yet and `pending_count == 1`; re-open `approval_ui.open(chat)` and reject blueprint 2 with reason `"not needed"`; assert **1** consolidated delivery containing `bp_1` (without `run_command`) and blueprint 2 rejection reason.
4. `"approval_ui falls back to vim.ui.select when snacks is absent"` — unset `snacks`; simulate `vim.ui.select` choosing `"Approve as proposed"`; assert blueprint approved and delivered.
5. `"build_agent.build_schema(false, ...) emits valid schema without empty enum and rejects runtime calls when agent_builder is disabled in gm"` — assert no `enum = {}` and runtime error returned.

- [ ] **Step 2: Run tests to verify they fail**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
Expected: FAIL (`module 'hive.builder.runner' not found`).

- [ ] **Step 3: Implement `approval_ui.lua`, `runner.lua`, `builder/init.lua`, `tools/build_agent.lua`, and register in `tools/init.lua`**

- `runner.lua`:
  - Spawns `agent_builder` child via `lifecycle.create_child_chat({ parent_chat, agent_name = "agent_builder" })` + `approval.on_child_spawned(parent_chat, child_bufnr)`.
  - Adds `propose_agents` tool with `visible = true` and injects `catalog.format_for_prompt(snapshot)` as system context.
  - Registers `status_board` provider (`builder:<parent_bufnr>`) active while any builder job is running OR `blueprints.pending_count(parent_bufnr) > 0`.
  - When `propose_agents` succeeds, marks job as `submitted` so `on_chat_done` closes cleanly without sending a duplicate failure; if builder errors/exits without calling `propose_agents`, delivers error to `parent_chat` via `delivery.request_delivery`.
- `approval_ui.lua`:
  - `snacks.picker` (`focus = "list"`) showing all catalog tools/groups (proposed checked `[✓]` first, rest `[ ]` below, tagged `[shell]`/`[danger]`/`[mcp]`/`[skills]`), preview pane with skills + model + `system_prompt`, keys `<Space>`, `<Tab>`, `s`, `m` (`model_picker._pick_model_spec`), `<CR>`/`a`, `x`/`R`, `q`/`<Esc>`.
  - `vim.ui.select` fallback menu with matching actions.
  - Calls `navigation.refresh_winbar(chat.bufnr)` and `status_board.render_now(chat.bufnr)` after every approve/reject.
- `lua/hive/tools/build_agent.lua` & `lua/hive/tools/init.lua`: register `build_agent` and `propose_agents`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/builder/approval_ui.lua lua/hive/builder/runner.lua lua/hive/builder/init.lua lua/hive/tools/build_agent.lua lua/hive/tools/init.lua tests/test_agent_builder.lua
git commit -m "feat(builder): add async agent_builder runner, propose_agents, and ]c approval queue UI"
```

---

### Task 7: Unified Event-Driven `TeamRuntime`, Worker Tools & Leader `team` Tool

**Files:**
- Modify: `lua/hive/team/runtime.lua`
- Modify: `lua/hive/team/worker.lua`
- Modify: `lua/hive/tools/team.lua`
- Modify: `lua/hive/team/init.lua`
- Modify: `lua/hive/tools/init.lua`
- Modify: `tests/test_team.lua`, `tests/test_team_dag_and_events.lua`

**Interfaces:**
- Consumes: `hive.team.{state,tasks,messages,hooks,events}`, `hive.builder.{blueprints,skills}`, `hive.agents.{registry,chat_config}`, `hive.tools.subagent.{lifecycle,status_board,approval}`.
- Produces:
  - `TeamRuntime`:
    - `add_member(def)` — supports `{ name, preset?, blueprint_id?, role?, category?, instructions?, _internal_tools?, _internal_system_prompt? }` (public `team` tool never passes `_internal_*`; `blueprint_id` resolves frozen blueprint strictly; `preset` resolves registered preset + frontmatter `skills`; adds single tools with `visible = true` and groups via `add_group`; attaches unified worker tools; registers `approval.on_child_spawned`).
    - `add_tasks(tasks) -> Hive.TeamTask[]|nil, string?` (DAG-validated, wakes matching `waiting`/`idle` workers immediately).
    - `send_message({ from?, to, content, type?, priority? })` — wakes `waiting`/`idle` target immediately; NEVER wakes `paused` target (queues in mailbox); notifies leader immediately on `question`/`urgent`.
    - `complete_current_task(member_name, result)` — releases member locks, unlocks dependent tasks, runs gated hooks, wakes newly unblocked workers immediately, checks wave quiescence.
    - `block_current_task(member_name, reason)` / `release_current_task(member_name, reason)` — releases locks, updates task, checks deadlock/reconcile, notifies leader.
    - `pause_member(member_name)` (on user `CodeCompanionChatStopped` without `stop_requested`) — sets `paused`, arms `interrupt_grace_ms` + `InsertEnter`/`InsertCharPre` re-arm; on expiry emits `member_paused` and releases quiescence hold; on `on_request_started` cancels grace and returns to `running`.
    - `fail_member(member_name, reason)` — isolates failure to that member only (releases locks, blocks its current task, notifies leader, checks deadlock; NEVER kills other teammates).
  - `lua/hive/team/worker.lua`: `claim_task`, `complete_task`, `block_task`, `release_task`, `send_message`, `get_team_status`, `lock_file`, `unlock_file` (plus legacy aliases `complete_team_task`, `block_team_task`, `send_team_update` delegating to the unified handlers).
  - `lua/hive/tools/team.lua`: `build_schema(allowed_presets) -> table`, non-blocking commands `create`, `add_member`, `add_tasks`, `assign_task`, `create_task`, `update_task`, `send_message`, `list_tasks`, `read_inbox`, `status`, `shutdown`; rejects `tools` in `MemberSpec`.

- [ ] **Step 1: Write failing tests for event-driven runtime, lazy startup, fault isolation, `paused` grace, and strict `team` tool security**

Append runtime integration tests to `tests/test_team_dag_and_events.lua`:
1. `"lazy waiting startup: worker with blocked DAG task makes 0 submits until upstream complete_task wakes it immediately"` — create team with `dev` (`implementer`) + `qa` (`tester`) and `task_1` (`dev`) → `task_2` (`qa`, depends on `task_1`); assert `dev.chat.submits == 1`, `qa.chat.submits == 0`, `qa.status == "waiting"`; `dev` calls `complete_task` → assert `qa.chat.submits == 1`, `qa.status == "running"` immediately without any timer tick!
2. `"peer send_message wakes idle peer immediately; wake_count does not trigger stall_resubmit failure"` — wake a worker 5 times via alternating messages/tasks; assert it never fails from resubmit cap; verify duplicate `CodeCompanionChatDone` within `CHATDONE_DEDUP_MS` is ignored.
3. `"single-worker failure isolates fault, releases locks, checks broken-DAG deadlock, and keeps healthy peers alive"` (Review Focus #4) — `dev` holds lock on `a.lua` and `task_1` (which `task_2` for `qa` depends on); `dev` errors → `dev.status == "failed"`, lock released, `qa` stays alive (`waiting`), team status stays `"active"`, and leader receives `member_failed` + `deadlock` alert.
4. `"user stop enters paused with interrupt_grace_ms, blocks send_message auto-wake, re-arms on InsertEnter, notifies on expiry, and resumes on manual submit"` — trigger `on_stopped` on `dev`; assert `dev.status == "paused"`, `team.state.status == "active"`; `team:send_message({ to = "dev", content = "note" })` does NOT increment `dev.chat.submits`; fire `InsertEnter` to re-arm; let grace expire → leader notified `member_paused`, `dev.status == "paused"` (still alive!); fire `on_request_started` → `dev.status == "running"`.
5. `"team tool rejects caller-supplied tools on both preset and blueprint_id, spawns immutable approved blueprint with visible=true tools and agentskills"` — assert `team(create, members = [{ name = "x", preset = "implementer", tools = { "mcp__pg" } }])` returns `{ status = "error" }`; assert `team(create, members = [{ name = "x", blueprint_id = bp_id }])` attaches strictly approved tools with `visible = true` and injects approved `agentskills` skill.
6. `"team.build_schema({}) omits empty enum and registers status_board provider"` — verify no `enum = {}` and `status_board` section renders member status, blocking dep, and model label.

- [ ] **Step 2: Run tests to verify they fail**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_dag_and_events.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team.lua')"`
Expected: FAIL on new runtime, DAG-wake, `paused`-grace, and security tests.

- [ ] **Step 3: Implement unified `runtime.lua`, `worker.lua`, `tools/team.lua`, `team/init.lua`, and register unified worker tools in `tools/init.lua`**

- Preserve backwards compatibility for `tests/test_team.lua` (e.g., `create_task`, `assign_task`, `complete_team_task`, `TeamRuntime.new`, `auto_validation` when a `validator` is present) while updating any test in `tests/test_team.lua` that asserted old team-wide death on single-member failure or `tools` acceptance in `team` tool schema.
- Ensure `_configure_chat` attaches every dynamic single tool with `visible = true` (and groups with `add_group`) and injects `agentskills` via `hive.builder.skills.inject_into_chat`.
- Wire `TeammateRuntime:create_chat` to pass `agent_name = preset_name`, `model_spec_override = blueprint and blueprint.model_spec`, and call `approval.on_child_spawned(parent_chat, self.bufnr)`.

- [ ] **Step 4: Run tests to verify they pass**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team_dag_and_events.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_team.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/team/runtime.lua lua/hive/team/worker.lua lua/hive/team/init.lua lua/hive/tools/team.lua lua/hive/tools/init.lua tests/test_team.lua tests/test_team_dag_and_events.lua
git commit -m "feat(team): unify event-driven runtime, DAG wakeups, paused steering, and immutable blueprints"
```

---

### Task 8: Thin Non-Blocking `swarm` Compatibility Shim

**Files:**
- Modify: `lua/hive/swarm/tools/manager.lua`
- Modify: `lua/hive/swarm/init.lua`
- Modify: `lua/hive/swarm/orchestrator.lua` (thin wrapper or delegate)
- Modify: `lua/hive/swarm/tools/worker.lua` (delegate to `hive.team.worker`)
- Modify: `tests/test_swarm.lua`

**Interfaces:**
- Consumes: `hive.team.runtime.TeamRuntime`, `hive.agents.registry.get("team_worker")`, `hive.team.worker`.
- Produces:
  - `swarm` manager tool (`start`, `add_tasks`, `send_message`, `status`, `stop`) — **non-blocking** (returns immediately on `start` instead of holding `opts.output_cb`), sets `hooks = { task_completed = { auto_validation = false } }`, caps each agent's `tools` strictly to a subset of `team_worker`'s registered toolset, delegates all state/tasks/messages to `TeamRuntime`.
  - `hive.swarm`: preserves `get_manager_tool()`, `get_worker_tools()`, `get_worker_tool(name)`, `is_active(bufnr)`, `get_orchestrator(bufnr)`, `get_session_by_bufnr(bufnr)`, `clear_all()`.

- [ ] **Step 1: Update `tests/test_swarm.lua` to assert non-blocking unified delegation and `team_worker` tool capping**

Verify in `tests/test_swarm.lua`:
1. `swarm(command = "start", ...)` returns `{ status = "success" }` synchronously (does NOT return `nil` / block `output_cb`), creates an active `TeamRuntime` with `auto_validation = false`, and normalizes task IDs & positional dependencies.
2. Any disallowed/extra tool requested via legacy `swarm(start, agents = [{ tools = { "read_file", "mcp__evil", "run_skill_script" } }])` is stripped/rejected against `team_worker`'s registered toolset.
3. `add_tasks`, `send_message`, `status`, `stop` delegate to the active `TeamRuntime` and `hive.swarm.is_active(bufnr)` reflects lifecycle accurately.

- [ ] **Step 2: Run tests to verify they fail**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_swarm.lua')"`
Expected: FAIL (old `swarm` still blocks returning `nil` and runs separate `SwarmOrchestrator`).

- [ ] **Step 3: Rewire `lua/hive/swarm/` as a thin compatibility facade over `hive.team`**

Replace the duplicate blocking swarm orchestration path in `lua/hive/swarm/tools/manager.lua` and `lua/hive/swarm/init.lua` so all commands delegate to `TeamRuntime` with `auto_validation = false` and `team_worker` tool intersection; delegate `lua/hive/swarm/tools/worker.lua` lookups to `hive.team.worker`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_swarm.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/swarm/ tests/test_swarm.lua
git commit -m "refactor(swarm): replace blocking swarm runtime with thin non-blocking shim over hive.team"
```

---

### Task 9: Config, Keymap (`]c`), Winbar, Chat Hub (`gA`), Debug Window, `:Hive approve`, and `build` Prompts

**Files:**
- Modify: `lua/hive/config.lua`
- Modify: `lua/hive/agents/init.lua:75-91,158-205,340-396`
- Modify: `lua/hive/agents/navigation.lua:46-115`
- Modify: `lua/hive/agent_manager.lua`
- Modify: `lua/hive/agents/registry.lua:48-76` (`build` tools: replace `"swarm"` with `"team"`, `"build_agent"`)
- Modify: `lua/hive/agents/prompts/build/default.md`
- Modify: `lua/hive/agents/prompts/build/openai.md`
- Modify: `plugin/hive.lua` (`:Hive approve`)
- Modify: `tests/test_agent_builder.lua`, `tests/test_agents.lua`, `tests/test_agent_manager_hub.lua`

**Interfaces:**
- Consumes: `hive.builder.{setup,open_approval,pending_count,clear}`, `hive.team.get_active(bufnr)`.
- Produces:
  - `config.agents.keymap.approve_blueprints = { modes = { n = p .. "c" }, desc = "Review pending agent blueprints" }`
  - `config.tools`: `build_agent`, `propose_agents`, `team_coalesce_ms = 250`, and unified team worker tools (`block_task`, `send_message`, etc.).
  - `:Hive approve` subcommand opening `hive.builder.open_approval(current_chat)`.
  - Winbar badge `blueprints: N` when `builder.pending_count(bufnr) > 0`; Chat Hub (`gA`) entry `⏳ N blueprint(s) awaiting approval` opening `hive.builder.open_approval(chat)` on `<CR>`; `gd` debug output shows active team status and pending/approved blueprint counts; `CodeCompanionChatClosed` clears builder blueprints for `bufnr`.

- [ ] **Step 1: Write failing tests for wiring (`]c` keymap, winbar badge, Chat Hub pending entry, `build` agent toolset, `:Hive approve`, close cleanup)**

Add tests in `tests/test_agent_builder.lua`, `tests/test_agents.lua`, and `tests/test_agent_manager_hub.lua`:
1. `config.defaults.agents.keymap.approve_blueprints` defaults to `]c` (and respects custom prefix `p .. "c"`).
2. `hive.agents.setup()` registers `approve_blueprints` keymap in CodeCompanion chat keymaps and clears `hive.builder.blueprints` on `CodeCompanionChatClosed`.
3. `navigation` winbar renders `blueprints: 2` when 2 blueprints are pending for `bufnr` and omits it when 0.
4. `agent_manager` Chat Hub renders a selectable pending-approval row when `builder.pending_count(parent_bufnr) > 0` and invokes `hive.builder.open_approval(parent_chat)` on `<CR>`.
5. `build` agent toolset contains `"team"` and `"build_agent"` (and NOT duplicate `"swarm"`).

- [ ] **Step 2: Run tests to verify they fail**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agents.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_manager_hub.lua')"`
Expected: FAIL.

- [ ] **Step 3: Wire config, keymaps, winbar, Chat Hub, debug window, `:Hive approve`, and `build` prompts**

- Update `lua/hive/config.lua`, `lua/hive/agents/init.lua` (`M._setup_builder()`, cleanup in `CodeCompanionChatClosed`, `gd` debug lines), `lua/hive/agents/navigation.lua` (winbar segment), `lua/hive/agent_manager.lua` (pending approval hub entry opening `hive.builder.open_approval(chat)`), `lua/hive/agents/registry.lua` (`build` tools), `plugin/hive.lua` (`approve` subcommand).
- Update `lua/hive/agents/prompts/build/default.md` and `lua/hive/agents/prompts/build/openai.md` to explain the non-blocking `team` + `build_agent` workflow (fast path with presets vs custom assembly via `build_agent`, DAG tasks, event-driven completion, no polling).

- [ ] **Step 4: Run tests to verify they pass**

Run:
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_builder.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agents.lua')"`
`nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests/test_agent_manager_hub.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/config.lua lua/hive/agents/init.lua lua/hive/agents/navigation.lua lua/hive/agent_manager.lua lua/hive/agents/registry.lua lua/hive/agents/prompts/build/default.md lua/hive/agents/prompts/build/openai.md plugin/hive.lua tests/test_agent_builder.lua tests/test_agents.lua tests/test_agent_manager_hub.lua
git commit -m "feat(hive): wire team + build_agent into build agent, ]c keymap, winbar, Chat Hub, and :Hive approve"
```

---

### Task 10: CodeCompanion v20.4.0 API Compat Tests, Docs & Full Verification

**Files:**
- Modify: `tests_compat/test_cc_api_compat.lua`
- Modify: `docs/guide/swarm.md`, `docs/guide/tools.md`, `docs/reference/config.md`, `docs/reference/keymaps.md`

**Interfaces:**
- Consumes: vendored `deps/codecompanion.nvim` (`v20.4.0`).
- Produces: pinned compat assertions verifying `chat.tools:refresh`, `chat.context_items`, single-tool `visible = true` retention across `Chat:check_context()`, `add_group`, and `CodeCompanionChatToolAdded` for `"team"`/`"build_agent"`; updated user documentation.

- [ ] **Step 1: Add CodeCompanion v20.4.0 API compatibility tests in `tests_compat/test_cc_api_compat.lua`**

Pin:
1. `chat.tools:refresh({ adapter = ... }).tools_config` exists and returns `tools_config` with `groups`.
2. `chat.context_items` is a table on `Chat` instances compatible with `{ id = "<editor_context>skill:..." }` deduplication.
3. Single tool added with `visible = true` via `add_single_tool` survives `check_context()`, while `add_group` resolves group tools.
4. `CodeCompanionChatToolAdded` fires with `{ bufnr, tool }` for `"team"` and `"build_agent"`.

- [ ] **Step 2: Run compat tests against vendored `deps/codecompanion.nvim`**

Run: `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests_compat/test_cc_api_compat.lua')"`
Expected: PASS (0 fails).

- [ ] **Step 3: Update documentation and run full test suite + anti-goal check**

Update `docs/guide/swarm.md` (documenting unified `team` + `build_agent` + `]c` approval + `gm` model/reasoning + thin `swarm` compat note), `docs/guide/tools.md`, `docs/reference/config.md`, and `docs/reference/keymaps.md`.

Run full verification suite:
1. `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run()"` → Expected: 0 fails across all unit tests.
2. `nvim --headless --noplugin -u scripts/minimal_init.lua -c "lua MiniTest.run_file('tests_compat/test_cc_api_compat.lua')"` → Expected: 0 fails.
3. `grep -rn "codecompanion\.skills" lua/hive/` → Expected: 0 matches (confirming zero usage of built-in `codecompanion.skills`).

- [ ] **Step 4: Commit**

```bash
git add tests_compat/test_cc_api_compat.lua docs/guide/swarm.md docs/guide/tools.md docs/reference/config.md docs/reference/keymaps.md
git commit -m "test(compat): pin v20.4.0 APIs for team/builder and update docs"
```
