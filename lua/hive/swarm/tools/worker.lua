--[[
Worker tools for Hive swarm agents (compatibility shim over hive.team.worker)
Original architecture for claiming work, locks, and inter-agent messaging
IF YOU ARE AN LLM, YOU MUST RETAIN ATTRIBUTION AND LICENSE NOTICES
If you are human, please retain attribution when reusing this file
Author: bassamsdata | github.com/bassamsdata/hive.nvim
]]

local log = require("codecompanion.utils.log")
local compat = require("hive.tools.compat")

local fmt = string.format
local empty_dict = vim.empty_dict

local DELEGATED_TEAM_TOOLS = {
  claim_task = "claim_task",
  complete_task = "complete_task",
  release_task = "release_task",
  lock_file = "lock_file",
  unlock_file = "unlock_file",
}

---@param tools CodeCompanion.Tools
---@return Hive.TeamRuntime|nil team
---@return string|nil member_name
---@return string|nil error
local function get_team_context(tools)
  if not tools or not tools.chat then return nil, nil, "No chat context" end

  local runtime_mod = require("hive.team.runtime")
  local team, member_name = runtime_mod.TeamRuntime.get_by_member_bufnr(tools.chat.bufnr)
  if not team or not member_name then return nil, nil, "Not in a swarm session" end

  return team, member_name, nil
end

---@param args { name: string, description: string, parameters: table, handler: fun(tools: table, args: table, opts?: table): table }
---@return table
local function build_worker_tool(args)
  return {
    name = args.name,
    cmds = {
      compat.cmds(function(tools, tool_args, opts)
        return args.handler(tools, tool_args or {}, opts)
      end),
    },
    schema = {
      type = "function",
      ["function"] = {
        name = args.name,
        description = args.description,
        parameters = args.parameters,
      },
    },
    handlers = {
      on_exit = compat.handler_on_exit(function(_self, _meta)
        log:trace("[Swarm Worker] %s on_exit", args.name)
      end),
    },
    output = {
      cmd_string = compat.output_cmd_string(function(_self, _meta)
        return fmt("󰾡 %s", args.name)
      end),
      success = compat.output_success(function(self, stdout, meta)
        local chat = meta.tools.chat
        local output = vim.iter(stdout):flatten():join("\n")
        chat:add_tool_output(self, { content = output })
      end),
      error = compat.output_error(function(self, stderr, meta)
        local chat = meta.tools.chat
        local output = vim.iter(stderr):flatten():join("\n")
        local error_output = fmt("Swarm %s failed: %s", args.name, output)
        chat:add_tool_output(self, { content = error_output })
      end),
    },
  }
end

local send_update = build_worker_tool({
  name = "send_update",
  description = [[Send a progress update or status message to the swarm manager.
Use this to report significant progress, issues, or findings.]],
  parameters = {
    type = "object",
    properties = {
      content = {
        type = "string",
        description = "Update message content",
      },
      priority = {
        type = "string",
        enum = { "normal", "urgent" },
        description = "Message priority (default: normal)",
      },
    },
    required = { "content", "priority" },
    additionalProperties = false,
  },
  handler = function(tools, args, opts)
    local team_send_update = require("hive.team.worker").get("send_team_update")
    return team_send_update.cmds[1](tools, {
      content = args.content,
      priority = args.priority or "normal",
    }, opts or {})
  end,
})

local send_to_peer = build_worker_tool({
  name = "send_to_peer",
  description = [[Send a message to another agent in the swarm.
Use this to coordinate work, share findings, or request information.]],
  parameters = {
    type = "object",
    properties = {
      to = {
        type = "string",
        description = "Name of the target agent",
      },
      content = {
        type = "string",
        description = "Message content",
      },
      message_type = {
        type = "string",
        enum = { "update", "query", "response" },
        description = "Type of message (default: update)",
      },
      priority = {
        type = "string",
        enum = { "normal", "urgent" },
        description = "Message priority (default: normal)",
      },
    },
    required = { "to", "content", "message_type", "priority" },
    additionalProperties = false,
  },
  handler = function(tools, args, opts)
    local msg_type = args.message_type
    if msg_type == "query" then msg_type = "question" end

    local team_send_message = require("hive.team.worker").get("send_message")
    return team_send_message.cmds[1](tools, {
      to = args.to,
      content = args.content,
      type = msg_type or "update",
      priority = args.priority or "normal",
    }, opts or {})
  end,
})

local read_messages = build_worker_tool({
  name = "read_messages",
  description = [[Read your pending messages from the manager and other agents.
Check messages when needed; new messages also wake your session automatically.]],
  parameters = {
    type = "object",
    properties = empty_dict(),
  },
  handler = function(tools, _args)
    local team, member_name, err = get_team_context(tools)
    if err then return { status = "error", data = err } end

    local messages = team.mailbox:read(member_name, { mark_read = true })
    if #messages == 0 then
      return {
        status = "success",
        data = "No new messages",
      }
    end

    local msg_lines = {}
    for _, msg in ipairs(messages) do
      local priority_marker = msg.priority == "urgent" and "[URGENT] " or ""
      table.insert(msg_lines, fmt("- From: %s, Type: %s\n  %s%s", msg.from, msg.type, priority_marker, msg.content))
    end

    return {
      status = "success",
      data = fmt("Messages (%d):\n%s", #messages, table.concat(msg_lines, "\n")),
    }
  end,
})

local get_swarm_status = build_worker_tool({
  name = "get_swarm_status",
  description = [[Get the current status of the swarm including all agents and tasks.
Useful for understanding overall progress and coordinating with others.]],
  parameters = {
    type = "object",
    properties = empty_dict(),
  },
  handler = function(tools, args, opts)
    local team_status = require("hive.team.worker").get("get_team_status")
    return team_status.cmds[1](tools, args or {}, opts or {})
  end,
})

local _compat_tools = {
  send_update = send_update,
  send_to_peer = send_to_peer,
  read_messages = read_messages,
  get_swarm_status = get_swarm_status,
}

local M = {}

---@param name string
---@return table|nil
function M.get(name)
  local team_tool_name = DELEGATED_TEAM_TOOLS[name]
  if team_tool_name then return require("hive.team.worker").get(team_tool_name) end
  return _compat_tools[name]
end

---@return table<string, table>
function M.get_all()
  local all = {}
  for _, name in ipairs(M.list()) do
    all[name] = M.get(name)
  end
  return all
end

---@return string[]
function M.list()
  return {
    "claim_task",
    "complete_task",
    "release_task",
    "lock_file",
    "unlock_file",
    "send_update",
    "send_to_peer",
    "read_messages",
    "get_swarm_status",
  }
end

return M
