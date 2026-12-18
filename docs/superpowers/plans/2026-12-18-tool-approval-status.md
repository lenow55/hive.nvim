# Tool Approval Required Status Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show an unmistakable tool-approval-required status (with tool name when known) across all Hive UI surfaces: Chat Hub (`gA`), floating orchestrator spinner, in-chat `SubAgents` status board (`task`, `consult`, `team`), and chat winbar.

**Architecture:** Track an orthogonal `awaiting_approval = { tool?: string, since: number }` field on durable `hierarchy.Session` and mirror it on `state.lua` (`ParentState` / `SubagentInfo`) without mutating existing `status == "running"` state machines. Wire CodeCompanion v20's native `CodeCompanionToolApprovalRequested` and `CodeCompanionToolApprovalFinished` events (with safety clears on terminal chat events), and have all four UI surfaces read and render the approval state with warning highlight (`DiagnosticWarn`).

**Tech Stack:** Lua (LuaJIT 2.1 / Neovim >= 0.12), `mini.test` (`make test`, `make testFile FILE=...`).

**Spec:** [docs/superpowers/specs/2026-12-18-tool-approval-status-design.md](../specs/2026-12-18-tool-approval-status-design.md)

## Global Constraints

- CodeCompanion v20 events: `User CodeCompanionToolApprovalRequested` (`{ bufnr, name }`) and `User CodeCompanionToolApprovalFinished` (`{ bufnr, choice }`).
- `diff.lua` (`edit_file`, `create_file`, `delete_file`) omits `name` (`data.name == nil`); fall back to `session.current_tool` / `parent.current_tool`, and omit `: <tool>` when still `nil`.
- Keep `session.status` and `info.status` untouched (`"running"` stays `"running"` while awaiting approval) so existing lifecycle/cancel/grace invariants do not regress.
- Never return a truthy value from any Lua autocmd callback (Neovim 0.12+ treats `return true` as one-shot deletion).
- Guard buffer operations with `vim.api.nvim_buf_is_valid(bufnr)`.
- Run `make test` (full suite) green before completing.

## Review Focus

1. **`data.name == nil` (diff tools like `edit_file`)** — falls back to `session.current_tool` / `parent.current_tool`; if still `nil`, renders `Approval required` with no `: nil` or trailing colon (pinned in Tasks 1, 2, 3, 4).
2. **`async_delivery = true` parent transitions to `idle` and `state.lua` wipes `parent.subagents`** — `hierarchy` retains `awaiting_approval` on the child, keeping the floating spinner visible and Chat Hub / winbar accurate (pinned in Task 3).
3. **Chat stopped/done/closed while approval prompt is open (no `ToolApprovalFinished`)** — `CodeCompanionChatDone`, `CodeCompanionChatStopped`, and `CodeCompanionChatClosed` clear `awaiting_approval` so no ghost warning persists (pinned in Task 1).
4. **3+ subagents with 1+ awaiting approval in compact spinner mode** — awaiting children are counted in `A ⚠` (not double-counted in `R ⠋`) and each awaiting child renders its own `↳ <Name> ⚠ approval...` line under the compact summary (pinned in Task 3).
5. **Wiped/invalid child buffer in `hierarchy`** — `get_awaiting_approval_children` skips invalid buffers so no phantom count or invalid-bufnr error occurs (pinned in Task 1).

---

### Task 1: Approval State in `hierarchy.lua`, `state.lua`, and Event Wiring in `agents/init.lua`

**Files:**
- Modify: `lua/hive/agents/hierarchy.lua:21-90,213-232,378-400`
- Modify: `lua/hive/state.lua:32-62,137-206,299-325,407-452,569-572`
- Modify: `lua/hive/agents/init.lua:159-206`
- Test: `tests/test_approval_status.lua` (create)

**Interfaces:**
- Produces in `hive.agents.hierarchy`:
  - `M.set_awaiting_approval(bufnr: number, tool_name?: string): void` — sets `session.awaiting_approval = { tool = tool_name or session.current_tool, since = vim.uv.now() }` when `session` exists.
  - `M.clear_awaiting_approval(bufnr: number): void` — sets `session.awaiting_approval = nil` when `session` exists.
  - `M.get_awaiting_approval_children(parent_bufnr: number): Hive.Session[]` — returns valid child sessions (`vim.api.nvim_buf_is_valid(s.bufnr)`) whose `awaiting_approval ~= nil`.
