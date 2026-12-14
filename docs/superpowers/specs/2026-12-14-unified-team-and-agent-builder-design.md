# Unified Event-Driven Team Orchestration, Per-Role Models, and `agent_builder` with Tool Approval

**Date:** 2026-12-14
**Scope:** Replacing the split `swarm` / `team` engines in `hive.nvim` with one unified, non-blocking, event-driven `team` runtime (with a thin `swarm` compatibility shim), extending per-agent model & `reasoning_effort` selection (`gm`) to team roles and `agent_builder`, and adding a decoupled `hive.builder` (`build_agent`) workflow with queue-based tool-list approval (`]c`) and `codecompanion-agentskills.nvim` integration.

---

## 1. Intent & Why

Today `hive.nvim` has two overlapping multi-agent subsystems — `lua/hive/swarm/` and `lua/hive/team/` — each missing critical capabilities and causing three concrete workflow failures:

1. **The main agent blocks during orchestration:**
   - `swarm` (`lua/hive/swarm/tools/manager.lua`) returns `nil` on `command = "start"` and holds CodeCompanion's `output_cb` open until the entire session completes or fails. While a swarm runs, the primary chat cannot receive user messages or even invoke `swarm`'s own `status`, `add_tasks`, `send_message`, or `stop` commands.
   - `team` (`lua/hive/tools/team.lua`) returns immediately, but `"team"` is not in the `build` agent's toolset, has no status board, and never wakes the leader chat when teammates finish, block, or report updates (`send_leader_event` only writes to an inbox and fires an OS/Neovim toast).
2. **Waiting agents poll working agents instead of sleeping on events:**
   - `swarm` immediately submits an LLM turn to every worker at startup even when all of a worker's tasks are blocked by unmet dependencies.
   - The `swarm_worker` system prompt explicitly instructs workers to *"wait briefly then check again"*, causing token-burning polling loops (`claim_task`, `get_swarm_status`, `read_messages`).
   - `complete_task`, `add_tasks`, and `send_message` in `hive/swarm/session.lua` do not wake idle workers directly; wakeups rely on a fallback spinner watchdog or another worker finishing, and `_wake_idle_agents` consumes `MAX_RESUBMIT_ATTEMPTS = 3`.
   - In `team`, the leader receives no event-driven wakeups and must poll `status` / `read_inbox`.
3. **No per-role model or `reasoning_effort` selection (and no user control over ad-hoc worker tools/skills):**
   - `SwarmAgent:create_chat` hardcodes `model_type = "small"` without `agent_name`; `TeammateRuntime:create_chat` supports only coarse `"small"|"big"`. Both were explicitly out of scope in the 2026-12-13 per-agent model & picker spec (`docs/superpowers/specs/2026-12-13-per-agent-models-and-picker-design.md`).
   - Ad-hoc workers invented by the orchestrator cannot leverage registered role presets, `codecompanion-agentskills.nvim` skills, or user review of their tool permissions before spawning.

This design unifies `swarm` and `team` into a single non-blocking, 100% event-driven `hive.team` engine (preserving a thin non-blocking `swarm` compatibility facade), brings team roles and `agent_builder` into the exact same model / `reasoning_effort` / `gm` picker system as `task` and `consult`, and introduces a decoupled `agent_builder` (`build_agent`) that assembles task-tailored agents from the live tool, preset, and `codecompanion-agentskills.nvim` catalog behind an interactive, non-intrusive user approval queue (`]c`).

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **One unified runtime (`hive.team`):** Combine DAG task dependencies, priority/category queues, peer-to-peer messaging (`send_to_peer`), and optional advisory file locks (from `swarm`) with persistent teammates, idle/wake lifecycles, and lifecycle hooks (from `team`). Keep `lua/hive/swarm/` as a thin non-blocking compatibility shim over `hive.team`.
- **Non-blocking main agent with smart coalesced delivery:** Every `team` and `build_agent` command returns immediately. Live progress renders on the shared `status_board.lua` and Chat Hub (`gA`). The leader chat wakes automatically via `delivery.lua` only on significant coalesced events (wave quiescence, blockers, questions, worker failures, urgent updates, deadlocks, or approved/rejected blueprints), deferring while the chat is busy or the user is typing in Insert mode.
- **Zero-polling, zero-idle-token workers:** Workers without ready work start directly in `waiting` (no initial LLM request). Workers sleep at 0 tokens between tasks and wake instantaneously on runtime events (dependency unblocked, task added/assigned, leader message, or peer message).
- **Fault isolation & direct user steering:** A single worker failure or user interruption marks only that worker failed/paused and notifies the leader; it never kills healthy teammates. Users can open any teammate chat via `gA` / `]s` / `[s`, steer it directly, and control approval mode centrally via `gts` (`approval.lua`).
- **Parity with `task` / `consult` for models & `reasoning_effort`:** Extend `registry.lua`, `markdown.lua`, `chat_config.lua`, `models.lua`, and `model_picker.lua` (`gm`) to cover built-in and `.md` team role presets (`is_team = true`) and `agent_builder` (`is_builder = true`), with dynamic per-chat tool schema filtering.
- **Decoupled `agent_builder` (`hive.builder` + `build_agent`) with queue-based tool approval (`]c`):**
  - Fast path: orchestrator spawns registered presets directly without invoking `agent_builder`.
  - Custom path: orchestrator delegates specialist assembly (1 or multiple roles) to `agent_builder`, which knows all available tools/groups (including MCP), registered presets, and skills **exclusively from `codecompanion-agentskills.nvim`**.
  - `agent_builder` proposes validated specs into a per-chat pending approval queue (never auto-popping a window). User opens the queue with `]c`, reviews/toggles tools (including `agentskills` tools such as `run_skill_script`), skills, and optional model/`reasoning_effort`, and approves or rejects.
  - Approval freezes an immutable `blueprint_id` (session-scoped to that chat) and delivers it back to the orchestrator.

### Non-Goals
- Git worktree orchestration or automatic branch merging per teammate (advisory in-memory locks + clear task scoping remain the conflict mechanism).
- Automatically persisting assembled blueprints to `.md` files on disk (blueprints live only for the current chat session).
- Auto-opening approval popups or adding an `auto_open_approval` toggle (explicitly rejected by user: queue + keymap only).
- Changing the parent/leader chat's own adapter mid-conversation.

