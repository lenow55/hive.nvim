# Tool Approval Required Status Across Hive UI Surfaces

**Date:** 2026-12-18
**Size:** Small change

## Intent & Why

When a Hive subagent (or parent orchestrator chat) pauses on a CodeCompanion tool approval prompt (`run_command`, `edit_file`, `create_file`, `delete_file`, MCP, ACP), it currently keeps showing `Running` / `Working...` across Hive's UI surfaces — and under `async_delivery = true`, the orchestrator's floating spinner disappears once the parent goes `idle`. The user cannot tell at a glance that an agent is blocked waiting for confirmation or which subagent to jump to.

## Goals / Non-Goals / Constraints

- **Goal:** Show an unmistakable `approval required` indicator (with tool name when known) across all Hive UI surfaces: **Chat Hub (`gA`)**, **floating orchestrator spinner**, **in-chat `SubAgents` status board** (`task`, `consult`, `team`), and **chat winbar**.
- **Goal:** Work reliably under `async_delivery = true` even after the parent chat transitions to `idle`.
- **Non-Goal:** Changing CodeCompanion's approval prompt itself, auto-opening approval dialogs while typing, or adding a custom lualine component.
- **Constraint:** CodeCompanion v20 emits `User CodeCompanionToolApprovalRequested` (`{ bufnr, name }`) and `User CodeCompanionToolApprovalFinished` (`{ bufnr, choice }`). Note that `diff.lua` (`edit_file`/`create_file`/`delete_file`) omits `name` (`name = nil`), so the tool name must fall back to `session.current_tool` / `parent.current_tool`, and gracefully omit `: <tool>` when nil.
- **Constraint:** Keep `session.status` / `info.status` state machines untouched so existing `status == "running"` invariants across `task.lua`, `team/runtime.lua`, `state.lua`, and `agents/init.lua` cannot regress.

## Approaches Considered

1. **Approach A (Chosen): Orthogonal `awaiting_approval` field on `hierarchy.Session` + mirrored in `state.lua`**
   - Single event listener updates durable `hierarchy` state and `state.lua`, then refreshes winbar, status board, spinner, and Chat Hub.
   - Tradeoff: Slightly more state wiring than a single enum, but zero risk to existing `status == "running"` state machines and survives `async_delivery` parent-idle resets because `hierarchy` is durable.
2. **Approach B (Rejected): New `status = "awaiting_approval"` enum value**
   - Requires rewriting `status == "running"` checks across 6+ modules and saving/restoring prior status after approval finishes. High regression risk.
3. **Approach C (Rejected): Independent listeners per UI module**
   - Duplicates autocmd/cleanup logic and risks divergence between spinner, Chat Hub, winbar, and status board.

## Design

### 1. State & Event Wiring
- **`lua/hive/agents/hierarchy.lua`**:
  - Add `awaiting_approval?: { tool?: string, since: number }` to `Hive.Session`.
  - Add `set_awaiting_approval(bufnr, tool_name)`, `clear_awaiting_approval(bufnr)`, and `get_awaiting_approval_children(parent_bufnr)`.
  - Auto-clear `awaiting_approval` on terminal `set_status` (`completed`/`failed`/`cancelled`) and `remove(bufnr)`.
- **`lua/hive/state.lua`**:
  - Add `awaiting_approval?: { tool?: string, since: number }` to `Hive.ParentState` and `Hive.SubagentInfo`.
  - Add `on_tool_approval_requested(bufnr, tool_name)` and `on_tool_approval_finished(bufnr)` resolving parent vs child via `hierarchy.get_parent(bufnr)` (fallback: scan `parents[*].subagents`), emitting `parent_updated`.
  - Auto-clear on `on_chat_done`, `on_chat_stopped`, `on_chat_closed`, `reset_parent_state`, `on_subagent_completed`.
- **`lua/hive/agents/init.lua` (`_setup_chat_events`)**:
  - Subscribe to `CodeCompanionToolApprovalRequested` and `CodeCompanionToolApprovalFinished` (plus safety clear on `CodeCompanionChatDone`, `CodeCompanionChatStopped`, `CodeCompanionChatClosed`):
    1. Resolve tool name: `data.name or (session and session.current_tool) or (parent_state and parent_state.current_tool)`.
    2. Update `hierarchy` and `state.instance()`.
    3. Refresh winbar for `bufnr` and its `parent_bufnr` (if any).
    4. Trigger `status_board.render_now(parent_bufnr)` when `parent_bufnr` exists.

### 2. UI Surfaces
- **Chat Hub (`gA`, `lua/hive/agent_manager.lua`)**:
  - Subscribe to `CodeCompanionToolApprovalRequested` / `CodeCompanionToolApprovalFinished`.
  - Add `HL.STATUS_APPROVAL = "DiagnosticWarn"`.
  - Sort children awaiting approval ahead of normal `running` children.
  - Child status line: `⚠ Approval: <tool>` (or `⚠ Approval required`) in `DiagnosticWarn`.
  - Folded children summary: `▸ N subagent(s) folded · ⚠ M approval`.
  - Parent status line: show `⚠ Approval: <tool>` in `DiagnosticWarn` whenever `parent.awaiting_approval` is set (even if `parent.status == "idle"`).
- **Floating Spinner (`lua/hive/spinner.lua`)**:
  - Add `SpinnerApproval` highlight (linked to `DiagnosticWarn`).
  - `_get_active_parent(view)`: treat a parent as active when `parent.awaiting_approval` is set OR `hierarchy.get_awaiting_approval_children(bufnr)` is non-empty (ensures visibility under `async_delivery = true` after parent goes `idle`).
  - Merge durable `hierarchy` awaiting-approval children into `_build_subagent_lines`.
  - Parent line: `⚠ Approval: <tool>` when `parent.awaiting_approval`.
  - `< 3` subagents: `↳ <Name> ⚠ approval: <tool>  <calls> <time>`.
  - `>= 3` subagents (compact): `Subagents: N  R ⠋  A ⚠` followed by one `↳ <Name> ⚠ approval: <tool>` line per awaiting subagent.
- **In-chat `SubAgents` Status Board (`task.lua`, `consult.lua`, `team/runtime.lua`, `subagent/status.lua`)**:
  - `task.lua`: `⚠ Approval required: <tool>` (or `⚠ Approval required`) when `session.awaiting_approval`.
  - `consult.lua`: same check via `hierarchy.get_session(state.child_bufnr)`.
  - `team/runtime.lua`: `⚠ approval (<tool>)` when `hierarchy.get_session(teammate.bufnr).awaiting_approval`.
  - `status.lua` + `utils.lua`: add `HIGHLIGHTS.approval = "DiagnosticWarn"` and match `Approval` / `approval` / `⚠` in `detect_highlight`.
- **Winbar (`lua/hive/agents/navigation.lua`)**:
  - On a chat awaiting approval itself: `⚠ approval: <tool>` (`DiagnosticWarn`).
  - On a parent chat with awaiting children: `⚠ N approval` (`DiagnosticWarn`).

## Left to the Builder / Testing
- Unit & integration tests in `tests/` (TDD) covering: event routing with and without `data.name` (diff fallback), terminal cleanup, `async_delivery` parent-idle spinner visibility, Chat Hub sorting/rendering/folded badge, status board rendering (`task`/`consult`/`team`), and winbar badges.