- Produces in `hive.state` (`StateManager`):
  - `StateManager:on_tool_approval_requested(bufnr: number, tool_name?: string): void` — if `bufnr` belongs to a child (via `hierarchy.get_parent(bufnr)` or scanning `self.parents[*].subagents`), sets `subagent.awaiting_approval` (and emits `parent_updated`); otherwise sets `parent.awaiting_approval = { tool = tool_name or parent.current_tool, since = vim.uv.now() }` on `self:get_parent(bufnr, true)` and emits `parent_updated`.
  - `StateManager:on_tool_approval_finished(bufnr: number): void` — clears `awaiting_approval` on matching child or parent and emits `parent_updated`.
- Produces in `hive.agents.init`:
  - `_setup_chat_events()` wires `CodeCompanionToolApprovalRequested`, `CodeCompanionToolApprovalFinished`, and safety-clears on `CodeCompanionChatDone`, `CodeCompanionChatStopped`, `CodeCompanionChatClosed` across `hierarchy`, `state`, `navigation.refresh_winbar` (bufnr + parent_bufnr), and `status_board.render_now(parent_bufnr)`.

- [ ] **Step 1: Write failing tests in `tests/test_approval_status.lua`**

Cover:
1. `hierarchy.set_awaiting_approval` falls back to `session.current_tool` when `tool_name == nil`, preserves `session.status == "running"`, clears on `clear_awaiting_approval` and on terminal `set_status("completed")`.
2. `hierarchy.get_awaiting_approval_children(parent_bufnr)` returns only valid child buffers with `awaiting_approval ~= nil` (ignores wiped child buffers).
3. `StateManager:on_tool_approval_requested` / `on_tool_approval_finished` tracks approval on both parent and child, falls back to `parent.current_tool`, and clears on `on_chat_done` / `on_chat_stopped` / `on_subagent_completed`.
4. `agents._setup_chat_events()` handles `User CodeCompanionToolApprovalRequested` (`name = "run_command"` and `name = nil` diff fallback), `CodeCompanionToolApprovalFinished`, and safety-clears on `CodeCompanionChatStopped` without `ToolApprovalFinished`.

- [ ] **Step 2: Run test to verify it fails**

Run: `make testFile FILE=tests/test_approval_status.lua`
Expected: FAIL (`set_awaiting_approval` / `on_tool_approval_requested` nil).

- [ ] **Step 3: Implement `hierarchy.lua`, `state.lua`, and `agents/init.lua` changes**

- In `lua/hive/agents/hierarchy.lua`: add `awaiting_approval` field, `M.set_awaiting_approval`, `M.clear_awaiting_approval`, `M.get_awaiting_approval_children`, and clear `session.awaiting_approval = nil` when `set_status` transitions to `"completed"`, `"failed"`, or `"cancelled"`.
- In `lua/hive/state.lua`: add `awaiting_approval = nil` to `_create_parent_state` and `reset_parent_state`, clear in `_finalize_chat_duration` and `on_subagent_completed`, implement `on_tool_approval_requested` and `on_tool_approval_finished`.
- In `lua/hive/agents/init.lua`: inside `_setup_chat_events()`, add `User` autocmds for `CodeCompanionToolApprovalRequested`, `CodeCompanionToolApprovalFinished`, `CodeCompanionChatDone`, and `CodeCompanionChatStopped` (and clear approval in existing `CodeCompanionChatClosed` handler). Refresh winbar for `bufnr` and `parent_bufnr`, and call `status_board.render_now(parent_bufnr)` when `parent_bufnr` is present.

- [ ] **Step 4: Run test to verify it passes**

