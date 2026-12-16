-- Persist only unranked paths and filesystem metadata. Project configuration,
-- package scopes and visit scores are applied afresh by index.lua.
local M = {}
local uv = vim.uv
local directory = vim.fs.joinpath(vim.fn.stdpath("cache"), "project-index")
local markers = vim.mpack.encode(require("erastos.custom.project.roots").boundaries)

local function path(root)
  return vim.fs.joinpath(directory, vim.fn.sha256(root) .. ".mpack")
end

-- The worker has its own Lua state. Keep disk I/O, directory validation and
-- merging off the editor thread. Check jobs only need a batch of stamps.
local function worker(root, mode, output, cache, markers_bytes, settings_bytes, request)
  local uv, pack = vim.uv, vim.mpack
  local plan = request and pack.decode(request)
  local stable = true
  local function stamp(file)
    local s = uv.fs_lstat(file)
    if not s then return false end
    -- Never persist a scan under a newer timestamp than the data rg saw.
    if plan and s.ctime.sec * 1e6 + s.ctime.nsec / 1000 >= plan.started then stable = false end
    return ("%s:%s:%d:%d:%d:%d"):format(s.dev, s.ino, s.mtime.sec, s.mtime.nsec, s.ctime.sec, s.ctime.nsec)
  end
  local function parent(dir) return dir:match("^(.+)/") or "" end
  local function absolute(dir) return dir == "" and root or root .. "/" .. dir end
  if mode == "check" then
    return pcall(function()
      for dir, old in pairs(pack.decode(output)) do
        if stamp(absolute(dir)) ~= old then return false end
      end
      return true
    end)
  end

  local settings = pack.decode(settings_bytes)
  local markers = {}
  for _, name in ipairs(pack.decode(markers_bytes)) do markers[name] = true end
  local ignores = { [".gitignore"] = true, [".ignore"] = true, [".rgignore"] = true }
  local function inside(dir, trees)
    while not trees[dir] do
      if dir == "" then return false end
      dir = parent(dir)
    end
    return true
  end
  local function relative(path)
    return type(path) == "string" and not path:find("\0", 1, true) and not path:match("^/")
      and not ("/" .. path .. "/"):find("/../", 1, true)
  end
  local function read()
    local file = io.open(cache, "rb")
    if not file then return end
    local bytes = file:read("*a")
    file:close()
    local s = pack.decode(bytes)
    if s.version == 1 and s.root == root and s.settings == settings_bytes and type(s.files) == "string"
      and type(s.dirs) == "table" and s.dirs[""] and type(s.rules) == "table"
      and type(s.boundaries) == "table" and type(s.unlisted) == "table" and not s.unlisted[""] then
      local count = 0
      for dir in pairs(s.dirs) do
        if not relative(dir) then return end
        count = count + 1
      end
      for dir in pairs(s.boundaries) do if not relative(dir) then return end end
      if not s.files:match("^/") and not s.files:find("\0/", 1, true) and not s.files:find("../", 1, true) then
        return s, count
      end
    end
  end
  -- A top-level file creation or rename need not invalidate every subtree.
  -- New directories and ignore files, however, may change the entire walk.
  local function root_files_only(saved)
    local entries = uv.fs_scandir(root)
    if not entries then return false end
    while true do
      local name, kind = uv.fs_scandir_next(entries)
      if not name then return true end
      if ignores[name] and not saved.rules[root .. "/" .. name] then return false end
      if kind == "directory" and not markers[name] and not saved.dirs[name] then return false end
    end
  end
  local function changed(saved, count)
    for file, old in pairs(saved.rules) do
      if stamp(file) ~= old then return { [""] = true } end
    end
    -- Only send directory stamps to the pool; paths and ignore data stay
    -- with the original request. Small trees cost less to check in place.
    if not mode and count >= 1024 then
      local parts, i = { {}, {}, {}, {} }, 1
      for dir, old in pairs(saved.dirs) do
        parts[i][dir] = old
        i = i % #parts + 1
      end
      for j, part in ipairs(parts) do parts[j] = pack.encode(part) end
      return nil, nil, parts
    end
    local dirty, root_only = {}, true
    for dir, old in pairs(saved.dirs) do
      if stamp(absolute(dir)) ~= old then
        if dir ~= "" then root_only = false end
        -- Explicit rg arguments can bypass ignore rules. Start at a known
        -- visible ancestor for an empty or previously ignored subtree.
        local target = dir
        while saved.unlisted[target] do target = parent(target) end
        dirty[target] = true
      end
    end
    for dir in pairs(dirty) do
      if dir ~= "" and inside(parent(dir), dirty) then dirty[dir] = nil end
    end
    return dirty, dirty[""] and root_only and root_files_only(saved)
  end

  -- The worker has no vim.gsplit. Search for literal NULs in both rg output
  -- (terminated) and the saved inventory (no final terminator).
  local function paths(bytes)
    local pos = 1
    return function()
      if pos > #bytes then return end
      local last = bytes:find("\0", pos, true) or #bytes + 1
      local file = bytes:sub(pos, last - 1)
      pos = last + 1
      return file
    end
  end

  local function refresh(saved, dirty, shallow)
    local full = dirty[""] and not shallow
    if shallow then
      saved.dirs[""] = stamp(root)
    elseif full then
      saved = { version = 1, root = root, settings = settings_bytes, dirs = {}, rules = {}, boundaries = {}, unlisted = {} }
      for _, file in ipairs(settings) do saved.rules[file] = stamp(file) end
    else
      for dir in pairs(saved.dirs) do
        if inside(dir, dirty) then
          saved.dirs[dir], saved.boundaries[dir], saved.unlisted[dir] = nil, nil, nil
        end
      end
    end
    local files, visible = {}, { [""] = true }
    for file in paths(output) do
      files[#files + 1] = file
      local dir = parent(file)
      while not visible[dir] do visible[dir], dir = true, parent(dir) end
    end
    local function walk(dir)
      local file = absolute(dir)
      local entries = uv.fs_scandir(file)
      if not entries then return end
      saved.dirs[dir] = stamp(file)
      if not visible[dir] then saved.unlisted[dir] = true end
      local children = {}
      while true do
        local name, kind = uv.fs_scandir_next(entries)
        if not name then break end
        if markers[name] then
          if dir ~= "" and (kind ~= "link" or uv.fs_stat(file .. "/" .. name)) then
            saved.boundaries[dir] = true
            return
          end
        elseif kind == "directory" then
          children[#children + 1] = dir == "" and name or dir .. "/" .. name
        elseif ignores[name] then
          local rule = file .. "/" .. name
          saved.rules[rule] = stamp(rule)
        end
      end
      -- Adding a first file changes only its immediate directory's timestamp.
      for _, child in ipairs(children) do walk(child) end
    end
    if not shallow then
      for dir in pairs(dirty) do walk(dir) end
    end
    if next(saved.boundaries) then
      local count = 0
      for _, file in ipairs(files) do
        if not inside(parent(file), saved.boundaries) then
          count = count + 1
          files[count] = file
        end
      end
      for i = count + 1, #files do files[i] = nil end
    end
    table.sort(files)
    if not full then
      local merged, i = {}, 1
      for file in paths(saved.files) do
        if (shallow and file:find("/", 1, true)) or (not shallow and not inside(parent(file), dirty)) then
          while files[i] and files[i] < file do merged[#merged + 1], i = files[i], i + 1 end
          merged[#merged + 1] = file
        end
      end
      for j = i, #files do merged[#merged + 1] = files[j] end
      files = merged
    end
    saved.files = table.concat(files, "\0")
    return saved
  end

  local function stage(saved)
    local bytes = pack.encode(saved)
    local fd, tmp = uv.fs_mkstemp(cache .. ".XXXXXX")
    if not fd then return end
    local written = uv.fs_write(fd, bytes, 0)
    uv.fs_close(fd)
    if written == #bytes then return tmp end
    uv.fs_unlink(tmp)
  end
  local function run()
    local saved, count
    if not plan or plan.shallow or not plan.dirty[""] then
      local ok, data, size = pcall(read)
      if ok then saved, count = data, size end
    end
    local temp, parts
    if not plan then
      local dirty, shallow
      if saved then dirty, shallow, parts = changed(saved, count) else dirty = { [""] = true } end
      if dirty and next(dirty) then
        local sec, usec = uv.gettimeofday()
        return "scan", pack.encode({ dirty = dirty, shallow = shallow, stamp = stamp(cache), started = sec * 1e6 + usec })
      end
    else
      if (plan.shallow or not plan.dirty[""]) and (not saved or stamp(cache) ~= plan.stamp) then return "retry" end
      saved = refresh(saved, plan.dirty, plan.shallow)
      if stable then temp = stage(saved) end
    end
    local boundaries = {}
    for dir in pairs(saved.boundaries) do boundaries[#boundaries + 1] = dir end
    if parts then return "validate", saved.files, pack.encode(boundaries), unpack(parts) end
    return "ready", saved.files, pack.encode(boundaries), temp
  end
  return pcall(run)
end

local function settings(root)
  local rules = { vim.fs.joinpath(root, ".git/info/exclude"), vim.fs.normalize("~/.gitconfig"),
    vim.fs.joinpath(vim.env.XDG_CONFIG_HOME or vim.fs.normalize("~/.config"), "git/ignore") }
  for parent in vim.fs.parents(root) do
    for _, name in ipairs({ ".gitignore", ".ignore", ".rgignore" }) do
      rules[#rules + 1] = vim.fs.joinpath(parent, name)
    end
  end
  if vim.env.RIPGREP_CONFIG_PATH then rules[#rules + 1] = vim.env.RIPGREP_CONFIG_PATH end
  return vim.mpack.encode(rules)
end

function M.remove(root)
  uv.fs_unlink(path(root))
end

function M.load(root, current, done, fail)
  local cache, rules = path(root), settings(root)
  local function queue(request, output, mode)
    local function validate(files, boundaries, ...)
      local remaining, clean = select("#", ...), true
      local job = uv.new_work(worker, vim.schedule_wrap(function(ok, same)
        if not current() then return end
        if not ok then return fail(same) end
        clean = clean and same
        remaining = remaining - 1
        if remaining ~= 0 then return end
        if clean then return done(files, boundaries) end
        -- Re-read the current cache and use the normal incremental planner
        -- to coalesce changed subtrees, including ignored and empty ones.
        queue(nil, nil, "plan")
      end))
      for i = 1, remaining do
        local part = select(i, ...)
        local queued, err = job:queue(root, "check", part)
        if not queued then return fail(err) end
      end
    end
    local function finish(ok, action, data, boundaries, ...)
      if action == "validate" then
        if current() then validate(data, boundaries, ...) end
        return
      end
      local tmp = ...
      if tmp and (not current() or not uv.fs_rename(tmp, cache)) then uv.fs_unlink(tmp) end
      if not current() then return end
      if not ok then return fail(action) end
      if action == "ready" then return done(data, boundaries) end
      if action == "retry" then return queue() end
      local plan = vim.mpack.decode(data)
      local cmd = { "rg", "--files", "--hidden", "--null", "-g", "!.git", "-g", "!.jj", "-g", "!.hg", "-g", "!.svn" }
      if plan.shallow then
        vim.list_extend(cmd, { "--max-depth", "1" })
      elseif not plan.dirty[""] then
        cmd[#cmd + 1] = "--"
        for dir in pairs(plan.dirty) do cmd[#cmd + 1] = dir end
      end
      local started, err = pcall(vim.system, cmd, { cwd = root }, vim.schedule_wrap(function(result)
        if not current() then return end
        if result.code ~= 0 and not (result.code == 1 and result.stdout == "" and result.stderr == "") then
          return fail(result.stderr or "rg failed")
        end
        -- A read-only cache must not prevent the in-memory picker from opening.
        pcall(vim.fn.mkdir, directory, "p", 448)
        queue(data, result.stdout)
      end))
      if not started then fail(tostring(err)) end
    end
    local job = uv.new_work(worker, vim.schedule_wrap(finish))
    local queued, err = job:queue(root, mode, output, cache, markers, rules, request)
    if not queued then fail(err) end
  end
  queue()
end

return M
