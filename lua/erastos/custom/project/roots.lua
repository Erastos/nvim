local config = require("erastos.custom.project.config")
local M = { boundaries = { ".projectile", ".git", ".jj", ".hg", ".svn" } }
local markers = { M.boundaries, config.markers }
local workspaces, owners = {}, {}
local discovered, scan
local skip = { node_modules = true, vendor = true, target = true, dist = true, build = true, __pycache__ = true }

function M.setup(entries)
  workspaces, owners, discovered, scan = entries, {}, nil, nil
end

function M.invalidate()
  owners = {}
end

-- Read uppercase globals only after ShaDa has been loaded.
local lists = {}
local recent, added, forgotten = "ERASTOS_PROJECTS", "ERASTOS_PROJECT_ADDED", "ERASTOS_PROJECT_FORGOTTEN"
local function list(key)
  lists[key] = lists[key] or vim.g[key] or {}
  return lists[key]
end

local function update(key, root, insert)
  local paths = list(key)
  if insert and paths[1] == root then return end
  local index = vim.fn.index(paths, root)
  if index >= 0 then table.remove(paths, index + 1) elseif not insert then return end
  if insert then table.insert(paths, 1, root) end
  if key == recent then paths[101] = nil end
  vim.g[key] = paths
end

function M.remember(root, explicit)
  if explicit then update(forgotten, root, false) end
  if not vim.list_contains(list(forgotten), root) then update(recent, root, true) end
end

function M.resolve(dir)
  return vim.fs.root(dir, markers) or dir
end

function M.add(dir)
  local root = M.resolve(dir)
  update(forgotten, root, false)
  update(added, root, true)
  M.invalidate()
end

function M.forget(root)
  update(recent, root, false)
  update(added, root, false)
  update(forgotten, root, true)
  M.invalidate()
end

function M.cleanup()
  local removed = {}
  for _, key in ipairs({ recent, added, forgotten }) do
    local paths = list(key)
    for i = #paths, 1, -1 do
      if vim.fn.isdirectory(paths[i]) == 0 then removed[table.remove(paths, i)] = true end
    end
    vim.g[key] = paths
  end
  M.invalidate()
  return vim.tbl_count(removed)
end

local function detect(dir)
  local root = vim.fs.root(dir, markers)
  if root then return root end
  for _, key in ipairs({ recent, added, forgotten }) do
    for _, path in ipairs(list(key)) do
      if (not root or #path > #root) and vim.fs.relpath(path, dir) then root = path end
    end
  end
  if root then return root end
  for _, base in ipairs(workspaces) do
    local rel = vim.fs.relpath(base.path, dir)
    if rel and rel ~= "." then return vim.fs.joinpath(base.path, rel:match("^[^/]+")) end
  end
end

function M.find(dir)
  dir = vim.fs.normalize(dir)
  if owners[dir] == nil then owners[dir] = detect(dir) or false end
  return owners[dir] or nil
end

function M.for_buffer(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or name == "" or name:find("://", 1, true) then return end
  return M.find(vim.fs.dirname(name))
end

function M.belongs(buf, root)
  if vim.bo[buf].buftype == "terminal" then return vim.b[buf].project_root == root end
  return M.for_buffer(buf) == root and vim.fs.relpath(root, vim.api.nvim_buf_get_name(buf)) ~= nil
end

function M.list(visited_only)
  local paths, seen = {}, {}
  for _, path in ipairs(list(forgotten)) do seen[path] = true end
  local function include(items)
    for _, path in ipairs(items) do
      if not seen[path] and vim.fn.isdirectory(path) == 1 then
        seen[path] = true
        paths[#paths + 1] = path
      end
    end
  end
  include(list(recent))
  if not visited_only then
    include(list(added))
    include(discovered or {})
  end
  return paths
end

local function marked(path)
  for _, group in ipairs(markers) do
    for _, name in ipairs(group) do
      if vim.uv.fs_stat(vim.fs.joinpath(path, name)) then return true end
    end
  end
end

local function walk(base, depth, found, first)
  local stat = vim.uv.fs_lstat(base)
  if not stat or stat.type ~= "directory" then return end
  for name, kind in vim.fs.dir(base) do
    coroutine.yield()
    if kind == "directory" and name:sub(1, 1) ~= "." and not skip[name] then
      local path = vim.fs.joinpath(base, name)
      local project = marked(path)
      if first or project then found[path] = true end
      if not project and depth > 1 then walk(path, depth - 1, found, false) end
    end
  end
end

function M.discover(callback, dir, refresh)
  if dir then
    if not vim.iter(workspaces):any(function(entry) return entry.path == dir and entry.depth >= 3 end) then
      table.insert(workspaces, { path = dir, depth = 3 })
    end
    refresh = true
  end
  if refresh then
    discovered, scan = nil, nil
    M.invalidate()
  end
  if discovered then return callback(M.list()) end
  if scan then table.insert(scan, callback) return end
  local waiting, found = { callback }, {}
  scan = waiting
  local worker = coroutine.create(function()
    for _, entry in ipairs(workspaces) do walk(entry.path, entry.depth, found, true) end
  end)
  local function batch()
    if scan ~= waiting then return end
    for _ = 1, 100 do
      local ok, err = coroutine.resume(worker)
      if not ok then vim.notify(err, vim.log.levels.WARN) end
      if coroutine.status(worker) == "dead" then
        scan, discovered = nil, vim.tbl_keys(found)
        table.sort(discovered)
        local paths = M.list()
        for _, cb in ipairs(waiting) do cb(paths) end
        return
      end
    end
    vim.schedule(batch)
  end
  vim.schedule(batch)
end

return M