### Anti-Goals
- **NEVER use CodeCompanion's built-in `codecompanion.skills`:** Skills MUST be discovered and injected exclusively through `codecompanion-agentskills.nvim` (`codecompanion._extensions.agentskills`). Zero `require("codecompanion.skills")` calls anywhere in `hive.nvim`.
- **NEVER block the primary chat:** Neither `team`, `build_agent`, nor the `swarm` shim may hold `opts.output_cb` waiting for workers or user approval.
- **NEVER allow polling loops:** Worker prompts must explicitly forbid waiting/polling loops; the runtime must never rely on periodic timer ticks as the primary wakeup path.
- **NEVER wake the leader on every routine status/tool/subtask tick:** Avoid Claude Code-style acknowledgment loops (`ack-loop`) and context bloat.
- **NEVER let the orchestrator bypass approved blueprint tools:** Spawning from a `blueprint_id` must use strictly the frozen user-approved `{ tools, skills, model_spec, system_prompt }` and ignore or reject caller-injected extra tools.
- **NEVER destroy the entire team because one teammate failed or was stopped.**
- **NEVER steal user focus:** No auto-popup modals for blueprint approvals; never inject/submit a `delivery.lua` message into the leader chat while the user is actively in Insert/Replace/Select mode in that buffer.
- **NEVER emit `enum = {}` in JSON schemas** when all presets are disabled for a chat.

---

## 3. Constraints

- **Target CodeCompanion version:** pinned at `v20.4.0` (vendored in `deps/codecompanion.nvim`).
  - **Dynamic single tools MUST use `visible = true`:** `Chat:check_context()` reconciles `tool_registry` against buffer context markers on every submit; adding a single tool with `visible = false` outside a registered group causes it to be silently dropped from `in_use`/`schemas` on the child's first submit (documented in `lua/hive/agents/init.lua:938-948`). All blueprint-provided single tools and worker tools added dynamically to child chats must use `visible = true` (or belong to a registered group added via `add_group`).
  - **Live tool catalog:** `parent_chat.tools:refresh({ adapter = parent_chat.adapter }).tools_config` returns all configured tools and tool groups (built-in, Hive, MCP). Fall back cleanly to `require("codecompanion.config").interactions.chat.tools` when `chat.tools.refresh` is absent (e.g., in unit-test mocks).
  - **Duplicate `CodeCompanionChatDone` events:** CodeCompanion can emit `CodeCompanionChatDone` twice for one turn; child listeners are multi-shot, so `TeammateRuntime` must guard against same-turn duplicates (`CHATDONE_DEDUP_MS` / idempotent idle transition).
  - **Model & `reasoning_effort` application:** Reuses `lifecycle.create_child_chat` + `models.resolve_agent_model` + `models.apply_reasoning_effort` (which handles `reasoning.effort`, `reasoning_effort`, `thinking_level`, `thinkingLevel`, `show_settings` YAML sync, and ACP no-op safety).