Run: `make testFile FILE=tests/test_approval_status.lua`
Expected: PASS (`Fails (0)`).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agents/hierarchy.lua lua/hive/state.lua lua/hive/agents/init.lua tests/test_approval_status.lua
git commit -m "feat(approval): track tool awaiting_approval state in hierarchy and state manager"
```

---

### Task 2: Chat Hub (`gA`, `lua/hive/agent_manager.lua`) Approval Indicator, Sorting, and Folded Badge

**Files:**
- Modify: `lua/hive/agent_manager.lua:67-88,430-535,690-784,932-938,1099-1119`
- Test: `tests/test_agent_manager_hub.lua`

**Interfaces:**
- Consumes: `hierarchy.get_session(bufnr).awaiting_approval`, `state_parent.awaiting_approval`, `info.awaiting_approval`, `CodeCompanionToolApprovalRequested`, `CodeCompanionToolApprovalFinished`.
- Produces:
  - `HL.STATUS_APPROVAL = "DiagnosticWarn"`.
  - Child `entry.awaiting_approval = (session and session.awaiting_approval) or (info and info.awaiting_approval) or nil`; parent `awaiting_approval = (state_parent and state_parent.awaiting_approval) or (parent_session and parent_session.awaiting_approval) or nil`.
  - Format helper: `tool` present → `"⚠ Approval: " .. tool`; `tool` nil → `"⚠ Approval required"`.
  - Child sort order: awaiting approval > animating (`running`/`pending`) > terminal (`bufnr` tie-breaker).
  - Folded line when `awaiting_count > 0`: `"  ▸ %d subagent(s) folded · ⚠ %d approval"` (the `· ⚠ %d approval` segment highlighted with `HL.STATUS_APPROVAL`).

- [ ] **Step 1: Write failing tests in `tests/test_agent_manager_hub.lua`**

Add test cases verifying:
1. A child with `awaiting_approval = { tool = "run_command" }` renders `⚠ Approval: run_command` with `DiagnosticWarn` highlight instead of `⠋ Running`, and sorts above a lower-bufnr running child.
2. A child with `awaiting_approval = {}` (diff tool, `tool = nil`) renders `⚠ Approval required` with no `: nil`.
3. When the parent is folded (`hub.folded[parent_buf] = true`), the folded summary displays `· ⚠ 1 approval`.
4. A parent chat with `awaiting_approval = { tool = "edit_file" }` renders `⚠ Approval: edit_file` even when `parent.status == "idle"`.
5. `CodeCompanionToolApprovalRequested` / `CodeCompanionToolApprovalFinished` events re-render an open hub.

- [ ] **Step 2: Run test to verify it fails**

Run: `make testFile FILE=tests/test_agent_manager_hub.lua`
Expected: FAIL (missing `⚠ Approval` lines and sort order).

- [ ] **Step 3: Implement Chat Hub approval rendering in `lua/hive/agent_manager.lua`**

- Add `HL.STATUS_APPROVAL = "DiagnosticWarn"`.
- Populate `awaiting_approval` on parent and child entries in `_discover_chats()` and prioritize `a.awaiting_approval ~= nil` in child sorting.
- Update `_build_status_line(parent)` to render approval line even if `parent.status == "idle"`.
- Update `_build_child_lines(child, is_last)` to render `⚠ Approval: <tool>` / `⚠ Approval required` in `HL.STATUS_APPROVAL` ahead of the `ANIMATING_STATUSES` branch.
- Update folded summary in `_render()` to append ` · ⚠ %d approval` when any child has `awaiting_approval`.
- Add `CodeCompanionToolApprovalRequested` and `CodeCompanionToolApprovalFinished` to the `User` autocmd pattern list in `_subscribe_events()`.

- [ ] **Step 4: Run test to verify it passes**

Run: `make testFile FILE=tests/test_agent_manager_hub.lua`
Expected: PASS (`Fails (0)`).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agent_manager.lua tests/test_agent_manager_hub.lua
git commit -m "feat(hub): display tool approval required state in Chat Hub (gA)"
```

---

### Task 3: Floating Orchestrator Spinner (`lua/hive/spinner.lua`) Approval Display and `async_delivery` Wake-Up

**Files:**
- Modify: `lua/hive/spinner.lua:63-75,251-265,367-536,594-635,798-825,1137-1198`
- Test: `tests/test_spinner.lua`

**Interfaces:**
- Consumes: `hierarchy.get_awaiting_approval_children(bufnr)`, `hierarchy.get_session(bufnr)`, `state.lua` `parent.awaiting_approval`, `subagent.awaiting_approval`, `manager:on_tool_approval_requested` / `on_tool_approval_finished`.
- Produces:
  - `CONSTANTS.HIGHLIGHT_LINKS.SpinnerApproval = "DiagnosticWarn"`.
  - `_get_active_parent(view)`: treats a parent as active when `parent.status ~= "idle"` OR `parent.awaiting_approval ~= nil` OR `#hierarchy.get_awaiting_approval_children(bufnr) > 0` (if `view.parents[bufnr]` is absent/reset for a hierarchy parent with awaiting children, synthesizes an idle parent view for that `bufnr` so spinner still renders under `async_delivery = true`).
  - `_build_status_line`: when `parent.awaiting_approval`, renders `⚠ Approval: <tool>` (or `⚠ Approval required`) in `SpinnerApproval`; when `parent.status == "idle"` (woken by child approval), renders `"Waiting for approval"` in `SpinnerApproval` instead of `"Processing"`.
  - `_build_subagent_lines(subagents, parent_bufnr)`: merges durable `hierarchy.get_awaiting_approval_children(parent_bufnr)` into the visible subagent list (deduplicated by `child_bufnr`), sorts awaiting-approval subagents first:
    - `< 3` subagents: `↳ <Name> ⚠ approval: <tool>` (or `⚠ approval`) in `SpinnerApproval`, plus calls/timer.
    - `>= 3` subagents (compact): `Subagents: <total>  <running> ⠋  <awaiting> ⚠` (awaiting children counted in `awaiting`, not `running`) followed by one `↳ <Name> ⚠ approval: <tool>` line per awaiting child.
  - Autocmd listener in `M.setup()` routes `CodeCompanionToolApprovalRequested` / `CodeCompanionToolApprovalFinished` to `manager` and calls `_ensure_ui_visible()`.

