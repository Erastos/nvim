local roots = require("erastos.custom.project.roots")
local layout = require("erastos.custom.project.layout")
local api = vim.api
local directory = vim.fs.joinpath(vim.fn.stdpath("state"), "projects")
local sessions = {}
local M = {}

local function member(root, path)
  return type(path) == "string" and path:sub(1, 1) == "/" and not path:find("%z")
    and vim.fs.normalize(path) == path and vim.fs.relpath(root, path) and roots.find(vim.fs.dirname(path)) == root
end

local function natural(n)
  return type(n) == "number" and n >= 0 and n % 1 == 0
end

local function records(data, valid)
  if type(data) ~= "table" then return {} end
  for key, value in pairs(data) do
    if type(key) ~= "string" or type(value) ~= "table" or not valid(key, value) then return {} end
  end
  return data
end

function M.open(root)
  if sessions[root] then return sessions[root] end
  local path = vim.fs.joinpath(directory, vim.fn.sha256(root) .. ".json")
  local session = { path = path, bookmarks = {}, visits = {} }
  sessions[root] = session
  local _, _, code = vim.uv.fs_stat(path)
  if code == "ENOENT" then return session end
  local ok, saved = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(path), "\n")) end)
  if not ok or type(saved) ~= "table" or type(saved.files) ~= "table" or not vim.islist(saved.files) then
    vim.notify("Invalid project state: " .. path, vim.log.levels.WARN)
    return session
  end
  local files = {}
  for _, file in ipairs(saved.files) do
    if member(root, file) and vim.fn.filereadable(file) == 1 then
      local buf = vim.fn.bufadd(file)
      if buf > 0 and roots.belongs(buf, root) then
        files[file] = buf
        vim.bo[buf].buflisted = true
        if not session.last or file == saved.current then session.last = buf end
      end
    end
  end
  session.layout = layout.validate(saved.layout, files)
  session.bookmarks = records(saved.bookmarks, function(name, mark)
    return require("erastos.custom.project.config").name(name) and member(root, mark.file)
      and natural(mark.line) and mark.line > 0 and natural(mark.col)
  end)
  session.visits = records(saved.visits, function(file, visit)
    return member(root, file) and natural(visit.count) and natural(visit.last)
  end)
  return session
end

local function ordinary(buf, root)
  return buf and api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == ""
    and roots.belongs(buf, root) and vim.fn.filereadable(api.nvim_buf_get_name(buf)) == 1
end

function M.last(root)
  local last = M.open(root).last
  if ordinary(last, root) then return last end
  for _, buf in ipairs(api.nvim_list_bufs()) do if ordinary(buf, root) then return buf end end
end

function M.capture(tab)
  local root = vim.t[tab].project_root
  if not root then return end
  local session = M.open(root)
  local tree, current = layout.capture(tab, root)
  session.layout = tree
  if current then session.last = vim.fn.bufnr(current) end
end

function M.restore(root, tab)
  local session = M.open(root)
  local files = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if ordinary(buf, root) then files[api.nvim_buf_get_name(buf)] = buf end
  end
  local tree = layout.validate(session.layout, files)
  if tree then
    layout.restore(tree, tab, files)
    return true
  end
  local last = M.last(root)
  if last then api.nvim_set_current_buf(last) end
  return last ~= nil
end

local function write(session, files)
  local tmp = session.path .. "." .. vim.fn.getpid()
  local ok, reason = pcall(function()
    vim.fn.mkdir(directory, "p", 448)
    local current = session.last and api.nvim_buf_is_valid(session.last) and api.nvim_buf_get_name(session.last)
    local data = vim.json.encode({ files = files, current = vim.list_contains(files, current) and current or files[1],
      layout = session.layout, bookmarks = session.bookmarks, visits = session.visits })
    assert(vim.fn.writefile({ data }, tmp) == 0, "write failed")
    assert(vim.uv.fs_rename(tmp, session.path))
  end)
  if not ok then
    vim.uv.fs_unlink(tmp)
    vim.notify(session.path .. ": " .. tostring(reason), vim.log.levels.ERROR)
  end
  return ok
end

function M.flush(root)
  local inventories = {}
  for path in pairs(sessions) do if not root or root == path then inventories[path] = {} end end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
      local files = inventories[roots.for_buffer(buf)]
      local name = api.nvim_buf_get_name(buf)
      if files and vim.fn.filereadable(name) == 1 then table.insert(files, name) end
    end
  end
  local ok = true
  for path, files in pairs(inventories) do ok = write(sessions[path], files) and ok end
  return ok
end

function M.evict(root)
  sessions[root] = nil
end

return M
