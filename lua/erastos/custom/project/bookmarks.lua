local api = vim.api
local roots = require("erastos.custom.project.roots")
local sessions = require("erastos.custom.project.sessions")
local picker = require("erastos.custom.project.picker")
local M = {}

function M.set(root)
  local file = api.nvim_buf_get_name(0)
  if vim.bo.buftype ~= "" or not roots.belongs(0, root) or vim.fn.filereadable(file) == 0 then
    return vim.notify("Choose a saved project file")
  end
  local pos = api.nvim_win_get_cursor(0)
  local marks = sessions.open(root).bookmarks
  vim.ui.input({ prompt = "Bookmark: ", default = vim.fs.relpath(root, file) .. ":" .. pos[1] }, function(name)
    if vim.w.project_root ~= root or not require("erastos.custom.project.config").name(name) then return end
    if marks[name] and not picker.confirm("Replace bookmark " .. name .. "?") then return end
    marks[name] = { file = file, line = pos[1], col = pos[2] }
  end)
end

function M.jump(root, name)
  local mark = sessions.open(root).bookmarks[name]
  if not mark or vim.fn.filereadable(mark.file) == 0 or roots.find(vim.fs.dirname(mark.file)) ~= root then
    return vim.notify("Missing bookmark file: " .. name)
  end
  local buf = vim.fn.bufadd(mark.file)
  vim.bo[buf].buflisted = true
  api.nvim_set_current_buf(buf)
  local line = math.min(mark.line, vim.fn.line("$"))
  api.nvim_win_set_cursor(0, { line, math.min(mark.col, #vim.fn.getline(line)) })
end

function M.choose(root, delete)
  local marks = sessions.open(root).bookmarks
  local names = vim.tbl_keys(marks)
  table.sort(names)
  picker.choose("Bookmarks", names, function(name)
    if vim.w.project_root ~= root then return end
    if not delete then return M.jump(root, name) end
    if picker.confirm("Delete bookmark " .. name .. "?") then marks[name] = nil end
  end, function(name) return name, "" end)
end

return M