- [ ] **Step 1: Write failing tests in `tests/test_spinner.lua`**

Add test cases verifying:
1. Parent awaiting approval renders `⚠ Approval: run_command` (and `⚠ Approval required` when tool is nil) with `SpinnerApproval` highlight.
2. Subagent awaiting approval (`< 3` subagents) renders `↳ Implementer ⚠ approval: run_command`.
3. Compact mode (`3` subagents: 2 running + 1 awaiting approval) renders `Subagents: 3` with `2` running and `1 ⚠` (not `3` running), followed by `↳ <Name> ⚠ approval: run_command`.
4. `async_delivery` case: parent is `idle` and `parent.subagents` is empty, while a valid child in `hierarchy` has `awaiting_approval = { tool = "edit_file" }` — `_has_visible_content(view)` is `true` and rendered lines include `↳ <Name> ⚠ approval: edit_file`.

- [ ] **Step 2: Run test to verify it fails**

Run: `make testFile FILE=tests/test_spinner.lua`
Expected: FAIL (missing `SpinnerApproval`, compact count mismatch, idle parent returns no content).

- [ ] **Step 3: Implement floating spinner approval support in `lua/hive/spinner.lua`**

Update `HIGHLIGHT_LINKS`, `_get_active_parent`, `_build_status_line`, `_build_subagent_line`, `_build_compact_subagents_line`, `_build_subagent_lines`, `_build_lines`, `_build_winbar_indicator_chunks`, `build_winbar_segment`, `_has_visible_content`, and event subscriptions in `M.setup()`.

- [ ] **Step 4: Run test to verify it passes**

Run: `make testFile FILE=tests/test_spinner.lua`
Expected: PASS (`Fails (0)`).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/spinner.lua tests/test_spinner.lua
git commit -m "feat(spinner): show tool approval status and wake spinner for async subagents"
```

---

### Task 4: In-Chat `SubAgents` Status Board (`task.lua`, `consult.lua`, `team/runtime.lua`, `subagent/status.lua`, `subagent/utils.lua`)

**Files:**
- Modify: `lua/hive/tools/subagent/utils.lua:26-44`
- Modify: `lua/hive/tools/subagent/status.lua:23-54`
- Modify: `lua/hive/tools/task.lua:405-425`
- Modify: `lua/hive/tools/consult.lua:172-195`
- Modify: `lua/hive/team/runtime.lua:1471-1488`
- Test: `tests/test_approval_status.lua`

**Interfaces:**
- Consumes: `hierarchy.get_session(bufnr).awaiting_approval`.
- Produces:
  - `utils.HIGHLIGHTS.approval = "DiagnosticWarn"`, `utils.STATUS_ICONS.approval = "⚠"`.
  - `status.detect_highlight(line)` returns `HIGHLIGHTS.approval` when `line` contains `"Approval"`, `"approval"`, or `"⚠"` (checked before `Running`/`Working`).
  - `task.lua` `build_child_lines`: when `session.awaiting_approval` (and not `in_grace`), `status_icon = utils.STATUS_ICONS.approval`, `status_text = tool and fmt("Approval required: `%s`%s", tool, tool_info) or ("Approval required" .. tool_info)`.
  - `consult.lua` `build_body_lines`: when `state.status == "running"` and `hierarchy.get_session(state.child_bufnr)` has `awaiting_approval`, renders `  ⚠ Approval required: \`<tool>\`<tool_info>` (or `  ⚠ Approval required<tool_info>`).
  - `team/runtime.lua` `_build_board_lines`: when `teammate.status == MEMBER_STATUS.RUNNING` and `hierarchy.get_session(teammate.bufnr)` has `awaiting_approval`, renders `⚠ approval (\`<tool>\`)` (or `⚠ approval`).