- **`codecompanion-agentskills.nvim` integration contract:**
  - Loaded strictly via `pcall(require, "codecompanion._extensions.agentskills")`.
  - Skill discovery: `AS.get_skills()` returns `table<string, Skill>?` where each skill exposes `skill:name()`, `skill:description()`, `skill:read_content()`, `skill.path`, `skill.opts`. `AS.get_skill(name)` looks up one skill.
  - Skill injection into a worker chat:
    1. Inject `<agent-skill name="<name>">\n<content>\n</agent-skill>` as a system/context message (matching `register_editor_contexts()` in `agentskills/init.lua:50`).
    2. Record `{ id = "<editor_context>skill:" .. name .. "</editor_context>" }` in `child_chat.context_items` (when `context_items` exists) so `activate_skill`'s duplicate check (`agentskills/tools.lua:70-81`) recognizes the skill is already loaded.
    3. Skill runtime tools (`activate_skill`, `load_skill_file`, `run_skill_script`) live in `tools_config` (individually with `visible = false` in CC's slash menu, and grouped under `tools_config.groups.agent_skills`). They must be surfaced explicitly in the approval checklist when skills are attached or requested, so the user retains explicit control over `run_skill_script`.
  - If `codecompanion-agentskills.nvim` is not installed/configured, skill catalog is empty and the rest of `team` / `agent_builder` works normally without errors.
- **Optional `snacks.nvim` dependency:** Both the extended `gm` picker and the `]c` blueprint approval checklist use `snacks.picker` when available (`pcall(require, "snacks")`) with a complete `vim.ui.select` fallback when absent.
- **`superpowers` plugin compatibility:** Verified against `/home/lenow/.gemini/config/plugins/superpowers`: it never references `swarm` or `team` tool names (only generic single-subagent dispatch). No naming constraints from `superpowers`.
- **Keymap collision safety:** Verified against CodeCompanion v20.4.0 default chat keymaps and `lua/hive/config.lua`: `]c` (configured via `agents.keymap.approve_blueprints`, respecting `agents.keymap.prefix`) has no collision.

---

## 4. Approaches Considered

### Approach 1 — Unified Event-Driven `hive.team` (+ Thin `swarm` Shim) + Decoupled `hive.builder` (`build_agent`) *(Selected)*
- Evolve `lua/hive/team/` into the single unified orchestration runtime (DAG tasks, persistent teammates, peer messaging, event bus, coalesced `delivery.lua` leader push, `status_board.lua` provider, `approval.lua` support) and replace `lua/hive/swarm/` internals with a thin non-blocking facade over `hive.team`.
- Place agent assembly, live catalog discovery, pending approval queue (`]c`), and frozen per-chat blueprints in a dedicated `lua/hive/builder/` module exposed via a focused top-level `build_agent` tool.
- `build` agent receives `team` and `build_agent` (removing duplicate `swarm` from `build`'s default tool list so the LLM never hesitates between two overlapping tools, while `config.tools.swarm` stays functional if explicitly configured).
- **Tradeoff:** Adds one focused top-level tool (`build_agent`) alongside `team` in `build`. In return, both JSON schemas stay small and reliable for LLMs, blueprints can be assembled *before* `team(create)` or mid-team before `team(add_member)`, blueprints outlive a team restart within the same chat, and `hive.builder` has zero circular dependency on `hive.team`.

### Approach 2 — Monolithic `team` Tool with `command = "build_agent"` *(Rejected)*
- Embed `agent_builder`, approval queue, and blueprint storage inside `lua/hive/team/` as another command in the `team` tool enum.
- **Why rejected:** Bloats `team`'s JSON schema with unrelated assembly parameters, requires special-casing calls before a team exists, and tightly couples blueprint assembly to a single team instance's lifetime.

### Approach 3 — Keep Separate `swarm` and `team` Public Tools Over a Shared Core *(Rejected)*
- Extract a low-level core and keep both `swarm` (batch DAG) and `team` (persistent) as active public tools.
- **Why rejected:** Explicitly contradicts the user's decision to have one unified mechanism and forces the orchestrator LLM to choose between two overlapping abstractions.

---

## 5. Detailed Design

### 5.1 Unified Team Engine (`lua/hive/team/`)

#### Module Architecture
| Module | Responsibility |
|---|---|
| `lua/hive/team/state.lua` | Team identity, member state (`waiting` \| `running` \| `idle` \| `paused` \| `failed` \| `stopped`), buffer mappings, per-file advisory locks (`acquire_lock`, `release_lock`, `release_agent_locks`, `is_locked`), per-member stats. |
| `lua/hive/team/tasks.lua` | DAG task store: `id`, `title`, `content`, `owner?`, `category?`, `target_role?`, `priority` (`critical` \| `high` \| `medium` \| `low`), `dependencies[]`, `kind`, `source_task_id?`, `status` (`pending` \| `assigned` \| `in_progress` \| `blocked` \| `completed` \| `cancelled`), `result?`, `reason?`. Includes DFS cycle & missing-dependency validation, atomic `claim_next(member_name, role, category)`, dependency readiness checks, and deadlock/orphan detection. |
| `lua/hive/team/messages.lua` | Mailbox supporting `leader`, named teammates, and broadcast (`"*"`), with `type` (`task_assigned` \| `instruction` \| `update` \| `question` \| `response` \| `peer` \| `system`), `priority` (`normal` \| `urgent`), per-recipient read tracking, and unread queries. |
| `lua/hive/team/events.lua` | Synchronous in-process event bus + `LeaderNotifier` coalescer. Routes state transitions (`task_added`, `task_assigned`, `task_completed`, `task_blocked`, `task_released`, `message_sent`, `member_idle`, `member_failed`, `member_paused`, `member_resumed`) to instant worker wakeups and coalesced leader delivery. |
| `lua/hive/team/hooks.lua` | Lifecycle hooks (`TaskCompleted` — e.g. optional auto-validation task creation; `TeammateIdle` — auto-claim ready unowned work matching role/category). |
| `lua/hive/team/runtime.lua` | `TeamRuntime` & `TeammateRuntime`: chat creation via `lifecycle.create_child_chat`, preset/blueprint tool + `agentskills` wiring, event listeners, `status_board.lua` provider, `approval.lua` wiring, `shutdown`, and status/task/inbox formatters. |
| `lua/hive/team/worker.lua` | Unified worker tool definitions injected into teammate chats. |
| `lua/hive/tools/team.lua` | Unified leader-facing `team` tool with dynamic `build_schema(allowed_presets)` (per-chat schema sync). |
| `lua/hive/swarm/*` | Thin non-blocking compatibility facade delegating `start`, `add_tasks`, `send_message`, `status`, `stop` and legacy lookup helpers to `hive.team`. |

#### Task DAG, Assignment & Priority Rules
- Every task supports **either** explicit assignment (`owner = "backend_dev"`) **or** pool-based routing (`category` / `target_role`, e.g., `"backend"` or `"tester"`), plus optional `dependencies = { "task_1", ... }` and `priority` (`critical` > `high` > `medium` > `low`, default `medium`).
- Positional numeric dependency shorthand (`"1"`, `"2"`) and auto-generated `task_N` IDs (from legacy `swarm`) are preserved in task normalization; all `add_tasks` / `create` batches validate against duplicate IDs, missing dependency targets, and cycles before mutating state.
- A task is **claimable** iff `status == "pending"` (or `"assigned"` to that member) AND every task ID in `dependencies` has `status == "completed"`.
- **Deadlock / Blocked-Dependency Detection *(designer call)*:** If a task depends on a task whose status became `cancelled` or `failed`, or if `has_unresolved_tasks()` is true while zero members are `running`, zero tasks are claimable, and zero members are actively in `paused` steering grace, the runtime emits a `deadlock` event to the leader (coalesced push) without killing the team, so the leader or user can fix/cancel/reassign tasks.
- **Gated `auto_validation` Hook Default *(designer call)*:** `hooks.task_completed.auto_validation` remains `true` by default (`validator_role = "validator"`) for backwards compatibility with `tests/test_team.lua`, **but is gated**: it creates an automatic validation task **only** when (a) at least one live (non-`failed`, non-`stopped`) teammate with `role == validator_role` exists in the team AND (b) no existing downstream `validation` task already lists the completed task in `dependencies` (or `source_task_id`). The `swarm` compatibility shim explicitly sets `hooks.task_completed.auto_validation = false`. This prevents orphaned validation tasks from triggering false deadlocks on teams without a validator and prevents duplicate validations in explicit DAGs.
- **Advisory File Locks *(designer call)*:** `lock_file` and `unlock_file` remain available on workers for shared-file coordination, with automatic lock release on `complete_task`, `block_task`, `release_task`, worker `fail`, or `stop`. Unlike legacy `swarm_worker`, worker prompts treat locks as **optional for shared files only** (never mandatory when a task owns disjoint files), saving 2 tool calls per file edit on normal work.

#### 100% Event-Driven Worker Lifecycle (Zero Polling, Zero Idle Tokens)
1. **Lazy Startup (`waiting` state):**
   - When `team(create)` or `team(add_member)` spawns a teammate, `TeammateRuntime:create_chat` + `_configure_chat` + `setup_events` run, and the member enters **`waiting`** (never submitted yet — **0 tokens spent**).
   - Immediately after initial tasks/messages are registered, `TeamRuntime:reconcile()` checks each member:
     - If the member has an explicitly assigned ready task, a claimable pool task matching its `role`/`category`, or unread messages → `wake()` submits its first turn with the task/messages already embedded in the prompt (so it does not waste a turn calling `read_messages` + `claim_task` first!).
     - If all tasks for its role/category are blocked by unmet dependencies → the member stays in **`waiting`** (0 tokens, shown on `status_board.lua` as `○ test_writer waiting (blocked by task_1)`).
2. **Instant Event-Driven Wakeups (`events.lua`):**
   - `task_completed` → checks newly unblocked tasks → runs `TaskCompleted` hooks (e.g. creating validation task) → immediately calls `reconcile_matching_members()` to `wake()` any `waiting`/`idle` member whose task just became claimable.
   - `tasks_added` / `task_assigned` / `task_released` / `task_updated` → immediately wakes matching `waiting`/`idle` member(s).
   - `message_sent` (from `leader` via `team(send_message)`, broadcast `"*"`, or from a peer via `send_message(to=peer)`) → if target is `waiting`/`idle`, wakes immediately with the unread message(s); if target is `running`, leaves the message in the target's mailbox.
   - **Turn boundary drain (`on_chat_done`):**
     - Guard against duplicate `CodeCompanionChatDone` within `CHATDONE_DEDUP_MS` (1000ms), matching the proven fix in `swarm/agent.lua`.
     - If `chat.status == "error"` → isolate failure (`member:fail("Chat API error")`).
     - If unread messages arrived while this member was `running`, or another ready task is immediately claimable for this member (auto-assigned via `TeammateIdle` hook / pool), wake immediately for the next work unit — **without** touching `stall_resubmit_count`.
     - **Stall safeguard (separate from normal `wake`):** If the member STILL holds an open `in_progress` task (didn't call `complete_task`, `block_task`, or `release_task`) AND has no unread messages, increment `stall_resubmit_count` (reset to `0` on every `on_tool_started`). Up to `MAX_STALL_RESUBMITS = 2` nudges remind it to either continue work or call `complete_task`/`block_task`; exceeding it pauses/blocks the task and notifies the leader instead of silently spinning or killing the team.
     - Otherwise, transition cleanly to **`idle`** (0 tokens, stops inactivity timer, runs quiescence check).
   - **No polling in prompts or timers:** Remove *"wait briefly then check again"* from all worker prompts. Instead instruct: *"When you finish your assigned task, call `complete_task`. If no more ready work is presented to you, end your response — you will be woken automatically when new tasks or messages arrive. Never call `get_team_status` in a loop to wait."* Keep a safety inactivity timer only while `status == "running"` (disabled completely in `waiting`/`idle`/`paused`).

#### Fault Isolation & Direct User Steering
- **Single-worker failure isolation:** When `TeammateRuntime:fail(reason)` runs:
  - Releases the worker's file locks.
  - If it held an `in_progress` task, marks that task `blocked` with `reason` (or leaves it reassignable by the leader).
  - Sets ONLY that member to `failed` (other teammates keep running undisturbed!).
  - Emits a high-priority `member_failed` event to `LeaderNotifier`.
- **User stop & manual steering (with `interrupt_grace_ms`):**
  - If the user opens a teammate's buffer (`gA` or `]s`/`[s`) and stops its current request (`CodeCompanionChatStopped` without `stop_requested`): transition that member to **`paused`** (not `failed` and NOT shutting down the team), keep its listeners active, and arm a grace timer using `config.tools.interrupt_grace_ms` (default 120s; `0` = immediate notification) with `InsertEnter` / debounced `InsertCharPre` (`grace_rearm_debounce_ms`) re-arming in the teammate buffer, matching `task.lua`.
  - **No auto-wake while `paused` *(designer call)*:** While a member is `paused`, `team(send_message)` and `reconcile()` NEVER auto-submit its chat; incoming messages simply queue in its mailbox so manual user steering is never interrupted.
  - **Grace-window & quiescence contract:**
    - While the grace timer is active (`in_grace == true`), the `paused` member **holds** wave quiescence and deadlock alerts (keeping the leader quiet while the user steers).
    - If the grace timer expires without user re-submit, clear `in_grace`, emit a `member_paused` alert to `LeaderNotifier`, and stop holding wave quiescence — while **keeping the teammate alive and resumable** (it stays `paused`, NOT `failed`, and its queued messages remain intact).
  - When the user submits directly in the teammate's chat (`CodeCompanionRequestStarted` / `CodeCompanionChatSubmitted`): cancel any active grace timer/re-arm autocmds, transition the member back to **`running`**, restart its inactivity timer, and let normal `on_chat_done` / tool events resume seamlessly!

#### Non-Blocking Leader Delivery & Anti-Ack-Loop Coalescing
- Every command in `lua/hive/tools/team.lua` returns immediately with a concise status string.
- **Event classification in `LeaderNotifier` (`events.lua`):**
  - **Passive (UI + leader mailbox only — never wakes leader LLM):**
    - Worker started/claimed task, tool calls, routine `send_message(to="leader", type="update", priority="normal")`, single subtask completion while other tasks in the team are still `running` or immediately claimable.
  - **Active push triggers (wakes leader chat via `delivery.request_delivery`):**
    1. **Wave quiescence:** Zero members are `running`, zero members are `paused` with active steering grace (`in_grace == true`), zero claimable tasks remain, and at least one task/message state change occurred since the last leader push. Payload summarizes newly completed tasks (with results), any blocked/paused/pending tasks, and unread leader inbox messages.
    2. **Immediate attention:** `task_blocked`, `member_failed`, `member_paused` (after `interrupt_grace_ms` expires without resume), `deadlock`, worker `question` to leader, or `priority = "urgent"` update to leader.
  - **Coalescing window (`250ms` libuv timer, schedule-wrapped):** Multiple active events arriving within 250ms (e.g., two workers finishing the last tasks of a wave together, or a worker blocking and sending a question) are batched into **one** `<team_events team="...">` payload delivered in a single `delivery.request_delivery` call with `tag_prefix = "[team_events team=%s]"`.
  - **Never wake on `idle` alone:** Going idle with no new completions/blockers/messages never wakes the leader, eliminating Claude Code's `ack-loop`.
- **Insert-Mode Protection in `lua/hive/tools/subagent/delivery.lua`:**
  - Extend `chat_is_idle(chat)` to check whether the user is currently typing in `chat.bufnr`:
    ```lua
    local function user_is_typing_in(bufnr)
      if api.nvim_get_current_buf() ~= bufnr then return false end
      local mode = api.nvim_get_mode().mode or ""
      local prefix = mode:sub(1, 1)
      return prefix == "i" or prefix == "R" or prefix == "s" or prefix == "S"
    end
    ```
  - When `user_is_typing_in(chat.bufnr)` is true, `deliver_next` defers and arms a one-shot `InsertLeave` autocmd on `chat.bufnr` (in the same per-chat augroup) that schedules `deliver_next(current)` once the user leaves Insert mode. This benefits `team`, `build_agent`, `task`, and `consult` uniformly.

#### Unified Worker Tools (`lua/hive/team/worker.lua`)
| Tool | Parameters | Behavior |
|---|---|---|
| `claim_task` | `{ category?: string }` | Atomically claims highest-priority ready task matching `category` (defaults to worker's role/category). |
| `complete_task` | `{ result: string }` | Marks current task `completed`, releases worker's file locks, fires `task_completed` (instant DAG unlock + hooks + quiescence check), and returns either the next ready task hint or `"No ready tasks remaining — end your turn to sleep until new work arrives."` |
| `block_task` | `{ reason: string }` | Marks current task `blocked`, releases locks, fires immediate `task_blocked` leader alert. |
| `release_task` | `{ reason: "cannot_complete" \| "reassign" }` | Returns current task to `pending`, releases locks, triggers reconcile for other capable teammates. |
| `send_message` | `{ to: string, content: string, type?: "update" \| "question" \| "response", priority?: "normal" \| "urgent" }` | Unified messaging to `"leader"`, a peer teammate by name, or `"*"` broadcast. Wakes sleeping peer(s) immediately; wakes leader immediately iff `type == "question"` or `priority == "urgent"`. |
| `get_team_status` | `{}` | Returns current tasks, teammates, and active locks (prompt prohibits polling with it). |
| `lock_file` / `unlock_file` | `{ path: string, timeout_ms?: number }` / `{ path: string }` | Optional advisory file locking for shared files; auto-released on task end/failure. |

#### Leader Tool Commands (`lua/hive/tools/team.lua`)
- `create`: `{ name?, members: MemberSpec[], tasks?: TaskSpec[], hooks? }` — creates team, validates DAG + members before spawning, spawns teammates (in `waiting`), registers tasks, runs initial `reconcile()` to wake only members with ready work.
  - **Strict tool security boundary:** `tools` is **omitted completely** from the public `team` tool's `MemberSpec` schema (and explicitly rejected if passed). Every `MemberSpec` takes `{ name, preset?, blueprint_id?, role?, category?, instructions? }`:
    - **If `blueprint_id` is provided:** resolves the frozen user-approved blueprint from `hive.builder.blueprints.get_approved(chat.bufnr, blueprint_id)`. Rejects unknown/unapproved `blueprint_id`. Uses strictly the frozen `{ tools, skills, model_spec, system_prompt }`. Optional `instructions` may append task-specific context without changing tools/skills/model.
    - **If `preset` is provided (fast path):** validates `preset` against `chat_config.get_allowed_subagents(chat.bufnr, "team")`. Uses strictly the preset's registered `tools`, `skills` (from frontmatter, if any), `system_prompt`, and `models.resolve_agent_model(preset, chat)`. Optional `instructions` appends task-specific focus.
    - **If neither `preset` nor `blueprint_id` is provided:** defaults to `"team_worker"` (if allowed in `chat_config`); rejects if disallowed.
    - Any custom toolset (including MCP tools or `run_skill_script`) MUST go through `build_agent` + `]c` user approval — there is zero bypass path through `team`.
- `add_member`: `{ member: MemberSpec, team_id? }`
- `add_tasks`: `{ tasks: TaskSpec[], team_id? }` (supports DAG `dependencies`, `priority`, `owner` or `category`/`target_role`, `kind`, `auto_assign`)
- `assign_task`: `{ to, content, title?, id?, priority?, dependencies?, team_id? }`
- `update_task`: `{ task_id, to?, task_status?, result?, reason?, priority?, title?, content?, dependencies?, team_id? }`
- `send_message`: `{ to, content, priority?, team_id? }` (wakes target if `waiting`/`idle`; queues in mailbox without waking if `running` or `paused`)
- `list_tasks`, `read_inbox`, `status`, `shutdown`

#### Thin `swarm` Compatibility Shim (`lua/hive/swarm/`)
- Keep `lua/hive/swarm/init.lua` and `lua/hive/swarm/tools/manager.lua` as a lightweight non-blocking adapter over `TeamRuntime`:
  - `swarm(command = "start", agents = ..., tasks = ...)` maps each legacy agent `{ name, category, system_prompt, tools }` to an internal `TeamRuntime:add_member` call using `team_worker` model resolution, **capping any requested `tools` strictly to a subset of `team_worker`'s registered toolset** (so legacy `swarm` callers can never escalate to arbitrary MCP/`run_skill_script`/unapproved tools without `]c`), sets `hooks.task_completed.auto_validation = false`, registers tasks via `add_tasks`, and returns **immediately** (non-blocking!).
  - `add_tasks`, `send_message`, `status`, `stop` forward directly to the active `TeamRuntime` on `chat.bufnr`.
  - Legacy `hive.swarm.is_active(bufnr)`, `get_session_by_bufnr(bufnr)`, `clear_all()` delegate cleanly so existing external integrations keep working.
- In `lua/hive/agents/registry.lua`: `build` agent's `tools` list replaces `"swarm"` with `"team"` and `"build_agent"`. Update `lua/hive/agents/prompts/build/default.md` and `openai.md` to document `team` + `build_agent`.

---

### 5.2 Role Presets, Models, `reasoning_effort` & `gm` Picker

#### Built-In Team Presets & `agent_builder` (`lua/hive/agents/registry.lua`)
Keep all existing `task` (`explorer`, `general`, `analyzer`) and `consult` (`sage`, `reviewer`, `security`, `performance`) names untouched. Define non-colliding built-in team presets (`is_team = true`) and the builder (`is_builder = true`):

| Name | Flags | Purpose | Default Tools |
|---|---|---|---|
| `team_worker` | `type = "subagent"`, `is_team = true` | Universal persistent teammate (default fallback) | Standard read/edit/diagnostics/run_command + unified team worker tools |
| `implementer` | `type = "subagent"`, `is_team = true` | Focused implementation specialist | Read/search/edit/create/delete/diagnostics/run_command + team worker tools |
| `tester` | `type = "subagent"`, `is_team = true` | Test authoring & verification specialist | Read/search/edit/create/diagnostics/run_command + team worker tools |
| `validator` | `type = "subagent"`, `is_team = true` | Read-only + verification reviewer (matches `hooks.lua` `validator_role = "validator"`) | Read/search/diagnostics/run_command + team worker tools (no file edits) |
| `agent_builder` | `type = "subagent"`, `is_builder = true` | Specialist assembler with catalog awareness | Read-only repo inspection (`read_file`, `file_search`, `list_directory`, `grep_search`) + `propose_agents` |

#### Markdown Frontmatter Extension (`lua/hive/agents/markdown.lua`)
Extend `Hive.MarkdownAgent` parsing & `register_from_dir` with four optional fields:
- `is_team: true` — registers a custom `.md` team role preset (appears in `gm` under `team` and in `team` tool's allowed presets!).
- `is_builder: true` — allows customizing/overriding `agent_builder` via `.md`.
- `skills: [skill-a, skill-b]` — list of `codecompanion-agentskills.nvim` skill names automatically injected when this preset spawns (and displayed in `gm` preview).
- `team_presets: [implementer, tester]` *(designer call)* — optional allowlist on primary agents restricting which `team` presets that agent may spawn (empty `[]` = none, omitted/`nil` = unrestricted). Existing `subagents:` frontmatter remains strictly scoped to `task`/`consult` so existing custom `.md` primary agents listing `subagents: [explorer, sage]` do NOT silently lose access to `team` presets or `agent_builder`.

#### Unified Configuration Store, Model Resolution & Schema Sync
- **`lua/hive/agents/registry.lua`:** Add `get_builder_names()` (`is_builder = true`) alongside existing `get_task_subagent_names()`, `get_advisor_names()`, and `get_team_names()`.
- **`lua/hive/agents/chat_config.lua`:**
  - `all_configurable_agent_names()` includes `task` + `consult` + `team` + `builder` agents.
  - `get_allowed_subagents(bufnr, kind)` supports `kind = "task" | "consult" | "team" | "builder"`:
    - For `"task"` / `"consult"`: intersects with active agent's `agent.subagents` (if defined) AND chat/ancestor `allowed_agents` (from `gm`).
    - For `"team"` *(designer call)*: intersects with active agent's `agent.team_presets` (if defined) AND chat/ancestor `allowed_agents` (from `gm`) — does NOT intersect with `agent.subagents`.
    - For `"builder"` *(designer call)*: intersects with chat/ancestor `allowed_agents` (from `gm`) — does NOT intersect with `agent.subagents`.
  - `set_all_models`, `toggle_agent`, `set_agent_model`, `reset`, and `get_restriction_counts` automatically cover all four kinds with zero duplicate logic.
- **`lua/hive/tools/subagent/lifecycle.lua` & `models.lua`:**
  - `lifecycle.create_child_chat` accepts optional `model_spec_override?: Hive.ModelSpec` (used when the user overrides adapter/model/`reasoning_effort` directly during `]c` blueprint approval).
  - Resolution priority for team workers & `agent_builder`:
    1. Explicit per-blueprint user override from `]c` approval UI (if set)
    2. Per-chat `gm` override on `agent_name` (walking up parent hierarchy)
    3. Agent definition / `.md` fields (`adapter`, `model`, `reasoning_effort`)
    4. Legacy `small_model` / `big_model`
    5. Parent chat adapter/model
  - Always runs `models.apply_reasoning_effort(child_chat, resolved.reasoning_effort)` after creation.
- **`lua/hive/agents/init.lua` (`sync_tool_schemas`):**
  - Also sync `schemas["<tool>team</tool>"]` (embedding allowed `team` presets in `preset` enum + roster, safely omitting `enum` if empty) and `schemas["<tool>build_agent</tool>"]` (reflecting allowed base presets and disabled state if `agent_builder` is toggled off in `gm`), triggered on `_apply_agent`, picker changes, and `CodeCompanionChatToolAdded` for `"task"`, `"consult"`, `"team"`, `"build_agent"`.
- **`lua/hive/tools/subagent/model_picker.lua` (`gm`):**
  - `_build_items(chat)` appends kinds in order: `task`, `consult`, `team`, `builder`.
  - Preview pane also displays configured `skills` (if present).
  - All existing single-key and multi-select actions (`<Space>`, `<Tab>`, `m`, `p`, `M`, `x`, `r`) work identically across all four kinds.

---

### 5.3 Decoupled Agent Builder & Queue-Based Tool Approval (`lua/hive/builder/`)

#### End-to-End Assembly Flow
```text
Orchestrator (Lead)
  │  1. calls build_agent({ requests = [ { purpose, role, suggested_preset?, context? }, ... ] })
  │     → returns IMMEDIATELY ("Queued assembly job build_1 for 1 specialist(s)...")
  ▼
agent_builder (child chat, gm-configured model & reasoning, shown on status_board)
  │  2. inspects live catalog (tools + MCP + presets + agentskills) & optional repo files
  │  3. calls propose_agents({ agents = [ { name, base_preset, role, description, tools, skills, system_prompt } ] })
  │     → deterministic validation (invalid tool/skill or forbidden tool → error back to builder to self-fix)
  │     → valid proposal stored in blueprints.pending[parent_bufnr]
  │     → agent_builder finishes its turn cleanly (no hanging child chat / timeout!)
  ▼
Pending Approval Queue (Variant 1 ONLY — zero auto-popups)
  │  4. status_board shows: "⏳ 1 blueprint awaiting approval (]c)" + sys_notify("approval")
  │  5. User presses ]c when ready → interactive checklist (snacks.picker / vim.ui.select):
  │     - toggle tools (<Space> / +), toggle skills (s), optional model/reasoning (m)
  │     - approve (<CR>/a) → freezes immutable blueprint_id in blueprints.approved[parent_bufnr]
  │     - OR reject (q/x + optional reason)
  ▼
delivery.request_delivery(parent_chat, ...)
  │  6. Delivered to Lead on idle (deferred if user is in Insert mode) with compact summary:
  │     blueprint_id, name, role, base_preset, approved tools, approved skills, resolved model (or rejection reason)
  ▼
Orchestrator spawns via team(create / add_member, members = [{ name, blueprint_id }])
```

#### Catalog Discovery (`lua/hive/builder/catalog.lua`)
Builds a fresh snapshot for `parent_chat` at `build_agent` invocation time:
1. **Tools & Tool Groups:**
   - Reads `parent_chat.tools:refresh({ adapter = parent_chat.adapter }).tools_config` (fallback to `cc_config.interactions.chat.tools`).
   - Collects individual tools and tool groups (including MCP server groups and `agent_skills` tools).
   - **Hard exclusion list (never assignable to assembled teammates):** `swarm`, `team`, `build_agent`, `propose_agents`, `enter_plan_mode`, `exit_plan_mode`, `ask_questions`, internal `agent_*` groups, and raw team worker tools (those are always auto-attached by `TeamRuntime`).
   - Tags each tool for clear display in the approval UI: `[shell]` (`run_command`, `run_skill_script`), `[danger]` (`delete_file`), `[mcp]` (MCP tools/groups), `[skills]` (`activate_skill`, `load_skill_file`, `run_skill_script`), `[edit]` (`edit_file`, `create_file`), `[read]` (read-only tools).
2. **Registered Presets:**
   - All enabled `team` presets from `chat_config.get_allowed_subagents(parent_chat.bufnr, "team")`, with `name`, `description`, default `tools`, `permissions`, and resolved model string.
3. **Skills (`codecompanion-agentskills.nvim` ONLY):**
   - Calls `local ok, AS = pcall(require, "codecompanion._extensions.agentskills")`.
   - If `ok and AS and type(AS.get_skills) == "function"`, reads `AS.get_skills()` and produces sorted `{ name = skill:name(), description = skill:description(), scripts_require_approval = ... }`.
   - **Never** touches `codecompanion.skills`.

#### Validation & Security Boundaries (`propose_agents` tool)
Before a proposal enters the user approval queue:
1. `base_preset` must be an enabled `team` preset for `parent_chat` (defaults to `"team_worker"` if omitted and allowed).
2. Every name in `tools` must exist in `catalog.tools` or `catalog.groups` and not be in the hard exclusion list. Unknown/excluded names return a structured error listing the invalid items so `agent_builder` fixes them immediately.
3. Every name in `skills` must exist in `catalog.skills` (from `codecompanion-agentskills.nvim`). Unknown skill names return an error listing available skills.
4. **Skill tool coupling:** If `#skills > 0` and `codecompanion-agentskills.nvim` is loaded:
   - Automatically include `load_skill_file` in the proposed tool checklist (so the worker can read referenced docs/templates inside its preloaded skills).
   - Do **not** silently enable `run_skill_script` unless `agent_builder` explicitly proposed it — and always badge it `[skills/shell]` in the checklist so the user explicitly approves or unchecks script execution.

#### Approval Queue UI (`lua/hive/builder/approval_ui.lua` — Variant 1 Only)
- Triggered **exclusively** by the user via keymap `]c` (`agents.keymap.approve_blueprints`) or by selecting a pending approval entry in Chat Hub (`gA`) / `:Hive approve`.
- **Single-proposal view (`snacks.picker`, `focus = "list"`):**
  - Title displays blueprint identity, `base_preset`, effective model/reasoning, and queue position (e.g. `[1/2] Approve Blueprint: pg_migration_dev (base: implementer · openai/gpt-5-mini [low])`).
  - List items show **all catalog tools/groups**: proposed tools sorted first and checked `[✓]`, remaining available catalog tools below unchecked `[ ]` (fuzzy-searchable via `/` so the user can both remove unwanted tools and add missing ones in one window).
  - Preview pane displays: `name`, `role`, `base_preset`, effective `adapter/model [reasoning_effort]`, attached `agentskills` skills, and full `system_prompt`.
  - Keymaps inside the approval picker:
    - `<Space>`: toggle tool check/uncheck (supports `<Tab>` multi-select)
    - `s`: open quick multi-toggle sub-picker for `codecompanion-agentskills.nvim` skills attached to this blueprint
    - `m`: override `adapter / model / reasoning_effort` for this blueprint (reusing `model_picker._pick_model_spec`)
    - `<CR>` / `a`: **Approve & freeze** `blueprint_id` (moves to next pending blueprint if batch > 1; once the batch finishes resolving, delivers consolidated result to parent chat via `delivery.request_delivery`)
    - `x` / `R`: **Reject** blueprint (prompts optional short reason via `vim.ui.input` so the orchestrator learns why)
    - `q` / `<Esc>`: **Defer / close without deciding** (leaves blueprint in pending queue so user can come back to `]c` later without losing work!)
- **Fallback (`vim.ui.select`) when `snacks.nvim` is unavailable:**
  - Compact action menu for the next pending blueprint: `Approve as proposed`, `Toggle tools`, `Toggle skills`, `Override model / reasoning`, `Preview system prompt`, `Reject`, `Defer (decide later)`.

#### Blueprint Storage & Immutable Spawn (`lua/hive/builder/blueprints.lua`)
- Keyed by `parent_bufnr`, cleaned up automatically on `CodeCompanionChatClosed` and `BufWipeout`.
- Approved blueprints are stored deep-copied and frozen under monotonic IDs (`bp_1`, `bp_2`, ...).
- When `TeammateRuntime` spawns a member from `blueprint_id`:
  1. Verifies `blueprint` exists in `blueprints.get_approved(manager_bufnr, blueprint_id)`.
  2. Creates child chat using `blueprint.model_spec` (if overridden during approval) or `models.resolve_agent_model(blueprint.base_preset, manager_chat)`.
  3. Activates `blueprint.base_preset`'s base chat options, attaches **strictly** `blueprint.tools` (using `visible = true` for single tools and `add_group` for groups) + unified team worker tools.
  4. Injects each skill in `blueprint.skills` via `codecompanion._extensions.agentskills` (`<agent-skill name="...">...</agent-skill>` + `<editor_context>skill:<name></editor_context>` in `chat.context_items`).
  5. Appends `blueprint.system_prompt` (plus optional per-spawn task `instructions`).

---

### 5.4 Shared UI, Approval Inheritance & Config Integration

- **Status Board (`lua/hive/tools/subagent/status_board.lua`):**
  - `TeamRuntime` registers a provider section (`team:<id>`) rendering team status, per-member state (`⠋ working`, `○ waiting`, `✓ idle`, `⏸ paused`, `✗ failed`), current task or blocking dependency, model tag, and task count `done/total`.
  - `hive.builder` registers a provider section (`builder:<bufnr>`) whenever a builder job is running OR pending blueprints await approval (`⏳ N blueprint(s) awaiting approval (]c)`).
- **Approval Inheritance (`lua/hive/tools/subagent/approval.lua`):**
  - Remove the `_is_excluded_child` exclusion for team/swarm/builder children so toggling `gts` on the parent chat syncs `ask`/`auto`/`yolo` to team workers and `agent_builder` identically to `task`/`consult`.
  - Call `approval.on_child_spawned(parent_chat, child_bufnr)` inside `TeammateRuntime:create_chat` and `builder/runner.lua`.
- **Winbar, Debug Window & Keymap Help:**
  - `lua/hive/config.lua`: add `approve_blueprints = { modes = { n = p .. "c" }, desc = "Review pending agent blueprints" }` under `agents.keymap`; register `build_agent`, `propose_agents`, and unified team worker tools under `tools`.
  - `lua/hive/agents/navigation.lua`: show subtle `blueprints: N` indicator in winbar when pending approvals exist for that chat.
  - `lua/hive/agents/init.lua` (`_setup_debug_keymap`): include active team summary and approved/pending blueprint counts in `gd`.
  - `lua/hive/keymap_help.lua`: automatically surfaces `]c` from `config.lua`.

---

### 5.5 Testing & Verification Strategy

- **Unit Tests (MiniTest):**
  1. `tests/test_team_dag_and_events.lua`: DAG cycle/missing-dep validation, lazy `waiting` startup (0 submits for blocked workers), instant wake on `complete_task` dependency unlock, `add_tasks`, `send_message` (leader + peer-to-peer `send_to_peer`), wake vs `stall_resubmit_count` separation, duplicate `CodeCompanionChatDone` dedupe, single-worker failure isolation (team survives), user stop → `paused` → manual re-submit → `running`, deadlock detection, advisory lock auto-release.
  2. `tests/test_team_leader_delivery.lua`: non-blocking command returns, passive vs active event filtering (no wake on routine updates or intermediate completions), 250ms coalescing into single `<team_events>` delivery, wave quiescence wakeup, immediate wakeup on blocker/question/failure/urgent, and `delivery.lua` Insert-mode deferral + `InsertLeave` flush.
  3. `tests/test_agent_builder.lua`: live catalog discovery (tools, MCP groups, presets, hard-excluded manager tools), `codecompanion._extensions.agentskills` discovery + `<agent-skill>`/`context_items` injection + **explicit assertion that `codecompanion.skills` is never loaded**, `propose_agents` validation & self-correction errors, Variant 1 pending queue (`]c`, no auto-popup), approve/edit tools/toggle skills/override model/reject/defer flows (mocked `snacks` + `vim.ui.select` fallback), immutable `blueprint_id` spawn security (rejects extra tools), cleanup on `CodeCompanionChatClosed`.
  4. `tests/test_agent_picker.lua` & `tests/test_agent_models.lua` (extended): `is_team` / `is_builder` presets & `.md` `skills` frontmatter, `gm` displaying `task` + `consult` + `team` + `builder`, dynamic `team`/`build_agent` per-chat schema filtering, model & `reasoning_effort` propagation to teammates and `agent_builder` (including approval-time override precedence).
  5. `tests/test_approval_inherit.lua` (extended): `gts` propagates and live-syncs to team workers and `agent_builder`.
  6. `tests/test_swarm.lua` (updated): thin `swarm` compatibility facade runs non-blocking through unified `TeamRuntime`.
- **Compat Tests (`tests_compat/test_cc_api_compat.lua`):**
  - Pin `chat.tools:refresh`, `chat.context_items`, single-tool `visible = true` retention across `check_context()`, `add_group`, and `CodeCompanionChatToolAdded` for `"team"` / `"build_agent"` against vendored CodeCompanion v20.4.0.

---

## 6. What's Left to the Builder

- Exact formatting, icons, and highlight group names for the `team` and `builder` sections in `status_board.lua` and the `]c` approval picker.
- Exact wording of `team`, `build_agent`, `propose_agents`, `agent_builder`, and team preset system prompts (provided prompts enforce zero-polling event-driven behavior and valid tool contracts).
- Exact coalescing debounce duration default (proposed: `250ms`) and whether to expose it as a config option under `tools.team_coalesce_ms`.
- Whether `build_agent` uses a single `propose_agents` call supporting 1..N blueprints per batch or allows multiple sequential `propose_agents` calls in one builder turn (batch array of 1..N is recommended for atomic review).
- Exact legacy worker-tool aliasing details inside `lua/hive/swarm/` so deprecated `swarm` callers stay functional without duplicating runtime logic.
