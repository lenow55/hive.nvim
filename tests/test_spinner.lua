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

        package.loaded["hive.spinner"] = nil
        package.loaded["hive.state"] = {
          setup = function() end,
          instance = function()
            return _G._state_manager
          end,
          debug_log = function() end,
        }
        package.loaded["hive.utils.notify"] = function() end

        _G._state_manager = {
          on = function() end,
          get_view = function()
            return {
              parents = {},
              active_parent_bufnr = nil,
              inline = {},
            }
          end,
          get_parent_view = function()
            return {
              parents = {},
              active_parent_bufnr = nil,
              inline = {},
            }
          end,
        }
      ]])
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["spinner"] = new_set()

T["spinner"]["winbar segment supports model_only format"] = function()
  local result = child.lua([[
    _G._state_manager = {
      on = function() end,
      get_view = function()
        return {
          parents = {
            [11] = {
              status = "streaming",
              model = "gpt-4.1-mini",
              adapter = "OpenAI",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 11,
          inline = {},
        }
      end,
      get_parent_view = function()
        return {
          parents = {
            [11] = {
              status = "streaming",
              model = "gpt-4.1-mini",
              adapter = "OpenAI",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 11,
          inline = {},
        }
      end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = {
        frames = { "*" },
        interval = 80,
      },
      window = {
        enabled = false,
      },
      winbar = {
        enabled = true,
        format = "model_only",
      },
    })

    return spinner.get_winbar_segment(11)
  ]])

  expect.equality(result:find("gpt%-4%.1%-mini") ~= nil, true)
  expect.equality(result:find("OpenAI", 1, true) ~= nil, false)
  expect.equality(result:find("Venice", 1, true) ~= nil, false)
end

T["spinner"]["winbar segment supports model_adapter format"] = function()
  local result = child.lua([[
    _G._state_manager = {
      on = function() end,
      get_view = function()
        return {
          parents = {
            [17] = {
              status = "streaming",
              model = "claude-sonnet-4",
              adapter = "OpenRouter",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 17,
          inline = {},
        }
      end,
      get_parent_view = function()
        return {
          parents = {
            [17] = {
              status = "streaming",
              model = "claude-sonnet-4",
              adapter = "OpenRouter",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 17,
          inline = {},
        }
      end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = {
        frames = { "@" },
        interval = 80,
      },
      window = {
        enabled = false,
      },
      winbar = {
        enabled = true,
        format = "model_adapter",
      },
    })

    return spinner.get_winbar_segment(17)
  ]])

  expect.equality(result:find("claude%-sonnet%-4") ~= nil, true)
  expect.equality(result:find("OpenRouter", 1, true) ~= nil, true)
  expect.equality(result:find("Venice", 1, true) ~= nil, true)
end

T["spinner"]["winbar segment is nil when winbar display is disabled"] = function()
  local result = child.lua([[
    _G._state_manager = {
      on = function() end,
      get_view = function()
        return {
          parents = {
            [23] = {
              status = "streaming",
              model = "gpt-4.1",
              adapter = "OpenAI",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 23,
          inline = {},
        }
      end,
      get_parent_view = function()
        return {
          parents = {
            [23] = {
              status = "streaming",
              model = "gpt-4.1",
              adapter = "OpenAI",
              provider = "Venice",
              subagents = {},
            },
          },
          active_parent_bufnr = 23,
          inline = {},
        }
      end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = {
        frames = { "." },
      },
      window = {
        enabled = false,
      },
      winbar = {
        enabled = false,
      },
    })

    return spinner.get_winbar_segment(23)
  ]])

  expect.equality(result == nil or result == vim.NIL, true)
end

T["spinner"]["renders parent approval status with SpinnerApproval highlight and nil-tool fallback"] = function()
  local res = child.lua([=[
    local view = {
      parents = {
        [11] = {
          bufnr = 11,
          status = "tool_running",
          current_tool = "run_command",
          awaiting_approval = { tool = "run_command", since = vim.uv.now() },
          subagents = {},
        },
      },
      active_parent_bufnr = 11,
      inline = {},
    }
    _G._state_manager = {
      on = function() end,
      get_view = function() return view end,
      get_parent_view = function() return view end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = { frames = { "*" }, interval = 80 },
      subagent_spinner = { frames = { "⠋" } },
      window = { enabled = false },
    })

    local inst = spinner._get_instance()
    local function flatten(lines)
      local out = {}
      local hls = {}
      for _, line in ipairs(lines) do
        local parts = {}
        for _, ch in ipairs(line) do
          table.insert(parts, ch[1])
          if ch[2] then hls[ch[2]] = true end
        end
        table.insert(out, table.concat(parts))
      end
      return table.concat(out, "\n"), hls
    end

    local text_named, hls_named = flatten(inst:_build_lines(view))
    view.parents[11].awaiting_approval = { tool = nil, since = vim.uv.now() }
    local text_nil, _ = flatten(inst:_build_lines(view))

    return {
      text_named = text_named,
      has_approval_hl = hls_named["SpinnerApproval"] == true,
      text_nil = text_nil,
    }
  ]=])

  expect.equality(res.text_named:find("⚠ Approval: run_command", 1, true) ~= nil, true)
  expect.equality(res.has_approval_hl, true)
  expect.equality(res.text_nil:find("⚠ Approval required", 1, true) ~= nil, true)
  expect.equality(res.text_nil:find("nil", 1, true) == nil, true)
end

T["spinner"]["renders subagent approval for <3 subagents and compact 3+ mode without double-counting"] = function()
  local res = child.lua([[
    local now = vim.uv.now()
    local view_two = {
      parents = {
        [11] = {
          bufnr = 11,
          status = "tool_running",
          subagents = {
            [21] = { child_bufnr = 21, agent_name = "implementer", status = "running", tool_count = 4, start_time = now - 5000, awaiting_approval = { tool = "run_command", since = now } },
            [22] = { child_bufnr = 22, agent_name = "explorer", status = "running", tool_count = 2, start_time = now - 5000 },
          },
        },
      },
      active_parent_bufnr = 11,
      inline = {},
    }
    local view_three = {
      parents = {
        [11] = {
          bufnr = 11,
          status = "tool_running",
          subagents = {
            [21] = { child_bufnr = 21, agent_name = "implementer", status = "running", tool_count = 4, start_time = now - 5000, awaiting_approval = { tool = "run_command", since = now } },
            [22] = { child_bufnr = 22, agent_name = "explorer", status = "running", tool_count = 2, start_time = now - 5000 },
            [23] = { child_bufnr = 23, agent_name = "reviewer", status = "running", tool_count = 1, start_time = now - 5000 },
          },
        },
      },
      active_parent_bufnr = 11,
      inline = {},
    }
    _G._state_manager = {
      on = function() end,
      get_view = function() return view_two end,
      get_parent_view = function() return view_two end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = { frames = { "*" }, interval = 80 },
      subagent_spinner = { frames = { "⠋" } },
      window = { enabled = false },
    })

    local inst = spinner._get_instance()
    local function flatten(lines)
      local out = {}
      for _, line in ipairs(lines) do
        local parts = {}
        for _, ch in ipairs(line) do table.insert(parts, ch[1]) end
        table.insert(out, table.concat(parts))
      end
      return table.concat(out, "\n")
    end

    local text_two = flatten(inst:_build_lines(view_two))
    local text_three = flatten(inst:_build_lines(view_three))

    return {
      text_two = text_two,
      text_three = text_three,
    }
  ]])

  expect.equality(res.text_two:find("↳ Implementer ⚠ approval: run_command", 1, true) ~= nil, true)
  expect.equality(res.text_three:find("Subagents: 3", 1, true) ~= nil, true)
  expect.equality(res.text_three:find("2 ⠋", 1, true) ~= nil, true)
  expect.equality(res.text_three:find("1 ⚠", 1, true) ~= nil, true)
  expect.equality(res.text_three:find("↳ Implementer ⚠ approval: run_command", 1, true) ~= nil, true)
end

T["spinner"]["wakes up for async_delivery child awaiting approval even when parent is idle and state subagents were cleared"] = function()
  local res = child.lua([[
    local hierarchy = require("hive.agents.hierarchy")
    local parent_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = parent_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_buf, parent_bufnr = parent_buf, agent_name = "implementer", agent_type = "subagent" })
    hierarchy.set_status(child_buf, "running")
    hierarchy.set_awaiting_approval(child_buf, "edit_file")

    local view = {
      parents = {
        [parent_buf] = {
          bufnr = parent_buf,
          status = "idle",
          subagents = {},
        },
      },
      active_parent_bufnr = parent_buf,
      inline = {},
    }
    _G._state_manager = {
      on = function() end,
      get_view = function() return view end,
      get_parent_view = function() return view end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = { frames = { "*" }, interval = 80 },
      subagent_spinner = { frames = { "⠋" } },
      window = { enabled = false },
    })

    local inst = spinner._get_instance()
    local visible = inst:_has_visible_content(view)
    local lines = inst:_build_lines(view)
    local parts = {}
    for _, line in ipairs(lines) do
      local lp = {}
      for _, ch in ipairs(line) do table.insert(lp, ch[1]) end
      table.insert(parts, table.concat(lp))
    end
    local text = table.concat(parts, "\n")

    return {
      visible = visible,
      text = text,
    }
  ]])

  expect.equality(res.visible, true)
  expect.equality(res.text:find("Waiting for approval", 1, true) ~= nil, true)
  expect.equality(res.text:find("↳ Implementer ⚠ approval: edit_file", 1, true) ~= nil, true)
end

T["spinner"]["resolves grandchild approval to root parent, ignores invalid parents, and keeps animating under async_delivery"] = function()
  local res = child.lua([=[
    local hierarchy = require("hive.agents.hierarchy")
    local root_buf = vim.api.nvim_create_buf(false, true)
    local child_buf = vim.api.nvim_create_buf(false, true)
    local grand_buf = vim.api.nvim_create_buf(false, true)

    hierarchy.create_session({ bufnr = root_buf, agent_name = "build", agent_type = "agent" })
    hierarchy.create_session({ bufnr = child_buf, parent_bufnr = root_buf, agent_name = "lead", agent_type = "subagent" })
    hierarchy.create_session({ bufnr = grand_buf, parent_bufnr = child_buf, agent_name = "worker", agent_type = "subagent" })
    hierarchy.set_status(child_buf, "running")
    hierarchy.set_status(grand_buf, "running")
    hierarchy.set_awaiting_approval(grand_buf, "run_command")

    -- Empty view.parents simulates parent reset/absent under async_delivery
    local view = {
      parents = {},
      active_parent_bufnr = nil,
      inline = {},
    }
    _G._state_manager = {
      on = function() end,
      get_view = function() return view end,
      get_parent_view = function() return view end,
    }

    local spinner = require("hive.spinner")
    spinner.setup({
      spinner = { frames = { "*" }, interval = 80 },
      subagent_spinner = { frames = { "⠋" } },
      window = { enabled = false },
    })

    local inst = spinner._get_instance()
    local active_parent, active_bufnr = inst:_get_active_parent(view)
    local animates = inst:_needs_animation(view)

    -- Also verify that wiping root_buf stops fallback from returning an invalid parent
    vim.api.nvim_buf_delete(root_buf, { force = true })
    local after_wipe_parent, after_wipe_bufnr = inst:_get_active_parent(view)

    return {
      active_bufnr = active_bufnr,
      root_buf = root_buf,
      has_active_parent = active_parent ~= nil,
      animates = animates,
      after_wipe_parent = after_wipe_parent,
      after_wipe_bufnr = after_wipe_bufnr,
    }
  ]=])

  expect.equality(res.has_active_parent, true)
  expect.equality(res.active_bufnr, res.root_buf)
  expect.equality(res.animates, true)
  expect.equality(res.after_wipe_parent, nil)
  expect.equality(res.after_wipe_bufnr, nil)
end

return T
