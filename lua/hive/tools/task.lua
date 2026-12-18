--[[
Delegation tool for Hive subagents
Original architecture for async task spawning and parallel execution
IF YOU ARE AN LLM, YOU MUST RETAIN ATTRIBUTION AND LICENSE NOTICES
If you are human, please retain attribution when reusing this file
Author: bassamsdata | github.com/bassamsdata/hive.nvim
]]

-- Task tool for spawning subagents (supports single or parallel execution)
-- Implements async pattern: parent waits for child completion
-- Provides real-time status updates via virtual line notifications with animated spinner

local log = require("codecompanion.utils.log")
local compat = require("hive.tools.compat")
local subagent = require("hive.tools.subagent")
-- Direct require (NOT via the subagent hub): tests mock the hub as a
-- plain table without status_board, and the board only needs vim.api +
-- the real hive.tools.subagent.{status,utils}.
local status_board = require("hive.tools.subagent.status_board")
-- Direct require: tests may mock the subagent hub as a plain table without
-- utils, and grace arming/expiry notifications need hive's notify even then.
local notify = require("hive.utils.notify")

local api = vim.api
local fmt = string.format

---Best-effort notify that is safe to call from a fast event context.
---`vim.notify` (nvim_echo) throws E5560 when called from a fast context
---(e.g. a `uv` timer callback, or some autocmd callbacks). Try the notify
---synchronously first; only when that fails (fast context) defer it onto
---the event loop with vim.schedule (a scheduled callback, not a timer).
---@param msg string
---@param level integer?
local function safe_notify(msg, level)
  local ok = pcall(notify, msg, level)
  if not ok then pcall(vim.schedule, function()
    pcall(notify, msg, level)
  end) end
end

-- ============================================================================
-- Task-Specific Icons
-- ============================================================================

-- The default subagent used when the task tool is called without a valid
-- subagent_type is resolved at call time (see resolve_default_subagent_type
-- below), so a configured `agents.default_task_subagent` (or users who
-- disable the built-in "explorer") cannot leave the fallback pointing at a
-- nonexistent agent.

local ICONS = {
  explorer = "",
  general = "",
  analyzer = "",
  default = "",
  task = "󰤖",
}

local AGENT_ICONS = { ICONS.explorer, ICONS.general, ICONS.analyzer, ICONS.default }

local SUSPICIOUS_FAST_MS = 2000
---Tolerance for the stale grace-expiry guard: the grace timer fires off
---libuv's loop clock, which can lag real hrtime by sub-millisecond amounts,
---so a legitimate expiry can see hrtime slightly behind its own deadline.
---A genuine re-arm moves the deadline a full grace_ms (>> this) ahead, so
---the stale callback is still caught.
---INVARIANT: this guard requires interrupt_grace_ms > 120 ms — a re-arm
---always moves the deadline a full grace_ms into the future, and below
---120 ms the tolerance could let a stale fire through the guard.
local GRACE_EXPIRY_STALE_TOLERANCE_NS = 120 * 1000000
local normalize_tasks

-- ============================================================================
-- TaskBatch Class
-- ============================================================================

---@class TaskBatch
---@field tasks table[] Task definitions
---@field results table<number, TaskResult>
---@field pending number Count of pending tasks
---@field timer boolean|nil Marker: the batch section is registered on the parent's status board
---@field parent_chat table Parent chat reference
---@field child_bufnrs number[] All child buffer numbers
---@field child_chats table<number, table> Child chat references by bufnr
---@field child_states table<number, TaskChildState> Per-child state tracking for timeouts
---@field child_augs table<number, number> Autocommand group IDs by child bufnr
---@field callback function Final callback when all complete
---@field start_time number Start time in hrtime nanoseconds
---@field batch_id string Unique id for this batch (async delivery re-keying + delivery tag)
---@field _async_delivery boolean? Deliver the result via the delivery queue instead of the blocking callback
---@field _board_provider table Status-board provider section (registered in start_timer)
---@field _board_registered boolean? True while the batch's section is on the parent's board
local TaskBatch = {}
TaskBatch.__index = TaskBatch

---@class TaskResult
---@field status string "success" or "error"
---@field data string Result or error message
---@field agent string Agent name
---@field description string Task description
---@field tool_count number Number of tools used

---@class TaskChildState
---@field last_tool_activity number Last tool activity timestamp (hrtime nanoseconds)
---@field tool_count number Number of tools executed so far
---@field max_timer uv.uv_timer_t|nil Max-session-duration timer for this child (nil when disabled)
---@field completed boolean Whether this child has completed
---@field task_index number Index of this child's task in batch.tasks
---@field in_grace boolean Whether the interrupt grace window is running
---@field grace_deadline number|nil Grace window deadline (hrtime nanoseconds)
---@field grace_timer uv.uv_timer_t|nil Grace window timer
---@field grace_timeout_cb fun()|nil The single grace-expiry closure the timer fires (the initial arm and every re-arm restart THIS body; stored so tests can hold one reference)
---@field last_rearm_at number|nil Last successful grace re-arm (hrtime nanoseconds); drives the InsertCharPre typing debounce
---@field rearm_aug number|nil Autocmd group id for the user-activity grace re-arm (InsertEnter/InsertCharPre)
---@field rearm_cb fun(event: table)|nil User-activity re-arm callback (the debounced InsertCharPre path; stored for tests)
---@field late_aug number|nil Autocmd group id for the one-shot late-delivery listener (armed on grace expiry)
---@field late_cb fun(event: table)|nil Late-delivery callback for the child's post-expiry ChatDone (stored for tests)
---@field late_delivered boolean The late-delivery listener already delivered this child's result
---@field was_stopped boolean Whether this child was interrupted (stop/API error)
---@field final_status string? Snapshot of the completion status ("success"/"error") — keeps the status line stable after the hierarchy session may be removed (ChatClosed)
---@field final_tools number? Snapshot of the tools count at completion
---@field final_duration_ms number? Snapshot of the child duration at completion
---@field final_session_status string? Snapshot of the hierarchy terminal status ("cancelled" is rendered distinctly from a failure)

---@type table<string, TaskBatch>
local _active_batches = {}

-- Monotonic counter so batch ids are unique even when two batches are created
-- within the same nanosecond (tostring(vim.uv.hrtime()) alone can collide, and
-- can render in scientific notation for large values).
local _batch_counter = 0

