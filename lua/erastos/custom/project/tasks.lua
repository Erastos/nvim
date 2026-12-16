local config = require("erastos.custom.project.config")
local M = {}

local function descriptor(source, bytes, name, cmd)
  return { label = vim.fs.basename(source) .. ": " .. name, source = source, bytes = bytes, cmd = cmd }
end

local function scripts(bytes)
  local data = vim.json.decode(bytes)
  assert(type(data) == "table" and not vim.islist(data), "expected package object")
  if data.scripts == nil then return {} end
  assert(type(data.scripts) == "table" and not vim.islist(data.scripts), "invalid scripts")
  local names = {}
  for name, script in pairs(data.scripts) do
    assert(config.name(name) and type(script) == "string", "invalid npm script")
    if not name:match("^%-") then names[name] = true end
  end
  return names
end

local literal = "^[%w_][%w_./%-]*$"
local function targets(bytes, id)
  if id == "node" then return scripts(bytes) end
  local names = {}
  for line in bytes:gmatch("[^\r\n]+") do
    if id == "make" and not line:match("^\t") then
      local lhs, rest = line:match("^%s*([^:#=]+):(.*)$")
      if lhs and not rest:match("^:*=") and not lhs:find("[$%%]") then
        for name in lhs:gmatch("%S+") do if name:match(literal) then names[name] = true end end
      end
    elseif id == "just" then
      local head, tail = line:match("^([%w][%w_./%-]*)([^:#]*):[^=]")
      if not head then head, tail = line:match("^([%w][%w_./%-]*)([^:#]*):$") end
      if head and (tail == "" or tail:match("^%s")) and not vim.list_contains({ "set", "import", "mod", "alias", "export" }, head) then
        names[head] = true
      end
    end
  end
  return names
end

local function source(dir, id)
  local path = config.source(dir, id)
  if not path then return end
  local bytes, err = config.bytes(path)
  if not bytes then vim.notify(err, vim.log.levels.WARN) return end
  local ok, names = pcall(targets, bytes, id)
  if not ok then vim.notify(path .. ": " .. tostring(names), vim.log.levels.WARN) return end
  return path, bytes, names
end

function M.list(dir)
  local opts, path, bytes = config.read(dir)
  local tasks = {}
  if opts.invalid then return tasks end
  for name, cmd in pairs(opts.tasks or {}) do table.insert(tasks, descriptor(path, bytes, name, cmd)) end
  for _, id in ipairs({ "node", "make", "just" }) do
    local file, contents, names = source(dir, id)
    for name in pairs(names or {}) do
      local cmd = id == "node" and { "npm", "run", name } or { id, name }
      table.insert(tasks, descriptor(file, contents, name, cmd))
    end
  end
  table.sort(tasks, function(a, b) return a.label < b.label end)
  return tasks
end

local function python(dir)
  if vim.fn.filereadable(vim.fs.joinpath(dir, "__main__.py")) == 1 then return { "python3", "__main__.py" } end
  local module
  for name, kind in vim.fs.dir(dir) do
    if kind == "directory" and name:match("^[%a_][%w_]*$")
      and vim.fn.filereadable(vim.fs.joinpath(dir, name, "__main__.py")) == 1 then
      if module then return end
      module = name
    end
  end
  if module then return { "python3", "-m", module } end
end

function M.commands(dir)
  local opts, path, bytes = config.read(dir)
  local commands = {}
  if opts.invalid then return commands, true end
  local id, marker = config.detect(dir)
  local contents, names
  if id == "node" then
    marker, contents, names = source(dir, id)
  elseif marker then
    local err
    contents, err = config.bytes(marker)
    if not contents then vim.notify(err, vim.log.levels.WARN) end
  end
  for _, kind in ipairs({ "build", "test", "run" }) do
    if opts[kind] then
      commands[kind] = descriptor(path, bytes, kind, opts[kind])
    elseif contents then
      local cmd = config.types[id][kind]
      if id == "python" and kind == "run" then cmd = python(dir) end
      if id == "node" and not names[kind == "run" and "start" or kind] then cmd = nil end
      if cmd then commands[kind] = descriptor(marker, contents, kind, cmd) end
    end
  end
  return commands
end

return M
