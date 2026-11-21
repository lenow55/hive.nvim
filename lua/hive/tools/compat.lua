--[[
Description:
  CodeCompanion v20 tool API compatibility wrappers.

  Hive targets CodeCompanion v20+ only. These wrappers normalize the tool
  callbacks to the single v20 shape so tool code never deals with version
  differences:

  - `cmds`:            `function(tools, args, opts)` where
                       `opts = { input, output_cb, register_job }`
  - `handlers.setup` / `handlers.prompt_condition`: `function(self, meta)`
  - `handlers.on_exit`: `function(self, meta)`
  - `output.success`:  `function(self, stdout, meta)` where `meta = { cmd, tools }`
  - `output.error`:    `function(self, stderr, meta)` where `meta = { cmd, tools }`
  - `output.rejected`: `function(self, meta)` where `meta = { cmd, tools, opts }`
  - `output.cancelled`: `function(self, meta)` where `meta = { cmd, tools }`
  - `output.prompt`:   `function(self, meta)` where `meta = { tools }`
  - `output.cmd_string`: `function(self, meta)` where `meta = { tools }`
  - tool output:       `chat:add_tool_output(self, { content, display })`

  `meta.tools` is the CodeCompanion tool system; `meta.tools.chat` is the
  chat buffer.
]]

local M = {}

--- Whether the running CodeCompanion uses the tool API that hive targets.
--- Always true: hive requires CodeCompanion v20+.
---@return boolean
function M.is_new_api()
  return true
end

--- Strip vim.NIL values from decoded JSON args.
--- LLMs sometimes send explicit `null` for optional fields, which vim.json.decode
--- converts to vim.NIL. This can cause issues when the args are re-serialized
--- or sent back to the provider.
---@param tbl table
---@return table
local function _strip_nil_values(tbl)
  local result = {}
  for k, v in pairs(tbl) do
    if v ~= vim.NIL then
      if type(v) == "table" then
        result[k] = _strip_nil_values(v)
      else
        result[k] = v
      end
    end
  end
  return result
end

--- Wrap a `cmds` function.
--- Signature: `function(tools, args, opts)` — opts = { input, output_cb, register_job }
---@param fn fun(tools: table, args: table, opts: table): any
---@return fun(...): any
function M.cmds(fn)
  return function(tools, args, opts)
    if type(args) == "table" then args = _strip_nil_values(args) end
    return fn(tools, args, opts or {})
  end
end

--- Wrap an `output.success` callback.
--- Signature: `function(self, stdout, meta)` — meta = { cmd, tools }
---@param fn fun(self: table, stdout: table, meta: table)
---@return fun(...)
function M.output_success(fn)
  return function(self, stdout, meta)
    return fn(self, stdout, meta or {})
  end
end

--- Wrap an `output.error` callback.
--- Signature: `function(self, stderr, meta)` — meta = { cmd, tools }
---@param fn fun(self: table, stderr: table, meta: table)
---@return fun(...)
function M.output_error(fn)
  return function(self, stderr, meta)
    return fn(self, stderr, meta or {})
  end
end

--- Wrap an `output.rejected` callback.
--- Signature: `function(self, meta)` — meta = { cmd, tools, opts }
---@param fn fun(self: table, meta: table)
---@return fun(...)
function M.output_rejected(fn)
  return function(self, meta)
    return fn(self, meta or {})
  end
end

--- Wrap an `output.cancelled` callback.
--- Signature: `function(self, meta)` — meta = { cmd, tools }
---@param fn fun(self: table, meta: table)
---@return fun(...)
function M.output_cancelled(fn)
  return function(self, meta)
    return fn(self, meta or {})
  end
end

--- Wrap an `output.prompt` callback.
--- Signature: `function(self, meta)` — meta = { tools }
---@param fn fun(self: table, meta: table): string
---@return fun(...): string
function M.output_prompt(fn)
  return function(self, meta)
    return fn(self, meta or {})
  end
end

--- Wrap an `output.cmd_string` callback.
--- Same shape as prompt: `(self, meta)`.
---@param fn fun(self: table, meta: table): string
---@return fun(...): string
M.output_cmd_string = M.output_prompt

--- Wrap a `handlers.setup` callback.
--- Signature: `function(self, meta)` — meta = { tools }
---@param fn fun(self: table, meta: table)
---@return fun(...)
function M.handler_setup(fn)
  return function(self, meta)
    return fn(self, meta or {})
  end
end

--- Wrap a `handlers.on_exit` callback.
--- Signature: `function(self, meta)` — meta = { tools }
---@param fn fun(self: table, meta: table)
---@return fun(...)
function M.handler_on_exit(fn)
  return function(self, meta)
    return fn(self, meta or {})
  end
end

--- Wrap a `handlers.prompt_condition` callback.
--- Signature: `function(self, meta)` — meta = { tools }
---@param fn fun(self: table, meta: table): boolean
---@return fun(...): boolean
M.handler_prompt_condition = M.handler_setup

return M
