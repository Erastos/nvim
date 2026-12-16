local tasks = require("erastos.custom.project.tasks")
local picker = require("erastos.custom.project.picker")
local workspace = require("erastos.custom.project.workspace")
local M = {}

local runners = {
  python = { "python3" },
  javascript = { "node" },
  typescript = { "tsx" },
  lua = { vim.v.progpath, "-l" },
  sh = { "sh" },
  bash = { "bash" },
  zsh = { "zsh" },
  go = { "go", "run" },
  elixir = { "elixir" },
  ruby = { "ruby" },
}

local function terminal(root, dir, cmd)
  if type(cmd) == "table" and vim.fn.executable(cmd[1]) ~= 1 then
    return vim.notify(cmd[1] .. " not found; use :ProjectCommand instead", vim.log.levels.WARN)
  end
  vim.cmd("botright 12new")
  local win = vim.api.nvim_get_current_win()
  vim.b.project_root, vim.b.project_dir = root, dir
  vim.w.project_root = root
  local ok, job = pcall(function()
    vim.cmd("lcd " .. vim.fn.fnameescape(dir))
    return vim.fn.jobstart(cmd, { term = true, cwd = dir })
  end)
  if not ok or job <= 0 then
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, false) end
    return vim.notify("Could not start project command: " .. tostring(job), vim.log.levels.ERROR)
  end
  vim.cmd.startinsert()
end

function M.display(entry)
  if type(entry.cmd) == "string" then return entry.cmd end
  return table.concat(entry.cmd, " ")
end

function M.execute(root, dir, entry)
  local buf = vim.fn.bufnr(entry.source)
  if buf > 0 and vim.bo[buf].modified then return vim.notify("Save " .. entry.source .. " before running") end
  local stat = vim.uv.fs_stat(entry.source)
  if not stat or stat.type ~= "file" then return vim.notify("Missing command source: " .. entry.source) end
  vim.api.nvim_echo({ { M.display(entry) } }, true, {})
  local approved = vim.secure.read(entry.source)
  if not approved then return vim.notify("Review the defining file, :trust it and retry") end
  if approved ~= entry.bytes then return vim.notify("Command source changed; reselect the command") end
  terminal(root, dir, entry.cmd)
end

function M.project(root, dir, kind)
  local commands, invalid = tasks.commands(dir)
  if invalid then return end
  if not commands[kind] then
    return vim.notify("Set '" .. kind .. "' in .project.json or use :ProjectCommand")
  end
  M.execute(root, dir, commands[kind])
end

function M.tasks(root, dir)
  picker.choose("Project tasks", tasks.list(dir), function(entry)
    M.execute(root, dir, entry)
  end, function(entry) return entry.label, picker.file_icon(entry.source) end)
end

function M.buffer(root)
  local file = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype ~= "" or vim.bo.modified or vim.fn.filereadable(file) ~= 1 then
    vim.notify("Save a file before running it", vim.log.levels.WARN)
    return
  end

  -- Pass filenames as argv, never as shell syntax. Prefer an executable's
  -- own shebang over the default runner for its filetype.
  local cmd
  if vim.fn.executable(file) == 1 then
    cmd = { file }
  elseif runners[vim.bo.filetype] then
    cmd = vim.list_extend({}, runners[vim.bo.filetype])
    table.insert(cmd, file)
  else
    vim.notify("No runner for this file; use :ProjectCommand instead", vim.log.levels.WARN)
    return
  end
  terminal(root, root, cmd)
end

function M.command(root, dir, args)
  if args ~= "" then return terminal(root, dir, args) end
  vim.ui.input({ prompt = vim.fs.basename(dir) .. " $ " }, workspace.guard(function(cmd)
    if cmd and cmd ~= "" then terminal(root, dir, cmd) end
  end))
end

return M