- [ ] **Step 1: Write failing tests in `tests/test_approval_status.lua`**

Add test cases verifying:
1. `status.detect_highlight("    ⚠ Approval required: `run_command`")` and `status.detect_highlight("    dev ⚠ approval (`edit_file`) [model]")` return `DiagnosticWarn`.
2. `TaskBatch:build_child_lines` renders `⚠ Approval required: \`run_command\`` when `session.awaiting_approval = { tool = "run_command" }`, and `⚠ Approval required` when `tool == nil`.
3. `consult` status board renders `⚠ Approval required: \`edit_file\`` when child session has `awaiting_approval`.
4. `TeamRuntime:_build_board_lines` renders `⚠ approval (\`run_command\`)` for a running teammate whose hierarchy session has `awaiting_approval`.

- [ ] **Step 2: Run test to verify it fails**

Run: `make testFile FILE=tests/test_approval_status.lua`
Expected: FAIL (returns `Working...` / `Comment` instead of `Approval required` / `DiagnosticWarn`).

- [ ] **Step 3: Implement status board approval rendering**

Update `lua/hive/tools/subagent/utils.lua`, `lua/hive/tools/subagent/status.lua`, `lua/hive/tools/task.lua`, `lua/hive/tools/consult.lua`, and `lua/hive/team/runtime.lua`.

- [ ] **Step 4: Run test to verify it passes**

Run: `make testFile FILE=tests/test_approval_status.lua && make testFile FILE=tests/test_status_board.lua`
Expected: PASS (`Fails (0)`).

- [ ] **Step 5: Commit**

```bash
git add lua/hive/tools/subagent/utils.lua lua/hive/tools/subagent/status.lua lua/hive/tools/task.lua lua/hive/tools/consult.lua lua/hive/team/runtime.lua tests/test_approval_status.lua
git commit -m "feat(status-board): show tool approval required for task, consult, and team subagents"
```

---

### Task 5: Chat Winbar (`lua/hive/agents/navigation.lua`) Approval Badges & Full Verification

**Files:**
- Modify: `lua/hive/agents/navigation.lua:46-120`
- Test: `tests/test_approval_status.lua`

**Interfaces:**
- Consumes: `hierarchy.get_session(bufnr).awaiting_approval`, `hierarchy.get_awaiting_approval_children(bufnr)`, `state.instance():get_parent(bufnr)`.
- Produces:
  - In `build_winbar(bufnr)`:
    - Self approval badge (when `session.awaiting_approval` or `state_parent.awaiting_approval`): `%%#DiagnosticWarn#⚠ approval: %s%%*` (or `%%#DiagnosticWarn#⚠ approval%%*` when `tool == nil`).
    - Child approval badge (when `#awaiting_children > 0`): `%%#DiagnosticWarn#⚠ %d approval%%*`.
    - Early-return guard on line 59 updated so winbar still builds when self or child approval badge is active (even without a named Hive agent).

- [ ] **Step 1: Write failing tests in `tests/test_approval_status.lua`**

Add test cases verifying:
1. A child chat awaiting approval gets `⚠ approval: run_command` in its window `winbar`.
2. A parent chat with 2 children awaiting approval gets `⚠ 2 approval` in its window `winbar`.
3. A plain chat (no named Hive agent, no hierarchy session) awaiting approval via `state.lua` still displays `⚠ approval: edit_file` in its `winbar`, and clears it on `CodeCompanionToolApprovalFinished`.

- [ ] **Step 2: Run test to verify it fails**

Run: `make testFile FILE=tests/test_approval_status.lua`
Expected: FAIL (winbar missing `⚠ approval`).

- [ ] **Step 3: Implement winbar badges in `lua/hive/agents/navigation.lua`**

Update `build_winbar(bufnr)` to inspect self approval (`session.awaiting_approval` or `state_parent.awaiting_approval`) and `hierarchy.get_awaiting_approval_children(bufnr)`, include both in the early-return check, and append the `DiagnosticWarn` segments.

- [ ] **Step 4: Run targeted and full test suite**

Run: `make test`
Expected: ALL tests pass (`Fails (0) and Notes (0)`), exit code `0`.

- [ ] **Step 5: Commit**

```bash
git add lua/hive/agents/navigation.lua tests/test_approval_status.lua
git commit -m "feat(winbar): show tool approval badges on parent and child chats"
```
