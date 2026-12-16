local api = vim.api
local roots = require("erastos.custom.project.roots")
local sessions = require("erastos.custom.project.sessions")
local picker = require("erastos.custom.project.picker")
local M = {}

local function guarded(fn)
  M.busy = true
  local ok, result = xpcall(fn, debug.traceback)
  M.busy = false
  if not ok then vim.notify(result, vim.log.levels.ERROR) return end
  return result
end

function M.owner(root)
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    if vim.t[tab].project_root == root then return tab end
  end
end

function M.scope()
  local root = vim.w.project_root
  local dir = root and vim.t.project_root == root and vim.t.project_scope or nil
  if dir and (not vim.fs.relpath(root, dir) or vim.fn.isdirectory(dir) == 0 or roots.find(dir) ~= root) then
    vim.notify("Project package unavailable; using repository root")
    vim.t.project_scope, dir = nil, nil
  end
  return root, dir or root
end

function M.guard(callback)
  local tab = api.nvim_get_current_tabpage()
  local root, dir = M.scope()
  return function(...)
    local current, scope = M.scope()
    if tab == api.nvim_get_current_tabpage() and root == current and dir == scope then return callback(...) end
  end
end

function M.list()
  local paths = {}
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    local root = vim.t[tab].project_root
    if root then table.insert(paths, root) end
  end
  return paths
end

local function own(root)
  vim.t.project_root = root
  vim.t.project_scope = nil
  vim.cmd.tcd(vim.fn.fnameescape(root))
end

function M.enter(root)
  if not vim.t.project_root and not M.owner(root) then own(root) end
  if vim.t.project_root == root then vim.t.project_win = api.nvim_get_current_win() end
end

function M.blank()
  return #api.nvim_tabpage_list_wins(0) == 1 and api.nvim_buf_get_name(0) == "" and vim.bo.buftype == ""
    and not vim.bo.modified and vim.fn.line("$") == 1 and vim.fn.getline(1) == ""
end

local function focus(tab, root)
  api.nvim_set_current_tabpage(tab)
  local wins = api.nvim_tabpage_list_wins(tab)
  local last = vim.t[tab].project_win
  if last and vim.list_contains(wins, last) then table.insert(wins, 1, last) end
  for _, win in ipairs(wins) do
    if vim.fn.win_gettype(win) == "" and roots.for_buffer(api.nvim_win_get_buf(win)) == root then
      api.nvim_set_current_win(win)
      return true
    end
  end
  local buf = sessions.last(root)
  if buf then
    vim.cmd("hide buffer " .. buf)
    return true
  end
  -- Reuse the live root browser without reloading pending Oil edits.
  local dir = vim.bo.filetype == "oil" and require("oil").get_current_dir()
  return dir and vim.fs.normalize(dir) == root or false
end

function M.switch(root)
  local tab = M.owner(root)
  if tab and tab == api.nvim_get_current_tabpage() and vim.w.project_root == root and not M.blank() then return true end
  sessions.capture(api.nvim_get_current_tabpage())
  return guarded(function()
    if tab then return focus(tab, root) end
    if vim.t.project_root or not M.blank() then vim.cmd.tabnew() end
    own(root)
    local shown = sessions.restore(root, api.nvim_get_current_tabpage())
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      if vim.fn.win_gettype(win) == "" then vim.w[win].project_root = root end
    end
    return shown
  end)
end

function M.unsafe(buf, tab)
  if vim.bo[buf].modified then return "Modified buffer: " .. api.nvim_buf_get_name(buf) end
  local job = vim.b[buf].terminal_job_id
  if job and vim.fn.jobwait({ job }, 0)[1] == -1 then return "Terminal job still running" end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if api.nvim_win_get_tabpage(win) ~= tab then return "Buffer shared with another tab: " .. api.nvim_buf_get_name(buf) end
  end
end

function M.close(root)
  local tab = M.owner(root)
  if not tab then return vim.notify("No open workspace for " .. root) end
  local buffers = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
    local buf = api.nvim_win_get_buf(win)
    if vim.bo[buf].buftype == "" and not roots.belongs(buf, root) then
      if api.nvim_buf_get_name(buf) ~= "" then return vim.notify("Workspace contains a foreign file") end
      if vim.bo[buf].modified then return vim.notify("Modified unnamed workspace buffer") end
    end
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local unnamed = vim.bo[buf].buftype == "" and api.nvim_buf_get_name(buf) == "" and vim.b[buf].project_workspace == root
    if unnamed and vim.bo[buf].modified then return vim.notify("Modified unnamed workspace buffer") end
    if unnamed or ((vim.bo[buf].buflisted or vim.bo[buf].buftype == "terminal") and roots.belongs(buf, root)) then
      local reason = M.unsafe(buf, tab)
      if reason then return vim.notify(reason, vim.log.levels.WARN) end
      table.insert(buffers, buf)
    end
  end
  if not picker.confirm(("Close %d buffers in %s?"):format(#buffers, root)) then return end
  sessions.capture(tab)
  if not sessions.flush(root) then return end
  guarded(function()
    if #api.nvim_list_tabpages() == 1 then vim.cmd.tabnew() end
    vim.cmd("tabclose " .. api.nvim_tabpage_get_number(tab))
    for _, buf in ipairs(buffers) do
      if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = false }) end
    end
    sessions.evict(root)
  end)
end

function M.events(group)
  local captured = false
  api.nvim_create_autocmd({ "TabLeave", "TabClosedPre" }, { group = group, callback = function()
    if not M.busy then sessions.capture(api.nvim_get_current_tabpage()) end
  end })
  local function capture_all()
    for _, tab in ipairs(api.nvim_list_tabpages()) do sessions.capture(tab) end
  end
  api.nvim_create_autocmd("ExitPre", { group = group, callback = function()
    capture_all()
    captured = true
    vim.schedule(function() captured = false end)
  end })
  api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function()
    if not captured then capture_all() end
    sessions.flush()
  end })
end

return M
