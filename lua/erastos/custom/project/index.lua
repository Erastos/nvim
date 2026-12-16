local roots = require("erastos.custom.project.roots")
local config = require("erastos.custom.project.config")
local inventory = require("erastos.custom.project.inventory")
local sessions = require("erastos.custom.project.sessions")
local M = {}
local cache = {}

function M.invalidate(root, force)
  if root then cache[root] = nil else cache = {} end
  if force then inventory.remove(root) end
  roots.invalidate()
end

-- An ordinary in-place save cannot change membership. New names and rule
-- files need revalidation; do not discard other projects' inventories.
function M.written(root, path)
  local entry = cache[root]
  local name = vim.fs.basename(path)
  if name == ".gitignore" or name == ".ignore" or name == ".rgignore" or name == ".project.json" then
    return M.invalidate(root)
  end
  if not entry or not entry.files then return M.invalidate(root) end
  local rel = vim.fs.relpath(root, path)
  local lo, hi = 1, #entry.files
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local file = entry.files[mid]
    if file == rel then return end
    if file < rel then lo = mid + 1 else hi = mid - 1 end
  end
  M.invalidate(root)
end

function M.visit(root, file)
  local visits = sessions.open(root).visits
  local visit = visits[file] or { count = 0 }
  visit.count, visit.last = visit.count + 1, os.time()
  visits[file] = visit
end

-- Both rg pickers and our file list match these Lua patterns in repo coordinates.
local function compile(patterns, dir, rules)
  local function append(prefix, glob)
    local pos = glob:find("**/", 1, true)
    local literal = pos and glob:sub(1, pos - 1) or glob
    local part = literal:gsub("[^*?]+", vim.pesc):gsub("%*", "[^/]*"):gsub("%?", "[^/]")
    prefix = prefix .. part
    if pos then
      append(prefix, glob:sub(pos + 3))
      append(prefix .. ".+/", glob:sub(pos + 3))
    else
      table.insert(patterns, prefix .. "$")
      table.insert(patterns, prefix .. "/")
    end
  end
  for _, glob in ipairs(rules or {}) do
    glob = glob:gsub("/$", "")
    if not glob:find("/", 1, true) then glob = "**/" .. glob end
    append("^" .. vim.pesc(dir), glob)
  end
end

function M.excluded(path, patterns)
  for _, pattern in ipairs(patterns) do if path:match(pattern) then return true end end
  return false
end

-- Yield between slices of Lua work and discard a superseded generation
-- before it can publish a partial index or invoke a stale picker.
local function batched(root, entry, work, done)
  local resume = coroutine.wrap(work)
  local function step()
    if cache[root] ~= entry then return end
    local files, patterns = resume()
    -- A chain of vim.schedule calls can drain in a single event-loop turn.
    if files then done(files, patterns) else vim.defer_fn(step, 0) end
  end
  step()
end

local function checkpoint(i)
  if i % 512 == 0 then coroutine.yield() end
end