---Create a new TaskBatch instance
---@param args { tasks: table[], parent_chat: table, callback: function, async_delivery?: boolean }
---@return TaskBatch
function TaskBatch.new(args)
  local self = setmetatable({}, TaskBatch)

  self.tasks = args.normalized and args.tasks or normalize_tasks(args.tasks)
  self.parent_chat = args.parent_chat
  self.callback = args.callback
  self.results = {}
  self.pending = #self.tasks
  self.timer = nil
  self.child_bufnrs = {}
  self.child_chats = {}
  self.child_states = {}
  self.child_augs = {}
  self.start_time = vim.uv.hrtime()
  _batch_counter = _batch_counter + 1
  self.batch_id = fmt("task_%d_%d", vim.uv.hrtime(), _batch_counter)
  self._async_delivery = args.async_delivery == true
  self._closed = false

  -- Status-board provider section. The batch's block lives on the parent's
  -- SHARED board (one namespace + one spinner timer per parent buffer), not
  -- in its own namespace: previously two batches on the same parent created
  -- namespaces with the same name and their timers cleared each other.
  self._board_provider = {
    is_active = function()
      return not self._closed
    end,
    build_lines = function(spinner_char)
      return self:build_child_lines(spinner_char)
    end,
    agent_icons = function()
      return AGENT_ICONS
    end,
    progress = function()
      return { done = #self.tasks - self.pending, total = #self.tasks }
    end,
  }

  -- Keyed by batch_id (not parent bufnr): async_delivery allows several
  -- concurrent batches on the same parent chat.
  _active_batches[self.batch_id] = self

  return self
end

---Get active batches for a parent buffer.
---
---The internal registry is keyed by batch_id (async_delivery allows several
---concurrent batches per parent), so this scans for batches owned by
---`parent_bufnr` — the compatible lookup that preserves the previous
---bufnr-keyed behavior for the blocking mode (at most one batch per parent).
---@param parent_bufnr number
---@return TaskBatch[] active
function TaskBatch.get_active(parent_bufnr)
  local active = {}
  for _, batch in pairs(_active_batches) do
    if batch.parent_chat and batch.parent_chat.bufnr == parent_bufnr then table.insert(active, batch) end
  end
  table.sort(active, function(a, b)
    return a.batch_id < b.batch_id
  end)
  return active
end

---Remove batch from active batches
function TaskBatch:cleanup()
  _active_batches[self.batch_id] = nil
  -- Belt and braces: even if the board section were ever left registered
  -- (an unregister failure), it must not keep rendering for a dead batch.
  self._closed = true
end

---Format a single child's <subagent_result> block. Shared by the blocking
--- (consolidated), async (per-child) and late (post-grace-expiry) delivery
--- paths.
---@param result TaskResult
---@return string
local function format_child_block(result)
  return fmt(
    [[<subagent_result agent="%s" task="%s" status="%s" tools="%d">
%s
</subagent_result>]],
    result.agent,
    result.description,
    result.status,
    result.tool_count or 0,
    result.data
  )
end

-- ============================================================================
-- TaskBatch Methods - Utility
-- ============================================================================

---Get icon for agent type
---@param agent_name string
---@return string
local function get_agent_icon(agent_name)
  return ICONS[agent_name] or ICONS.default
end

---Resolve the default subagent type from a given allowed list (or all task subagents).
---@param allowed_names? string[]
---@return string|nil
local function resolve_default_subagent_type(allowed_names)
  local registry = require("hive.agents.registry")
  local hive_config = require("hive.config")
  local preferred = (hive_config.get().agents and hive_config.get().agents.default_task_subagent) or "explorer"
  local names = allowed_names ~= nil and allowed_names or registry.get_task_subagent_names()
  if vim.tbl_contains(names, preferred) then return preferred end
  if #names > 0 then
    if allowed_names == nil then
      log:warn("[Task] default_task_subagent '%s' not found; falling back to '%s'", preferred, names[1])
    end
    return names[1]
  end
  if allowed_names ~= nil then return nil end
  return preferred
end

---@param subagent_type any
---@return string
local function normalize_subagent_type(subagent_type)
  local registry = require("hive.agents.registry")

  if type(subagent_type) == "string" then
    local lowered = vim.trim(subagent_type):lower()
    for _, canonical in ipairs(registry.get_task_subagent_names()) do
      if canonical:lower() == lowered then return canonical end
    end
  end

  local default_type = resolve_default_subagent_type()
  log:warn("[Task] Invalid or missing subagent_type '%s'; defaulting to '%s'", tostring(subagent_type), default_type)
  return default_type
end

---Validate and normalize a batch of tasks against the parent chat's effective allowlist.
---Performs atomic pre-flight checks so mixed parallel batches fail before spawning any child.
---@param tasks table[]|nil
---@param parent_chat table|nil
---@return table[]|nil normalized_tasks
---@return string|nil error_message
local function validate_and_normalize_tasks(tasks, parent_chat)
  if not tasks or #tasks == 0 then return nil, "No tasks provided to task tool" end

  local chat_config = require("hive.agents.chat_config")
  local parent_bufnr = parent_chat and parent_chat.bufnr or nil
  local allowed, is_restricted = chat_config.get_allowed_subagents(parent_bufnr, "task")

  if #allowed == 0 then
    return nil, "No task subagents are allowed for this chat/agent."
  end

  local lower_to_canonical = {}
  for _, name in ipairs(allowed) do
    lower_to_canonical[name:lower()] = name
  end

  local normalized = {}
  local rejected = {}
  local default_type = resolve_default_subagent_type(allowed)

  for i, task in ipairs(tasks) do
    local raw_type = task and task.subagent_type
    local trimmed = type(raw_type) == "string" and vim.trim(raw_type) or ""
    local lowered = trimmed:lower()

    local chosen
    if lowered == "" then
      chosen = default_type
    elseif lower_to_canonical[lowered] then
      chosen = lower_to_canonical[lowered]
    elseif is_restricted then
      table.insert(rejected, trimmed)
    else
      log:warn("[Task] Invalid subagent_type '%s'; defaulting to '%s'", tostring(raw_type), default_type)
      chosen = default_type
    end

    normalized[i] = vim.tbl_extend("force", {}, task or {}, {
      subagent_type = chosen,
    })
  end

  if #rejected > 0 then
    local allowed_str = #allowed > 0 and table.concat(allowed, ", ") or "(none)"
    return nil,
      fmt(
        "Subagent(s) not allowed for this chat/agent: %s. Allowed subagents: %s",
        table.concat(rejected, ", "),
        allowed_str
      )
  end

  return normalized, nil
end

---@param tasks table[]|nil
---@return table[]
normalize_tasks = function(tasks)
  local normalized = {}

  for i, task in ipairs(tasks or {}) do
    normalized[i] = vim.tbl_extend("force", {}, task or {}, {
      subagent_type = normalize_subagent_type(task and task.subagent_type),
    })
  end

  return normalized
end

-- ============================================================================
-- TaskBatch Methods - Status Display
-- ============================================================================

---Child lines only: one section line per child (no block header/footer).
---
---Called by the parent's status board (as the batch's provider section) and
---by build_status_text. A finished child renders from its completion
---snapshot first: the line stays stable (Done/Failed) until the whole batch
---finishes, even after its hierarchy session is removed (ChatClosed).
---Spawn failures (child_bufnr < 0) are skipped — they deliver their own
---error, no status line is needed for them.
---@param spinner_char string
---@return string[]
function TaskBatch:build_child_lines(spinner_char)
  local hierarchy = require("hive.agents.hierarchy")
  local utils = subagent.utils

  local lines = {}

  for i, child_bufnr in ipairs(self.child_bufnrs) do
    if child_bufnr and child_bufnr < 0 then goto continue end
    local session = child_bufnr and hierarchy.get_session(child_bufnr) or nil
    local task_def = self.tasks[i]
    local child_state = child_bufnr and self.child_states[child_bufnr] or nil
    local snapshot_status = child_state and child_state.final_status

    if snapshot_status then
      -- Snapshot branch: the child already completed; render the result
      -- regardless of whether the hierarchy session still exists (a
      -- ChatClosed on a finished child removes the session and would
      -- otherwise regress the line into the Starting... branch below).
      local icon = get_agent_icon(task_def.subagent_type)
      local display_name = utils.capitalize(task_def.subagent_type)
      local status_icon
      local status_text
      if snapshot_status == "success" then
        local duration_str = child_state.final_duration_ms and utils.format_duration(child_state.final_duration_ms)
          or "—"
        status_icon = utils.STATUS_ICONS.completed
        status_text = fmt("Done (%d tools, %s)", child_state.final_tools or 0, duration_str)
      elseif child_state.final_session_status == "cancelled" then
        status_icon = utils.STATUS_ICONS.cancelled
        status_text = "Cancelled"
      else
        status_icon = utils.STATUS_ICONS.failed
        status_text = "Failed"
      end
      table.insert(lines, fmt("  %s %s: %s", icon, display_name, task_def.description))
      table.insert(lines, fmt("    %s %s", status_icon, status_text))
    elseif session then
      local icon = get_agent_icon(session.agent_name)
      local display_name = utils.capitalize(session.agent_name)
      local summary = hierarchy.get_tool_summary(child_bufnr)
      local status_icon
      local status_text

      local in_grace = child_state and child_state.in_grace or false

      if in_grace then
        -- Interrupted (stop/API error) and waiting for a user resume within
        -- the grace window. The hierarchy status is still "running".
        local remain_s = math.max(0, math.ceil(((child_state.grace_deadline or 0) - vim.uv.hrtime()) / 1e9))
        status_icon = "⏸"
        status_text = fmt("Interrupted — resume within %ds", remain_s)
      elseif session.awaiting_approval then
        local tool_info = summary.completed > 0 and fmt(" | ToolCalls: %d", summary.completed) or ""
        local tool = session.awaiting_approval.tool
        status_icon = utils.STATUS_ICONS.approval or "⚠"
        if type(tool) == "string" and tool ~= "" then
          status_text = fmt("Approval required: `%s`%s", tool, tool_info)
        else
          status_text = "Approval required" .. tool_info
        end
      elseif session.status == "running" then
        local tool_info = summary.completed > 0 and fmt(" | ToolCalls: %d", summary.completed) or ""
        if summary.current then
          status_icon = spinner_char
          status_text = fmt("Running: `%s`%s", summary.current, tool_info)
        else
          status_icon = spinner_char
          status_text = summary.completed > 0 and fmt("Working... | ToolCalls: %d", summary.completed) or "Working..."
        end
      elseif session.status == "completed" then
        local duration = utils.format_duration(session.duration_ms)
        status_icon = utils.STATUS_ICONS.completed
        status_text = fmt("Done (%d tools, %s)", summary.total, duration)
      elseif session.status == "failed" then
        status_icon = utils.STATUS_ICONS.failed
        status_text = "Failed"
      elseif session.status == "cancelled" then
        status_icon = utils.STATUS_ICONS.cancelled
        status_text = "Cancelled"
      else
        status_icon = utils.STATUS_ICONS.pending
        status_text = "Pending"
      end

      table.insert(lines, fmt("  %s %s: %s", icon, display_name, task_def.description))
      table.insert(lines, fmt("    %s %s", status_icon, status_text))
    elseif task_def then
      local icon = get_agent_icon(task_def.subagent_type)
      table.insert(lines, fmt("  %s %s: %s", icon, utils.capitalize(task_def.subagent_type), task_def.description))
      table.insert(lines, fmt("    %s Starting...", spinner_char))
    end

    ::continue::
  end

  return lines
