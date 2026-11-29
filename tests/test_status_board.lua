-- Tests for T-06: unified per-parent SubAgents status board.
--
-- The board merges all task batches and consultations of one parent chat
-- into a SINGLE block: one namespace, one spinner timer, one render per
-- tick, one merged "SubAgents (done/total)" header, one Total footer,
-- one KEYMAP_HINTS line. New batches/consults add a section.
--
-- The core cases run in a child neovim against the REAL runtime
-- (status_board.lua does not require codecompanion): a real parent buffer,
-- real hive.tools.subagent.status/utils, mocked hive.agents.navigation.
-- The snapshot case reuses the mocked-runtime pattern from
-- tests/test_async_task_delivery_grace.lua (fake child bufnrs, mocked hub),
-- because it drives the real task module end-to-end.
local MiniTest = require("mini.test")

local expect = MiniTest.expect
local child = MiniTest.new_child_neovim()
local new_set = MiniTest.new_set

local T = new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "scripts/minimal_init.lua" })
      child.lua([[
        vim.opt.rtp:prepend(".")

        package.loaded["codecompanion.utils.log"] = {
          debug = function() end,
          info = function() end,
          warn = function() end,
          error = function() end,
          trace = function() end,
        }
        package.loaded["hive.agents.navigation"] = {
          refresh_winbar = function() end,
        }

        -- Fake provider factory: lines/progress/active are plain values the
        -- test controls; the board never mutates providers.
        _G.make_provider = function(lines, opts)
          opts = opts or {}
          return {
            is_active = function()
              return opts.active ~= false
            end,
            build_lines = function(_spinner_char)
              return lines
            end,
            agent_icons = function()
              return opts.icons or { "I" }
            end,
            progress = function()
              return { done = opts.done or 0, total = opts.total or 1 }
            end,
          }
        end
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

--- Create a real (scratch) parent buffer in the child neovim.
---@return number parent_bufnr
local function new_parent()
  return child.lua("return vim.api.nvim_create_buf(false, true)")
end

--- Read the board's virt_lines as plain strings (nil when nothing is
--- rendered). The namespace comes from the _boards test hook. A nil child
--- result surfaces as vim.NIL across the RPC boundary, so normalize it.
---@param parent_bufnr number
---@return string[]|nil lines
local function board_lines(parent_bufnr)
  local res = child.lua(string.format(
    [[
    local api = vim.api
    local board = require("hive.tools.subagent.status_board")._boards[%d]
    if not board then return nil end
    local marks = api.nvim_buf_get_extmarks(%d, board.ns_id, 0, -1, { details = true })
    if not marks[1] then return nil end
    local out = {}
    for _, grp in ipairs(marks[1][4].virt_lines or {}) do
      local s = ""
      for _, seg in ipairs(grp) do s = s .. seg[1] end
      table.insert(out, s)
    end
    return out
  ]],
    parent_bufnr,
    parent_bufnr
  ))
  if res == vim.NIL then return nil end
  return res
end

local function join(lines)
  return table.concat(lines or {}, "\n")
end

local function render_now(parent_bufnr)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").render_now(%d) ]], parent_bufnr))
end

local function register(key, parent_bufnr, provider_code)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").register("%s", %d, %s) ]], key, parent_bufnr, provider_code))
end

local function unregister(key, parent_bufnr)
  child.lua(string.format([[ require("hive.tools.subagent.status_board").unregister("%s", %d) ]], key, parent_bufnr))
end

T["board"] = new_set()

T["board"]["register: two providers merge into one block — one header (0/2), one Total, one KEYMAP_HINTS"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  register("B", parent, "_G.make_provider({ 'beta running' })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("SubAgents (0/2)", 1, true) ~= nil, "merged header must sum progress of both providers, got: " .. text)
  expect.equality(true, text:find("alpha running", 1, true) ~= nil, "provider A section must render, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "provider B section must render, got: " .. text)
  expect.equality(
    true,
    text:find("alpha running\n\nbeta running", 1, true) ~= nil,
    "sections must be separated by exactly one blank line, got: " .. text
  )
  -- gsub returns (string, count): a reliable occurrence counter.
  local _, total_count = text:gsub("Total: ", "")
  expect.equality(1, total_count, "exactly one Total line in the merged block, got: " .. text)
  local _, hints_count = text:gsub("s prev", "")
  expect.equality(1, hints_count, "exactly one KEYMAP_HINTS line in the merged block, got: " .. text)

  local info = child.lua(string.format([[
    local sb = require("hive.tools.subagent.status_board")
    local b = sb._boards[%d]
    return {
      board_count = vim.tbl_count(sb._boards),
      provider_count = #b.providers,
      timer_alive = b.timer ~= nil and not b.timer:is_closing(),
    }
  ]], parent))
  expect.equality(1, info.board_count, "exactly one board per parent buffer")
  expect.equality(2, info.provider_count, "both providers must be registered on the single board")
  expect.equality(true, info.timer_alive, "the board's spinner timer must be running")
end

T["board"]["unregister(A): section A disappears, header re-counts (0/1)"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  register("B", parent, "_G.make_provider({ 'beta running' })")
  unregister("A", parent)

  -- unregister does not re-render while other providers remain (production
  -- relies on the spinner tick); simulate that tick to observe the new block.
  render_now(parent)
  local text = join(board_lines(parent))
  expect.equality(true, text:find("alpha", 1, true) == nil, "provider A section must be gone, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "provider B must keep rendering, got: " .. text)
  expect.equality(true, text:find("SubAgents (0/1)", 1, true) ~= nil, "header must reflect the remaining provider, got: " .. text)
end

T["board"]["unregister(last): namespace cleared and the board is dropped"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  unregister("A", parent)

  local bl3 = board_lines(parent)
  expect.equality(true, bl3 == nil, "extmarks must be empty after the last unregister")
  expect.equality(
    true,
    child.lua_get(string.format("require('hive.tools.subagent.status_board')._boards[%d] == nil", parent)),
    "the board entry must be removed once no providers remain"
  )
end

T["board"]["inactive provider: no lines rendered and its progress excluded from the header"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha finished' }, { active = false, done = 1, total = 1 })")
  register("B", parent, "_G.make_provider({ 'beta running' })")

  local lines = board_lines(parent)
  local text = join(lines)
  expect.equality(true, text:find("alpha finished", 1, true) == nil, "an inactive provider must not render lines, got: " .. text)
  expect.equality(true, text:find("SubAgents (0/1)", 1, true) ~= nil, "inactive provider progress must be excluded from the header, got: " .. text)
  expect.equality(true, text:find("beta running", 1, true) ~= nil, "the active provider must still render, got: " .. text)
end

T["board"]["register with the same key is idempotent: one section, replaced lines"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha v1' })")
  register("A", parent, "_G.make_provider({ 'alpha v2' })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("alpha v2", 1, true) ~= nil, "the re-registered provider must render its new lines, got: " .. text)
  expect.equality(true, text:find("alpha v1", 1, true) == nil, "the old section lines must be gone, got: " .. text)
  local _, alpha_count = text:gsub("alpha", "")
  expect.equality(1, alpha_count, "only one section for the same key, got: " .. text)

  local provider_count = child.lua(string.format([[
    return #require("hive.tools.subagent.status_board")._boards[%d].providers
  ]], parent))
  expect.equality(1, provider_count, "re-registering a key must replace, not duplicate, the provider")
end

T["board"]["progress: header shows the summed done/total (1/2)"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha done' }, { done = 1, total = 1 })")
  register("B", parent, "_G.make_provider({ 'beta running' }, { done = 0, total = 1 })")
  render_now(parent)

  local text = join(board_lines(parent))
  expect.equality(true, text:find("SubAgents (1/2)", 1, true) ~= nil, "header must sum done/total across providers, got: " .. text)
end

T["board"]["parent buffer deleted: render_now does not error and the board is dropped"] = function()
  local parent = new_parent()
  register("A", parent, "_G.make_provider({ 'alpha running' })")
  -- Neovim 0.12+ requires the opts argument.
  child.lua(string.format([[ vim.api.nvim_buf_delete(%d, {}) ]], parent))

  local ok, err = pcall(render_now, parent)
  expect.equality(true, ok, "render_now after the parent buffer is deleted must not error: " .. tostring(err))
  expect.equality(
    true,
    child.lua_get(string.format("require('hive.tools.subagent.status_board')._boards[%d] == nil", parent)),
    "the board must be dropped once the parent buffer is gone"
  )
end

return T