local function populate(root, bytes, boundaries)
  local files, patterns = {}, {}
  compile(patterns, "", config.read(root).ignore)
  local i = 0
  for file in vim.gsplit(bytes, "\0", { plain = true }) do
    i = i + 1
    if file ~= "" and (#patterns == 0 or not M.excluded(file, patterns)) then files[#files + 1] = file end
    checkpoint(i)
  end
  -- Already pruned by the worker; only grep needs these additional patterns.
  for _, dir in ipairs(vim.mpack.decode(boundaries)) do
    patterns[#patterns + 1] = "^" .. vim.pesc(dir) .. "/"
  end
  local visits = sessions.open(root).visits
  for file in pairs(visits) do
    if vim.fn.filereadable(file) == 0 then visits[file] = nil end
    i = i + 1
    checkpoint(i)
  end
  return files, patterns
end

local function scoped(entry, root, dir)
  if dir == root then return entry end
  if entry.scopes[dir] then return entry.scopes[dir] end
  local prefix = vim.fs.relpath(root, dir) .. "/"
  local patterns = {}
  compile(patterns, prefix, config.read(dir).ignore)
  local scope = { files = {}, patterns = vim.list_extend(vim.list_extend({}, entry.patterns), patterns) }
  for i, file in ipairs(entry.files) do
    if vim.startswith(file, prefix) and not M.excluded(file, patterns) then
      table.insert(scope.files, file:sub(#prefix + 1))
    end
    checkpoint(i)
  end
  entry.scopes[dir] = scope
  return scope
end

local function ranked(files, dir, visits)
  if not next(visits) then return files end
  local now, scores, visited, count = os.time(), {}, {}, 0
  for file, visit in pairs(visits) do
    local rel = vim.fs.relpath(dir, file)
    if rel then scores[rel] = { visit.count / (1 + math.max(0, now - visit.last) / 86400), visit.last } end
    count = count + 1
    checkpoint(count)
  end
  for i, file in ipairs(files) do
    if scores[file] then table.insert(visited, file) end
    checkpoint(i)
  end
  if #visited == 0 then return files end
  table.sort(visited, function(a, b)
    local left, right = scores[a], scores[b]
    if left[1] ~= right[1] then return left[1] > right[1] end
    if left[2] ~= right[2] then return left[2] > right[2] end
    return a < b
  end)
  for i, file in ipairs(files) do
    if not scores[file] then table.insert(visited, file) end
    checkpoint(i)
  end
  return visited
end

function M.files(root, dir, callback)
  if not vim.fs.relpath(root, dir) then return end
  local function deliver(entry)
    batched(root, entry, function()
      local scope = scoped(entry, root, dir)
      return ranked(scope.files, dir, sessions.open(root).visits), scope.patterns
    end, callback)
  end
  local entry = cache[root]
  if entry then
    if entry.files then return deliver(entry) end
    table.insert(entry.pending, deliver)
    return
  end
  entry = { pending = { deliver }, scopes = {} }
  cache[root] = entry
  local function fail(err)
    cache[root] = nil
    vim.notify("Project index: " .. err, vim.log.levels.WARN)
  end
  local function ready(files, patterns)
    entry.files, entry.patterns = files, patterns
    local pending = entry.pending
    entry.pending = nil
    for _, cb in ipairs(pending) do cb(entry) end
  end
  inventory.load(root, function() return cache[root] == entry end, function(bytes, boundaries)
    batched(root, entry, function() return populate(root, bytes, boundaries) end, ready)
  end, fail)
end

function M.recent(root, dir, files, current)
  -- Only allocate paths for history candidates, not every indexed file.
  local visits = sessions.open(root).visits
  local oldfiles = vim.v.oldfiles
  local allowed, result = {}, {}
  local prefix = dir == "/" and "/" or dir .. "/"
  local function candidate(path)
    if path ~= current and vim.startswith(path, prefix) then
      allowed[path:sub(#prefix + 1)] = path
    end
  end
  for path in pairs(visits) do candidate(path) end
  for _, path in ipairs(oldfiles) do candidate(path) end
  if not next(allowed) then return result end
  local matched = {}
  for _, file in ipairs(files) do
    local path = allowed[file]
    if path then matched[path] = file end
  end
  local function add(path)
    if matched[path] then
      table.insert(result, matched[path])
      matched[path] = nil
    end
  end
  local paths = vim.tbl_keys(visits)
  table.sort(paths, function(a, b)
    if visits[a].last == visits[b].last then return a < b end
    return visits[a].last > visits[b].last
  end)
  for _, path in ipairs(paths) do add(path) end
  for _, path in ipairs(oldfiles) do add(path) end
  return result
end

function M.packages(files)
  local dirs = {}
  for _, file in ipairs(files) do
    if vim.list_contains(config.markers, vim.fs.basename(file)) then dirs[vim.fs.dirname(file)] = true end
  end
  dirs["."] = nil
  local choices = vim.tbl_keys(dirs)
  table.sort(choices)
  table.insert(choices, 1, ".")
  return choices
end

return M