end

---Build status text for all tasks
---@param spinner_char string
---@return string
function TaskBatch:build_status_text(spinner_char)
  local utils = subagent.utils

  local elapsed_ms = utils.get_elapsed_ms(self.start_time)
  local elapsed_str = utils.format_duration(elapsed_ms)

  local task_count = #self.tasks
  local completed_count = task_count - self.pending
  local header = task_count > 1
      and fmt("─────── SubAgents (%d/%d) ───────", completed_count, task_count)
    or "─────── SubAgent ───────"

  local lines = { header }
  vim.list_extend(lines, self:build_child_lines(spinner_char))

  table.insert(lines, fmt("  %s Total: %s", utils.STATUS_ICONS.timer, elapsed_str))
  table.insert(lines, "  " .. utils.KEYMAP_HINTS)

  return table.concat(lines, "\n")
end

---Render status notification in parent chat buffer
function TaskBatch:render_status()
  -- No direct callers in production anymore: the parent's shared status
  -- board (one block per parent buffer) owns rendering. Kept as an
  -- immediate-render entry point for tests/debugging.
  status_board.render_now(self.parent_chat.bufnr)
end

-- ============================================================================
-- TaskBatch Methods - Timer Management
-- ============================================================================

---Register the batch section on the parent's shared status board.
---Idempotent: the board owns the single spinner timer per parent buffer
---(previously every batch ran its own timer + namespace, and two batches
---on one parent shared the same namespace name, so their ticks cleared
---each other's blocks — flicker).
function TaskBatch:start_timer()
  if self._board_registered then return end
  status_board.register(self.batch_id, self.parent_chat.bufnr, self._board_provider)
  self._board_registered = true
  self.timer = true -- marker: started
end

---Stop and cleanup batch timer (remove the section from the parent board)
function TaskBatch:stop_timer()
  if not self._board_registered then return end
  status_board.unregister(self.batch_id, self.parent_chat.bufnr)
  self._board_registered = false
  self.timer = nil
end

---Stop the max-session-duration timer for a specific child (no-op when
---disabled or already stopped).
---@param child_bufnr number
function TaskBatch:stop_child_max_timer(child_bufnr)
  local child_state = self.child_states and self.child_states[child_bufnr]
  if child_state then
    subagent.utils.safe_close_timer(child_state.max_timer)
    child_state.max_timer = nil
  end
end

---Stop all child max-session-duration timers
function TaskBatch:stop_all_child_max_timers()
  if not self.child_states then return end
  for child_bufnr, _ in pairs(self.child_states) do
    self:stop_child_max_timer(child_bufnr)
  end
end

---Start (or restart) the max-session-duration timer for a child.
---Measures ONE continuous working session, not idle time: tool activity
---does not reset it. No-op when child_max_duration_ms is 0/nil.
---@param child_bufnr number
---@param task_index number
function TaskBatch:start_child_max_timer(child_bufnr, task_index)
  local child_state = self.child_states[child_bufnr]
  if not child_state then return end

  self:stop_child_max_timer(child_bufnr)

  local cfg = require("hive.config").get().tools
  local max_ms = cfg and cfg.child_max_duration_ms or 0
  if not max_ms or max_ms <= 0 then return end

  local batch = self
  local task_def = self.tasks[task_index]

  child_state.max_timer = subagent.utils.create_timeout_timer({
    delay_ms = max_ms,
    on_timeout = function()
      if not _active_batches[batch.batch_id] then return end

      local state = batch.child_states[child_bufnr]
      -- completed: already done; in_grace: the grace window decides first.
      if not state or state.completed or state.in_grace then return end

      local hierarchy = require("hive.agents.hierarchy")
      local session = hierarchy.get_session(child_bufnr)
      if not session or session.status ~= "running" then return end

      local max_sec = math.floor(max_ms / 1000)
      log:warn(
        "[Task] Subagent '%s' exceeded the max duration for one working session (%ds) (tools used: %d)",
        task_def.subagent_type,
        max_sec,
        state.tool_count
      )

      hierarchy.set_status(child_bufnr, "failed")

      local child_chat = batch.child_chats[child_bufnr]
      if child_chat and child_chat.stop then pcall(child_chat.stop, child_chat) end

      local msg = fmt(
        "Subagent '%s' exceeded the max duration for one working session (%ds) and was stopped. Re-dispatch the task if the work is still needed.",
        task_def.subagent_type,
        max_sec
      )

      vim.defer_fn(function()
        if batch.results[task_index] then return end
        batch:on_task_complete(child_bufnr, task_index, "error", msg, state.tool_count)
      end, 500)
    end,
  })
end

-- ============================================================================
-- TaskBatch Methods - Interrupt Grace Window
-- ============================================================================

---Stop the grace timer for a specific child (no-op when not running).
---Also removes the user-activity re-arm autocmd group: this is the single
---point where the grace window is closed (from cancel_grace and
---on_task_complete), so its auxiliary state dies with it.
---@param child_bufnr number
function TaskBatch:stop_child_grace_timer(child_bufnr)
  local child_state = self.child_states and self.child_states[child_bufnr]
  if child_state and child_state.grace_timer then
    subagent.utils.safe_close_timer(child_state.grace_timer)
    child_state.grace_timer = nil
  end
  if child_state and child_state.rearm_aug then
    local aug = child_state.rearm_aug
    child_state.rearm_aug = nil
    child_state.rearm_cb = nil
    local ok = pcall(api.nvim_del_augroup_by_id, aug)
    -- This can run in a fast event context (grace expiry, from the uv
    -- timer callback), where nvim_del_augroup_by_id throws E5560: defer
    -- the deletion onto the event loop in that case.
    if not ok then pcall(vim.schedule, function()
      pcall(api.nvim_del_augroup_by_id, aug)
    end) end
  end
end

---Re-arm (extend) the grace window from now. Used by the initial arming
---(via the caller), by user-activity signals, and by a NEW API error that
---lands while the window runs. Returns true when the deadline was
---extended.
---@param child_bufnr number
---@param reason? string "initial" for the first arm (announced by
---enter_grace's "armed" line); "error" for a new API error (logged as such,
---not user activity); anything else/omitted logs the (user activity)
---re-arm.
---@return boolean extended
function TaskBatch:rearm_grace(child_bufnr, reason)
  local state = self.child_states and self.child_states[child_bufnr]
  if not state or not state.in_grace then return false end

  local tools_cfg = require("hive.config").get().tools
  local ms = tools_cfg and tools_cfg.interrupt_grace_ms or 0
  if not ms or ms <= 0 then return false end

  state.grace_deadline = vim.uv.hrtime() + ms * 1000000
  if state.grace_timer then
    state.grace_timer:stop()
    state.grace_timer:start(ms, 0, state.grace_timeout_cb)
  end
  state.last_rearm_at = vim.uv.hrtime()

  local task_def = self.tasks[state.task_index]
  -- The initial arm is announced by enter_grace's "grace window (Nms) armed"
  -- line; a new API error is logged as such (defect D4: it is NOT user
  -- activity); only a genuine user-activity re-arm logs the (user activity)
  -- message.
  if reason ~= "initial" then
    if reason == "error" then
      log:info(
        "[Task] child=%d Subagent '%s' grace window re-armed (new API error)",
        child_bufnr,
        task_def.subagent_type
      )
    else
      log:info(
        "[Task] child=%d Subagent '%s' grace window re-armed (user activity)",
        child_bufnr,
        task_def.subagent_type
      )
    end
  end
  return true
end

---Start the interrupt grace window for a stopped/errored child.
---While the window runs the batch does NOT mark the child failed: the user
---can resume the child chat (CodeCompanionChatSubmitted) and the work
---continues normally. If the window expires without a resume, the child is
---completed with an error telling the orchestrator to re-dispatch.
---@param child_bufnr number
---@param task_index number
---@return boolean covered (true when the interrupt is covered by a grace
---window — freshly armed or ALREADY OPEN; false only when grace is disabled or
---not applicable. Reading "already open" as "disabled" would make a repeated
---stop on a child that still sits in its window mark it failed instantly.)
function TaskBatch:enter_grace(child_bufnr, task_index)
  local state = self.child_states and self.child_states[child_bufnr]
  if not state or state.completed or not self._async_delivery then return false end
  if state.in_grace then return true end

  local cfg = require("hive.config").get().tools
  local grace_ms = cfg and cfg.interrupt_grace_ms or 0
  if not grace_ms or grace_ms <= 0 then return false end

  -- The max-duration timer must not fire while the grace window decides.
  self:stop_child_max_timer(child_bufnr)

  local task_def = self.tasks[task_index]
  state.in_grace = true

  local batch = self

  -- One expiry body, owned by the child state. The raw closure runs the
  -- bookkeeping and delivery; it is stored schedule-wrapped on the state
  -- (state.grace_timeout_cb) and every timer:start (initial arm + re-arm)
  -- reuses that one wrapped reference.
  --
  -- WHY wrapped: the grace timer's on_timeout fires in a uv timer callback,
  -- a fast event context on Neovim 0.12.6 where the delivery path's nvim_*
  -- buffer/autocmd calls throw E5560. schedule_wrap defers the body onto the
  -- event loop (a normal context). The one-tick delay is immaterial: the
  -- expiry is already ~grace_ms late by definition.
  local function raw_expiry()
    -- Stale guard (epoch pattern): if a re-arm (user activity) extended the
    -- deadline after this timer was scheduled, this is a stale callback.
    -- Leave the re-armed window untouched and drop — a PURE no-op (no state
    -- writes): the re-arm already owns the new deadline, and wiping it would
    -- kill the live re-armed window.
    --
    -- The deadline is compared against vim.uv.hrtime() with a small tolerance
    -- (GRACE_EXPIRY_STALE_TOLERANCE_NS): the timer fires off libuv's own loop
    -- clock, which can lag real hrtime by sub-millisecond amounts, so a
    -- legitimate expiry can see hrtime a hair BEHIND its own deadline. The
    -- tolerance absorbs that clock skew; a genuine re-arm moves the deadline
    -- a full grace_ms ahead (>> tolerance), so the stale callback is still
    -- caught.
    if
      not state.in_grace
      or not state.grace_deadline
      or state.grace_deadline > vim.uv.hrtime() + GRACE_EXPIRY_STALE_TOLERANCE_NS
    then
      return
    end

    state.grace_timer = nil
    if state.completed then return end
    state.in_grace = false
    state.grace_deadline = nil
    state.was_stopped = false

    log:warn(
      "[Task] child=%d Subagent '%s' grace expired without resume; marking failed",
      child_bufnr,
      task_def.subagent_type
    )
    pcall(require("hive.agents.hierarchy").set_status, child_bufnr, "failed")

    safe_notify(
      fmt(
        "Subagent '%s' grace expired without resume — marked failed. Re-dispatch if needed.",
        task_def.subagent_type
      ),
      vim.log.levels.WARN
    )

    batch:on_task_complete(
      child_bufnr,
      task_index,
      "error",
      fmt(
        "Subagent '%s' was interrupted (stopped or API error) and not resumed within %ds. Re-dispatch the task if needed.",
        task_def.subagent_type,
        math.floor(grace_ms / 1000)
      ),
      state.tool_count
    )

    -- The child is failed, but it may still finish its (interrupted)
    -- request in its own chat AFTER the batch has closed: catch that
    -- ChatDone and deliver the result late instead of losing it.
    --
    -- Deferred onto the event loop (this already runs in a normal context —
    -- see the schedule_wrap note above): arm_late_listener's
    -- nvim_create_augroup/nvim_create_autocmd are only allowed there, and
    -- the one-tick delay is immaterial (the child's ChatDone arrives much
    -- later, if at all).
    pcall(vim.schedule, function()
      pcall(batch.arm_late_listener, batch, child_bufnr, task_index)
    end)
  end

  -- One wrapped expiry closure, stored on the child state: the initial arm
  -- and every re-arm restart the SAME stored reference (state mutates in
  -- place, so it is always current), and tests can hold one reference.
  -- schedule_wrap so the body runs in a normal context, never in the uv
  -- timer callback (fast event context).
  state.grace_timeout_cb = vim.schedule_wrap(raw_expiry)
  state.grace_timer = vim.uv.new_timer()

  -- Initial arming is a re-arm from now: it sets the deadline, the timer
  -- and last_rearm_at (the typing debounce is measured from here). The
  -- "initial" reason keeps the (user activity) re-arm log line reserved for
  -- genuine user activity — this first arm announces itself as the
  -- "grace window (Nms) armed" line below.
  self:rearm_grace(child_bufnr, "initial")

  -- User-activity re-arm: only REAL user input extends the window while it
  -- runs — InsertEnter (the user entered insert mode in the child chat: a
  -- strong intent signal) re-arms immediately, InsertCharPre (the user
  -- typed a char) is debounced by tools.grace_rearm_debounce_ms. The LLM's
  -- own streaming writes are buffer changes, not user activity, and never
  -- re-arm (the TextChanged subscription is gone). stop_child_grace_timer
  -- removes the group when the window ends.
  if not state.rearm_aug then
    state.rearm_aug = api.nvim_create_augroup("HiveTaskGraceRearm:" .. child_bufnr, { clear = true })

    local function rearm_from_typing(_event)
      local cs = batch.child_states[child_bufnr]
      if not cs or not cs.in_grace then return end
      local tools_cfg = require("hive.config").get().tools
      local debounce_ms = tools_cfg and tools_cfg.grace_rearm_debounce_ms
      if not debounce_ms or debounce_ms < 0 then debounce_ms = 10000 end
      if debounce_ms > 0 and cs.last_rearm_at then
        local since = vim.uv.hrtime() - cs.last_rearm_at
        if since < debounce_ms * 1000000 then return end
      end
      batch:rearm_grace(child_bufnr)
    end

    state.rearm_cb = rearm_from_typing -- test hook (InsertCharPre path)
    for _, ev in ipairs({ "InsertEnter", "InsertCharPre" }) do
      api.nvim_create_autocmd(ev, {
        group = state.rearm_aug,
        buffer = child_bufnr,
        callback = function(_event)
          if ev == "InsertEnter" then
            batch:rearm_grace(child_bufnr)
          else
            rearm_from_typing(_event)
          end
        end,
      })
    end
  end

  log:info(
    "[Task] child=%d Subagent '%s' interrupted; grace window (%dms) armed",
    child_bufnr,
    task_def.subagent_type,
    grace_ms
  )

  safe_notify(
    fmt(
      "Subagent '%s' interrupted — resume it in its chat within %ds (grace window)",
      task_def.subagent_type,
      math.floor(grace_ms / 1000)
    ),
    vim.log.levels.WARN
  )

  return true
end

---Arm a one-shot listener for a child that was failed on grace expiry but
---may still finish its request in its own chat afterwards. The regular
---child listeners are already gone (on_task_complete ->
---cleanup_listeners), so a real completion would otherwise be invisible and
---the result lost. Catches the child's next CodeCompanionChatDone, delivers
---the result late, then removes itself.
---
---Works after self:cleanup(): the batch object is kept alive by the
---closure and the delivery queue does not check the active-batch registry.
---@param child_bufnr number
---@param task_index number
function TaskBatch:arm_late_listener(child_bufnr, task_index)
  local state = self.child_states and self.child_states[child_bufnr]
  if not state then return end
  if state.late_aug then
    pcall(api.nvim_del_augroup_by_id, state.late_aug)
    state.late_aug = nil
  end

  local batch = self
  local task_def = self.tasks[task_index]

  local function on_late_chat_done(_event)
    -- The buffer may already be gone (user closed the child's chat).
    if not api.nvim_buf_is_valid(child_bufnr) then
      if state.late_aug then pcall(api.nvim_del_augroup_by_id, state.late_aug) end
      state.late_aug = nil
      return
    end

    local ok, err = pcall(function()
      local cs = batch.child_states[child_bufnr]
      if not cs then return end

      if cs.completed and not cs.late_delivered then
        local extract_ok, result, tool_count = pcall(subagent.messages.extract_result_with_tools, {
          child_chat = batch.child_chats[child_bufnr],
          child_bufnr = child_bufnr,
        })
        if not extract_ok then
          result = "Subagent finished after grace expiry but result extraction failed"
          tool_count = cs.tool_count
        end

        require("hive.tools.subagent.delivery").request_delivery(
          batch.parent_chat,
          batch.batch_id,
          format_child_block({
            status = "success",
            data = result,
            agent = task_def.subagent_type,
            description = task_def.description,
            tool_count = tool_count,
          }) .. "\n(late — the child finished after the grace expiry)",
          false,
          { tag_prefix = "[task_result batch=%s agent=" .. task_def.subagent_type .. "]" }
        )

        cs.late_delivered = true
        log:info("[Task] Subagent '%s' finished after grace expiry; late result delivered", task_def.subagent_type)
      end
    end)
    if not ok then log:debug("[Task] late listener callback failed: %s", err) end

    -- One ChatDone = one attempt; resend/stop ChatDones are not of
    -- interest — the listener is one-shot.
    if state.late_aug then pcall(api.nvim_del_augroup_by_id, state.late_aug) end
    state.late_aug = nil
  end

  -- A FRESH augroup: self.child_augs[child_bufnr] was already removed by
  -- cleanup_listeners inside on_task_complete.
  local aug = api.nvim_create_augroup("HiveTaskLateDelivery:" .. child_bufnr, { clear = true })
  state.late_aug = aug

  -- Stored for tests; the autocmd invokes it too.
  state.late_cb = on_late_chat_done
  api.nvim_create_autocmd("User", {
    group = aug,
    pattern = "CodeCompanionChatDone",
    callback = function(event)
      if event.data and event.data.bufnr == child_bufnr then on_late_chat_done(event) end
    end,
  })
end

---Cancel the grace window: the user resumed the child chat.
---@param child_bufnr number
function TaskBatch:cancel_grace(child_bufnr)
  local state = self.child_states and self.child_states[child_bufnr]
  if not state or not state.in_grace then return end

  self:stop_child_grace_timer(child_bufnr)
  state.in_grace = false
  state.grace_deadline = nil
  state.was_stopped = false

  -- The child works again: a fresh full session budget.
  self:start_child_max_timer(child_bufnr, state.task_index)
end

-- ============================================================================
-- TaskBatch Methods - Task Completion
-- ============================================================================

---Handle completion of a single task in the batch
---@param child_bufnr number
---@param task_index number
---@param status string "success" or "error"
---@param data string Result or error message
---@param tool_count? number Number of tools used
function TaskBatch:on_task_complete(child_bufnr, task_index, status, data, tool_count)
  local task_def = self.tasks[task_index]

  self:stop_child_max_timer(child_bufnr)
  self:stop_child_grace_timer(child_bufnr)

  local child_state = self.child_states[child_bufnr]
  if child_state then
    child_state.completed = true
    child_state.in_grace = false
    child_state.grace_deadline = nil
    child_state.was_stopped = false
    -- Detach the on_completed capture so the child chat does not retain this
    -- batch's state after the child completes.
    if child_state._on_completed_registered then
      local cchat = self.child_chats[child_bufnr]
      if cchat and type(cchat.remove_callback) == "function" then
        pcall(cchat.remove_callback, cchat, "on_completed", child_state._on_completed_capture)
      end
      child_state._on_completed_capture = nil
      child_state._on_completed_registered = false
    end
  end
  local tools_used = tool_count or (child_state and child_state.tool_count) or 0

  -- Snapshot the result: the child's status line stays stable (Done/Failed/
  -- Cancelled) even if its hierarchy session is removed (ChatClosed ->
  -- hierarchy.remove), instead of falling back to a false "Starting..." line.
  if child_state and child_bufnr and child_bufnr > 0 then
    child_state.final_status = status
    child_state.final_tools = tools_used
    local hierarchy = require("hive.agents.hierarchy")
    local session = hierarchy.get_session(child_bufnr)
    if session then
      -- Keep the user-visible terminal status ("cancelled" is distinct from
      -- a failure; delivery still uses the two-valued `status`).
      if session.status then child_state.final_session_status = session.status end
      if session.duration_ms then child_state.final_duration_ms = session.duration_ms end
    end
  end

  self.results[task_index] = {
    status = status,
    data = data,
    agent = task_def.subagent_type,
    description = task_def.description,
    tool_count = tools_used,
  }

  self.pending = self.pending - 1

  log:debug("[Task] Task %d completed: %s (%d pending, %d tools)", task_index, status, self.pending, tools_used)

  -- Cleanup listeners for this child
  subagent.lifecycle.cleanup_listeners(self.child_augs[child_bufnr])

  if self.pending <= 0 then
    self:stop_timer()
    self:stop_all_child_max_timers()

    -- The board section is removed by stop_timer (unregister above); no
    -- delayed namespace clearing needed — the board owns its lifecycle.

    if self._async_delivery then
      -- Non-blocking mode: the orchestrator was already released at dispatch.
      -- Each child was delivered as its own message on the parent's next idle
      -- point; this last one closes the batch.
      local result = self.results[task_index]
      local success_count = 0
      for _, r in ipairs(self.results) do
        if r.status == "success" then success_count = success_count + 1 end
      end
      local text = format_child_block(result)
        .. fmt(
          "\n\n(Batch complete: %d succeeded, %d failed — no further results for batch %s will arrive)",
          success_count,
          #self.results - success_count,
          self.batch_id
        )
      local ok, err = pcall(
        require("hive.tools.subagent.delivery").request_delivery,
        self.parent_chat,
        self.batch_id,
        text,
        status ~= "success",
        { tag_prefix = "[task_result batch=%s agent=" .. result.agent .. "]" }
      )
      if not ok then
        log:error("[Task] child=%d batch=%s batch-close delivery failed: %s", child_bufnr, self.batch_id, err)
      end
      self:cleanup()
    else
      -- Blocking mode: deliver the consolidated result to the callback.
      local total_elapsed = subagent.utils.get_elapsed_ms(self.start_time)
      local total_duration = subagent.utils.format_duration(total_elapsed)

      local success_count = 0
      local error_count = 0
      local total_tools = 0
      local result_parts = {}

      for _, result in ipairs(self.results) do
        if result.status == "success" then
          success_count = success_count + 1
        else
          error_count = error_count + 1
        end
        total_tools = total_tools + (result.tool_count or 0)
        table.insert(result_parts, format_child_block(result))
      end

      local consolidated_result = table.concat(result_parts, "\n\n")
      consolidated_result = consolidated_result
        .. fmt(
          "\n\n(Batch completed: %d succeeded, %d failed, %d total tools, total time: %s)",
          success_count,
          error_count,
          total_tools,
          total_duration
        )

      self:cleanup()
      self.callback({
        status = error_count > 0 and "error" or "success",
        data = consolidated_result,
      })
    end
  elseif self._async_delivery then
    -- Non-blocking mode, other children still pending: deliver THIS child's
    -- result as its own message (a fast agent no longer waits for the slow
    -- one). The batch-complete line is appended by the last child only.
    local result = self.results[task_index]
    local ok, err = pcall(
      require("hive.tools.subagent.delivery").request_delivery,
      self.parent_chat,
      self.batch_id,
      format_child_block(result),
      status ~= "success",
      { tag_prefix = "[task_result batch=%s agent=" .. result.agent .. "]" }
    )
    if not ok then log:error("[Task] child=%d batch=%s delivery failed: %s", child_bufnr, self.batch_id, err) end
  end
end

-- ============================================================================
-- TaskBatch Methods - Child Listeners
-- ============================================================================

---Setup event listeners for a child in the batch
---@param child_bufnr number
---@param child_chat table
---@param task_index number
function TaskBatch:setup_child_listeners(child_bufnr, child_chat, task_index)
  local hierarchy = require("hive.agents.hierarchy")
  local task_def = self.tasks[task_index]

  local tool_call_counter = 0
  local batch = self

  self.child_states[child_bufnr] = {
    last_tool_activity = vim.uv.hrtime(),
    tool_count = 0,
    max_timer = nil,
    completed = false,
    task_index = task_index,
    in_grace = false,
    grace_deadline = nil,
    grace_timer = nil,
    grace_timeout_cb = nil,
    last_rearm_at = nil,
    rearm_aug = nil,
    rearm_cb = nil,
    late_aug = nil,
    late_cb = nil,
    late_delivered = false,
    was_stopped = false,
    -- Pre-reset completion status captured from the core's on_completed
    -- callback. The core's Chat:finish() resets chat.status to "" BEFORE
    -- firing ChatDone, so on_done cannot read chat.status == "error" directly.
    last_completed = nil,
    _on_completed_capture = nil,
    _on_completed_registered = false,
  }

  -- Capture the pre-reset status/error from on_completed (dispatched just
  -- before ChatDone). This is the reliable API/network-error signal. Guarded:
  -- only real Chat objects expose add_callback.
  do
    local child_state = self.child_states[child_bufnr]
    local function on_completed_capture(_chat, payload)
      child_state.last_completed = payload and { status = payload.status, error = payload.error } or nil
    end
    child_state._on_completed_capture = on_completed_capture
    if type(child_chat.add_callback) == "function" then
      child_chat:add_callback("on_completed", on_completed_capture)
      child_state._on_completed_registered = true
    end
  end

  -- The session clock starts at spawn; it is only restarted on a resume
  -- out of the grace window (never by tool activity).
  self:start_child_max_timer(child_bufnr, task_index)

  local aug = subagent.lifecycle.setup_listeners({
    child_bufnr = child_bufnr,
    group_name = "codecompanion_task_child_" .. child_bufnr,
    callbacks = {
      on_tool_started = function(event, tool_name)
        tool_call_counter = tool_call_counter + 1
        local tool_id = fmt("tool_%d", tool_call_counter)
        hierarchy.tool_started(child_bufnr, tool_id, tool_name)

        local child_state = batch.child_states[child_bufnr]
        if child_state then
          child_state.tool_count = child_state.tool_count + 1
          child_state.last_tool_activity = vim.uv.hrtime()
        end

        subagent.utils.fire("SubagentProgress", {
          parent_bufnr = batch.parent_chat.bufnr,
          child_bufnr = child_bufnr,
          agent_name = task_def.subagent_type,
          agent_type = "task",
          tool_name = tool_name,
          tool_count = child_state and child_state.tool_count or tool_call_counter,
        })
      end,

      on_tool_finished = function(event, tool_name)
        local tool_id = fmt("tool_%d", tool_call_counter)
        hierarchy.tool_finished(child_bufnr, tool_id, true, tool_name)
        local child_state = batch.child_states[child_bufnr]
        if child_state then child_state.last_tool_activity = vim.uv.hrtime() end
      end,

      on_done = function()
        local child_state = batch.child_states[child_bufnr]
        if child_state and child_state.completed then return end

        -- The resume already went out (a new request is in flight) but a
        -- ChatDone from the interrupted request still arrived: drop it.
        if child_chat.current_request ~= nil then
          batch:cancel_grace(child_bufnr)
          return
        end

        -- Grace window running: distinguish the three kinds of ChatDone.
        -- status is read from the on_completed capture (the core resets
        -- chat.status to "" before firing ChatDone).
        local completed = child_state and child_state.last_completed
        local completed_status = completed and completed.status

        if child_state and child_state.in_grace then
          if completed_status == "success" then
            -- A GENUINE completion while the window runs (e.g. the user's
            -- resumed request finished): the result must not be lost.
            -- Cancel the grace and fall through to normal completion below.
            log:info(
              "[Task] child=%d Subagent '%s' finished with a result during the grace window; delivering",
              child_bufnr,
              task_def.subagent_type
            )
            batch:cancel_grace(child_bufnr)
          elseif completed_status == "error" then
            -- A new API error: the window is re-armed (repeatable grace).
            local extended = batch:rearm_grace(child_bufnr, "error")
            if not extended then
              -- Grace was disabled meanwhile (interrupt_grace_ms <= 0): fail immediately.
              hierarchy.set_status(child_bufnr, "failed")
            end
            child_state.was_stopped = true
            return
          else
            -- "cancelling" (the scheduled ChatDone(stopped) after the user
            -- stop) or nil (no capture): absorb — the grace timer decides.
            if completed_status == "cancelling" then
              log:debug("[Task] child=%d stale ChatDone(stopped) absorbed (grace running)", child_bufnr)
            end
            return
          end
        end

        local ok, err = pcall(function()
          -- chat.status is already "" here: the core's Chat:finish() resets it
          -- before firing ChatDone. Use the pre-reset status captured in
          -- on_completed; fall back to chat.status for chats without that hook.
          local completed = child_state and child_state.last_completed
          local chat_errored = (completed and completed.status == "error") or child_chat.status == "error"

          -- API/network error in async mode: give the child a grace window
          -- for a user resume before marking it failed.
          if chat_errored then
            local started = batch:enter_grace(child_bufnr, task_index)
            if started then
              child_state.was_stopped = true
              return
            end
            hierarchy.set_status(child_bufnr, "failed")
          else
            hierarchy.set_status(child_bufnr, "completed")
          end

          local extract_ok, result, tool_count = pcall(function()
            return subagent.messages.extract_result_with_tools({
              child_chat = child_chat,
              child_bufnr = child_bufnr,
            })
          end)

          if not extract_ok then
            log:debug("[Task] on_done extraction failed: %s", result)
            result = chat_errored and "Subagent failed (API error) and result extraction also failed"
              or "Subagent completed but result extraction failed"
            tool_count = child_state and child_state.tool_count or 0
          end

          local final_status = chat_errored and "error" or "success"

          -- Detect suspiciously fast completion: likely a misconfigured provider/model
          local child_elapsed_ms = subagent.utils.get_elapsed_ms(child_state.last_tool_activity)
          local tools_used = tool_count or (child_state and child_state.tool_count) or 0
          local models = require("hive.tools.subagent.models")
          local is_suspicious, suspicious_msg = models.detect_suspicious_fast_completion({
            elapsed_ms = child_elapsed_ms,
            tool_count = tools_used,
            threshold_ms = SUSPICIOUS_FAST_MS,
            subagent_type = task_def.subagent_type,
            context = "task",
          })

          if final_status == "success" and is_suspicious then
            final_status = "error"
            result = suspicious_msg
          end

          hierarchy.set_status(child_bufnr, chat_errored and "failed" or "completed", result)

          local elapsed_ms = subagent.utils.get_elapsed_ms(batch.start_time)
          subagent.utils.fire("SubagentCompleted", {
            parent_bufnr = batch.parent_chat.bufnr,
            child_bufnr = child_bufnr,
            agent_name = task_def.subagent_type,
            agent_type = "task",
            status = final_status,
            duration_ms = elapsed_ms,
            tool_count = tool_count,
          })

          -- The child reached the end of its (resumed) run: the interrupt
          -- bookkeeping for it is closed; a future stop arms a fresh grace.
          if child_state then child_state.was_stopped = false end

          batch:on_task_complete(child_bufnr, task_index, final_status, result, tool_count)
        end)

        if not ok then
          log:debug("[Task] on_done failed: %s", err)
          pcall(hierarchy.set_status, child_bufnr, "failed")
          batch:on_task_complete(
            child_bufnr,
            task_index,
            "error",
            fmt("Subagent '%s' completed but internal error occurred: %s", task_def.subagent_type, tostring(err)),
            child_state and child_state.tool_count or 0
          )
        end
      end,

      on_stopped = function()
        local child_state = batch.child_states[child_bufnr]
        if child_state and child_state.completed then return end

        -- Async mode: the user may resume the child within the grace window.
        local started = batch:enter_grace(child_bufnr, task_index)
        if started then
          child_state.was_stopped = true
          return
        end

        local ok, err = pcall(function()
          hierarchy.set_status(child_bufnr, "failed")

          local tool_count = child_state and child_state.tool_count or 0
          local elapsed_ms = subagent.utils.get_elapsed_ms(batch.start_time)
          subagent.utils.fire("SubagentCompleted", {
            parent_bufnr = batch.parent_chat.bufnr,
            child_bufnr = child_bufnr,
            agent_name = task_def.subagent_type,
            agent_type = "task",
            status = "stopped",
            duration_ms = elapsed_ms,
            tool_count = tool_count,
          })

          batch:on_task_complete(
            child_bufnr,
            task_index,
            "error",
            fmt("Subagent '%s' was stopped before completion", task_def.subagent_type),
            tool_count
          )
        end)

        if not ok then
          log:debug("[Task] on_stopped failed: %s", err)
          pcall(hierarchy.set_status, child_bufnr, "failed")
          batch:on_task_complete(
            child_bufnr,
            task_index,
            "error",
            fmt("Subagent '%s' stopped with internal error: %s", task_def.subagent_type, tostring(err)),
            child_state and child_state.tool_count or 0
          )
        end
      end,

      on_resumed = function()
        local child_state = batch.child_states[child_bufnr]
        if not child_state or child_state.completed then return end
        -- Note: ChatSubmitted also fires on the initial spawn submit, where
        -- in_grace is false and cancel_grace is a no-op.
        batch:cancel_grace(child_bufnr)
        log:info("[Task] child=%d Subagent '%s' resumed (ChatSubmitted)", child_bufnr, task_def.subagent_type)
      end,

      -- The reliable "the child is working again" signal. ChatSubmitted (the
      -- resume signal above) is intent-only: it is skipped by Chat:submit's
      -- early returns (already-in-progress, context compaction) and does not
      -- necessarily arrive on the agent loop's auto-continuation
      -- (after_tools -> submit({auto_submit=true})). RequestStarted is emitted
      -- from the HTTP layer for ANY real request of this child buffer
      -- (codecompanion/http.lua), so it closes the window on every path where
      -- the child has genuinely resumed — otherwise the grace timer keeps
      -- ticking and the working child gets marked failed at expiry (T-12).
      on_request_started = function()
        local child_state = batch.child_states[child_bufnr]
        if not child_state or not child_state.in_grace then return end
        batch:cancel_grace(child_bufnr)
        log:info(
          "[Task] child=%d Subagent '%s' resumed (RequestStarted — request in flight)",
          child_bufnr,
          task_def.subagent_type
        )
      end,

      on_closed = function()
        local child_state = batch.child_states[child_bufnr]
        if child_state and child_state.completed then return end

        local ok, err = pcall(function()
          local current_session = hierarchy.get_session(child_bufnr)
          if current_session and current_session.status == "running" then
            hierarchy.set_status(child_bufnr, "cancelled")

            local tool_count = child_state and child_state.tool_count or 0
            local elapsed_ms = subagent.utils.get_elapsed_ms(batch.start_time)
            subagent.utils.fire("SubagentCompleted", {
              parent_bufnr = batch.parent_chat.bufnr,
              child_bufnr = child_bufnr,
              agent_name = task_def.subagent_type,
              agent_type = "task",
              status = "cancelled",
              duration_ms = elapsed_ms,
              tool_count = tool_count,
            })

            batch:on_task_complete(
              child_bufnr,
              task_index,
              "error",
              fmt("Subagent '%s' was closed unexpectedly", task_def.subagent_type),
              tool_count
            )
          else
            batch:on_task_complete(
              child_bufnr,
              task_index,
              "error",
              fmt(
                "Subagent '%s' was closed (status: %s)",
                task_def.subagent_type,
                current_session and current_session.status or "unknown"
              ),
              child_state and child_state.tool_count or 0
            )
          end
        end)

        if not ok then
          log:debug("[Task] on_closed failed: %s", err)
          pcall(hierarchy.set_status, child_bufnr, "cancelled")
          batch:on_task_complete(
            child_bufnr,
            task_index,
            "error",
            fmt("Subagent '%s' closed with internal error: %s", task_def.subagent_type, tostring(err)),
            child_state and child_state.tool_count or 0
          )
        end
      end,
    },
  })

  self.child_augs[child_bufnr] = aug
end

-- ============================================================================
-- TaskBatch Methods - Subagent Spawning
-- ============================================================================

---Spawn a single subagent for the batch
---@param task_def table Task definition
---@param task_index number
---@return number|nil child_bufnr
function TaskBatch:spawn_subagent(task_def, task_index)
  local registry = require("hive.agents.registry")

  local agent_name = task_def.subagent_type
  local agent = registry.get(agent_name)

  if not agent then
    log:error("[Task] Unknown subagent: %s", agent_name)
    self:on_task_complete(-1, task_index, "error", fmt("Unknown subagent: %s", agent_name), 0)
    return nil
  end

  if agent.type ~= "subagent" then
    log:error("[Task] %s is not a subagent", agent_name)
    self:on_task_complete(-1, task_index, "error", fmt("'%s' is not a subagent", agent_name), 0)
    return nil
  end

  local child_chat, child_bufnr = subagent.lifecycle.spawn_child({
    parent_chat = self.parent_chat,
    agent_name = agent_name,
    prompt = task_def.prompt,
    description = task_def.description,
    hidden = true,
    silent = true,
    model_type = "small",
  })

  if not child_chat or not child_bufnr then
    self:on_task_complete(-1, task_index, "error", fmt("Failed to spawn subagent '%s'", agent_name), 0)
    return nil
  end

  self.child_chats[child_bufnr] = child_chat
  self:setup_child_listeners(child_bufnr, child_chat, task_index)

  subagent.utils.fire("SubagentStarted", {
    parent_bufnr = self.parent_chat.bufnr,
    child_bufnr = child_bufnr,
    agent_name = agent_name,
    agent_type = "task",
    description = task_def.description,
    task_index = task_index,
    total_tasks = #self.tasks,
  })

  return child_bufnr
end

---Execute all tasks in the batch
function TaskBatch:execute()
  log:debug("[Task] Starting execution with %d task(s)", #self.tasks)

  self:start_timer()

  local spawned = 0
  for i, task_def in ipairs(self.tasks) do
    local child_bufnr = self:spawn_subagent(task_def, i)
    if child_bufnr then
      self.child_bufnrs[i] = child_bufnr
      spawned = spawned + 1
    else
      self.child_bufnrs[i] = -1
    end
  end

  if self._async_delivery then
    -- Non-blocking dispatch: release the tool orchestrator immediately.
    -- self.callback (the captured output_cb) is called exactly once here;
    -- the real (consolidated) result is delivered later via the delivery
    -- queue, from on_task_complete, on the parent's next idle point.
    --
    -- Note the zero-spawned edge: when every spawn fails, spawn_subagent has
    -- already called on_task_complete synchronously (above), and the final
    -- "pending <= 0" block delivered the consolidated spawn-failure error
    -- through the same async path. We must NOT deliver again here (that would
    -- double-deliver) — but we still must send the dispatch marker so the
    -- orchestrator is released and the chat does not hang.
    self.callback({
      status = "success",
      data = fmt(
        "%d subagent(s) started in the background (batch=%s). Their results will be delivered as [task_result batch=%s] messages when this chat is idle.",
        spawned,
        self.batch_id,
        self.batch_id
      ),
    })
  end
end

-- ============================================================================
-- Public API
-- ============================================================================

---Execute task(s) - supports single task or parallel batch
---@param args { tasks: table[] } Array of task definitions
---@param parent_chat table
---@param callback function Called when all tasks complete
---@param async_delivery? boolean Release the orchestrator at dispatch and deliver the result when the parent is idle
local function execute_tasks(args, parent_chat, callback, async_delivery)
  local tasks, err = validate_and_normalize_tasks(args.tasks, parent_chat)

  if not tasks then
    callback({
      status = "error",
      data = err or "No tasks provided to task tool",
    })
    return
  end

  args.tasks = tasks

  local batch = TaskBatch.new({
    tasks = tasks,
    normalized = true,
    parent_chat = parent_chat,
    callback = callback,
    async_delivery = async_delivery,
  })

  batch:execute()
end

-- ============================================================================
-- Tool Definition
-- ============================================================================

---Build the task tool description, embedding a live roster of available
---subagents (built-in plus markdown-defined) filtered to `allowed_names` when given.
---@param allowed_names? string[]
---@return string
local function build_task_description(allowed_names)
  if allowed_names ~= nil and #allowed_names == 0 then
    return "No task subagents are currently enabled for this chat/agent. Do not call this tool."
  end

  local registry = require("hive.agents.registry")
  local roster = registry.subagent_roster({ advisor = false, swarm = false, team = false, builder = false }, allowed_names)

  local lines = {
    "Delegate one or more tasks to specialized subagents. Each subagent runs in its own context with focused tools and returns results when complete.",
    "",
    "SINGLE TASK: Provide one task in the tasks array for sequential execution.",
    "PARALLEL TASKS: Provide multiple tasks to run them ALL SIMULTANEOUSLY for faster results.",
    "",
    "Use subagents for:",
    "- Exploring/researching code: Fast codebase exploration with read-only tools",
    "- Running analyses: Code analysis, diagnostics, and finding issues",
    "- General research tasks: Multi-step research that may need command execution",
    "",
    "Available subagents:",
    roster,
    "",
    "When to use subagents:",
    "- Complex exploration that needs focused context",
    "- PARALLEL research tasks - spawn multiple subagents at once for speed",
    "- Isolated analysis that shouldn't clutter main conversation",
    "- Tasks that benefit from specialized tool sets",
    "",
    "Example parallel call:",
    "{",
    '  "tasks": [',
    '    {"subagent_type": "explorer", "description": "Find auth files", "prompt": "Search for authentication..."},',
    '    {"subagent_type": "analyzer", "description": "Check API errors", "prompt": "Analyze the API routes..."}',
    "  ]",
    "}",
    "",
    "The parent waits for ALL subagents to complete and receives consolidated results.",
    "The user can navigate to subagent chats with keymap to see detailed output.",
  }

  return table.concat(lines, "\n")
end

---Build a fresh, independent JSON schema for the task tool.
---When `allowed_names` is empty, omits `enum` (never emits invalid `enum = {}`).
---@param allowed_names? string[]
---@return table
local function build_task_schema(allowed_names)
  local registry = require("hive.agents.registry")
  local names = allowed_names ~= nil and vim.deepcopy(allowed_names) or registry.get_task_subagent_names()

  local subagent_prop = {
    type = "string",
    description = #names > 0
        and "Which subagent to use - see the full roster in the tool description."
      or "No task subagents are currently enabled for this chat/agent.",
  }

  if #names > 0 then
    subagent_prop.enum = names
    subagent_prop.default = resolve_default_subagent_type(names)
  end

  return {
    type = "function",
    ["function"] = {
      name = "task",
      description = build_task_description(allowed_names),
      parameters = {
        type = "object",
        properties = {
          tasks = {
            type = "array",
            description = "Array of tasks to execute. Single task for sequential, multiple for parallel execution.",
            items = {
              type = "object",
              properties = {
                subagent_type = subagent_prop,
                description = {
                  type = "string",
                  description = "Brief description of what this task should accomplish (shown to user)",
                },
                prompt = {
                  type = "string",
                  description = "Detailed instructions for the subagent. Be specific about what to search for, analyze, or research.",
                },
              },
              required = { "subagent_type", "description", "prompt" },
              additionalProperties = false,
            },
          },
        },
        required = { "tasks" },
        additionalProperties = false,
      },
    },
  }
end

---@class CodeCompanion.Tool.Task
return {
  name = "task",
  build_schema = build_task_schema,
  -- Test hook: resolve the configured default subagent type at call time.
  _resolve_default = resolve_default_subagent_type,
  -- Test hook: enumerate all active batches (no parent filter), sorted by
  -- batch_id. Lets tests recover the TaskBatch that owns a spawned child.
  _all_active = function()
    local all = {}
    for _, b in pairs(_active_batches) do
      table.insert(all, b)
    end
    table.sort(all, function(a, b)
      return a.batch_id < b.batch_id
    end)
    return all
  end,
  cmds = {
    ---Execute the task tool (async pattern - does not return immediately)
    ---@param tools table
    ---@param args table
    ---@param opts table
    compat.cmds(function(tools, args, opts)
      local output_handler = opts.output_cb
      if not tools or not tools.chat then
        log:error("[Task] No chat context available")
        return {
          status = "error",
          data = "No chat context available",
        }
      end

      log:debug("[Task] cmds called with %d task(s)", args.tasks and #args.tasks or 0)

      local hive_config = require("hive.config")
      local async_delivery = (hive_config.get().tools and hive_config.get().tools.async_delivery) == true

      execute_tasks(args, tools.chat, output_handler, async_delivery)

      return nil
    end),
  },
  schema = build_task_schema(nil),
  handlers = {
    on_exit = compat.handler_on_exit(function(_self, _meta)
      log:trace("[Task Tool] on_exit handler executed")
    end),
  },
  output = {
    cmd_string = compat.output_cmd_string(function(self, _meta)
      local tasks = normalize_tasks(self.args.tasks)
      if #tasks == 1 then
        return fmt("Spawn %s subagent: %s", subagent.utils.capitalize(tasks[1].subagent_type), tasks[1].description)
      end
      return fmt("Spawn %d subagents in parallel", #tasks)
    end),

    prompt = compat.output_prompt(function(self, _meta)
      local tasks = normalize_tasks(self.args.tasks)
      local count = #tasks
      if count == 0 then return "Run task tool?" end

      local descriptions = {}
      for i, task in ipairs(tasks) do
        if i <= 3 then
          local icon = get_agent_icon(task.subagent_type)
          table.insert(
            descriptions,
            fmt("%s %s: %s", icon, subagent.utils.capitalize(task.subagent_type), task.description)
          )
        end
      end

      if count > 3 then table.insert(descriptions, fmt("... and %d more", count - 3)) end

      local header = count == 1 and "Spawn subagent?" or fmt("Spawn %d subagents in parallel?", count)
      return header .. "\n\n" .. table.concat(descriptions, "\n")
    end),

    success = compat.output_success(function(self, stdout, meta)
      local chat = meta.tools.chat
      local output = vim.iter(stdout):flatten():join("\n")

      local tasks = normalize_tasks(self.args.tasks)
      local task_count = #tasks

      local success_match = output:match("(%d+) succeeded")
      local failed_match = output:match("(%d+) failed")
      local duration_match = output:match("total time: ([^)]+)")
      local total_tools_match = output:match("(%d+) total tools")

      local user_lines = {}

      if task_count == 1 then
        local task = tasks[1]
        local icon = get_agent_icon(task.subagent_type)
        local tools_match = output:match('tools="(%d+)"')

        table.insert(
          user_lines,
          fmt("───── **%s %s Complete** ─────", icon, subagent.utils.capitalize(task.subagent_type))
        )
        table.insert(user_lines, fmt("  **%s Task:** %s", ICONS.task, task.description))
        if tools_match then
          table.insert(user_lines, fmt("  **%s ToolCalls:** %s", subagent.utils.STATUS_ICONS.tools, tools_match))
        end
        if duration_match then
          table.insert(user_lines, fmt("  **%s Duration:** %s", subagent.utils.STATUS_ICONS.timer, duration_match))
        end
        table.insert(
          user_lines,
          "─────────────────────────────────────"
        )
      else
        local agent_tool_counts = {}
        for agent, task_desc, tools_count in
          output:gmatch('<subagent_result agent="([^"]+)" task="([^"]+)" status="[^"]*" tools="(%d+)"')
        do
          agent_tool_counts[task_desc] = { agent = agent, tools = tonumber(tools_count) }
        end

        table.insert(
          user_lines,
          fmt("═══════ **SubAgents Complete (%d)** ═══════", task_count)
        )
        for _, task in ipairs(tasks) do
          local icon = get_agent_icon(task.subagent_type)
          local tool_info = ""
          local agent_data = agent_tool_counts[task.description]
          if agent_data then tool_info = fmt(" (%d ToolCalls)", agent_data.tools) end
          table.insert(
            user_lines,
            fmt("  **%s %s:** %s%s", icon, subagent.utils.capitalize(task.subagent_type), task.description, tool_info)
          )
        end
        if success_match then
          table.insert(user_lines, fmt("  **%s Succeeded:** %s", subagent.utils.STATUS_ICONS.completed, success_match))
        end
        if failed_match and failed_match ~= "0" then
          table.insert(user_lines, fmt("  **%s Failed:** %s", subagent.utils.STATUS_ICONS.failed, failed_match))
        end
        if total_tools_match then
          table.insert(
            user_lines,
            fmt("  **%s Total toolCalls:** %s", subagent.utils.STATUS_ICONS.tools, total_tools_match)
          )
        end
        if duration_match then
          table.insert(user_lines, fmt("  **%s Duration:** %s", subagent.utils.STATUS_ICONS.timer, duration_match))
        end
        table.insert(
          user_lines,
          "══════════════════════════════════════════"
        )
      end

      local user_output = table.concat(user_lines, "\n")

      chat:add_tool_output(self, { content = output, display = user_output })
    end),

    error = compat.output_error(function(self, stderr, meta)
      local chat = meta.tools.chat
      local output = vim.iter(stderr):flatten():join("\n")

      local tasks = normalize_tasks(self.args.tasks)
      local task_count = #tasks

      local failed_match = output:match("(%d+) failed")
      local duration_match = output:match("total time: ([^)]+)")
      local total_tools_match = output:match("(%d+) total tools")

      local user_lines = {}

      if task_count == 1 then
        local task = tasks[1]
        local icon = get_agent_icon(task.subagent_type)
        local tools_match = output:match('tools="(%d+)"')

        table.insert(
          user_lines,
          fmt("───── **%s %s** Failed ─────", icon, subagent.utils.capitalize(task.subagent_type))
        )
        table.insert(user_lines, fmt("  **%s Task:** %s", ICONS.task, task.description))
        if tools_match then
          table.insert(user_lines, fmt("  **%s ToolCalls:** %s", subagent.utils.STATUS_ICONS.tools, tools_match))
        end
        if duration_match then
          table.insert(user_lines, fmt("  **%s Duration:** %s", subagent.utils.STATUS_ICONS.timer, duration_match))
        end
        table.insert(user_lines, fmt("  **%s Status:** Failed", subagent.utils.STATUS_ICONS.failed))
        table.insert(
          user_lines,
          "─────────────────────────────────────"
        )
      else
        table.insert(
          user_lines,
          fmt("═══════ **SubAgents Failed (%d)** ═══════", task_count)
        )
        for _, task in ipairs(tasks) do
          local icon = get_agent_icon(task.subagent_type)
          table.insert(
            user_lines,
            fmt("  **%s %s:** %s", icon, subagent.utils.capitalize(task.subagent_type), task.description)
          )
        end
        if failed_match then
          table.insert(user_lines, fmt("  **%s Failed:** %s", subagent.utils.STATUS_ICONS.failed, failed_match))
        end
        if total_tools_match then
          table.insert(
            user_lines,
            fmt("  **%s Total ToolCalls:** %s", subagent.utils.STATUS_ICONS.tools, total_tools_match)
          )
        end
        if duration_match then
          table.insert(user_lines, fmt("  **%s Duration:** %s", subagent.utils.STATUS_ICONS.timer, duration_match))
        end
        table.insert(
          user_lines,
          "══════════════════════════════════════════"
        )
      end

      local user_output = table.concat(user_lines, "\n")

      chat:add_tool_output(self, { content = output, display = user_output })
    end),
  },
}
