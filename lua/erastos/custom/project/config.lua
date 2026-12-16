local M = { markers = {}, types = {} }

-- Ordered by detection priority. Task discovery can also query a single type.
local registry = {
  { id = "go", markers = { "go.work", "go.mod" }, alternate = { "go" },
    build = { "go", "build", "./..." }, test = { "go", "test", "./..." }, run = { "go", "run", "." } },
  { id = "rust", markers = { "Cargo.toml" }, alternate = { "rs" },
    build = { "cargo", "build" }, test = { "cargo", "test" }, run = { "cargo", "run" } },
  { id = "python", markers = { "pyproject.toml", "setup.py", "requirements.txt" }, alternate = { "py" },
    test = { "python3", "-m", "pytest" } },
  { id = "node", markers = { "package.json" }, alternate = { "js", "jsx", "ts", "tsx" },
    build = { "npm", "run", "build" }, test = { "npm", "test" }, run = { "npm", "start" } },
  { id = "elixir", markers = { "mix.exs" }, alternate = { "ex", "exs" },
    build = { "mix", "compile" }, test = { "mix", "test" }, run = { "mix", "run" } },
  { id = "nix", markers = { "flake.nix" },
    build = { "nix", "build" }, test = { "nix", "flake", "check" }, run = { "nix", "run" } },
  { id = "make", markers = { "GNUmakefile", "makefile", "Makefile" },
    build = { "make" }, test = { "make", "test" }, run = { "make", "run" } },
  { id = "just", markers = { "justfile", "Justfile", ".justfile" },
    build = { "just", "build" }, test = { "just", "test" }, run = { "just", "run" } },
}
for _, spec in ipairs(registry) do
  M.types[spec.id] = spec
  vim.list_extend(M.markers, spec.markers)
end
table.insert(M.markers, ".project.json")

function M.source(dir, id)
  for _, name in ipairs(M.types[id].markers) do
    local path = vim.fs.joinpath(dir, name)
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type == "file" then return path end
  end
end

function M.detect(dir)
  for _, spec in ipairs(registry) do
    local path = M.source(dir, spec.id)
    if path then return spec.id, path end
  end
  return "generic"
end

function M.bytes(path)
  local file, err = io.open(path, "rb")
  if not file then return nil, err end
  local bytes, reason = file:read("*a")
  file:close()
  return bytes, reason
end

function M.name(value)
  return type(value) == "string" and value:find("%S") and not value:find("%c")
end

local function command(value)
  return type(value) == "string" and value:find("%S") and not value:find("[%z\r\n]")
end

local function validate(data)
  assert(type(data) == "table" and not vim.islist(data), "expected an object")
  local opts = {}
  if data.name ~= nil then
    assert(M.name(data.name), "invalid name")
    opts.name = data.name
  end
  for _, kind in ipairs({ "build", "test", "run" }) do
    if data[kind] ~= nil then
      assert(command(data[kind]), "invalid " .. kind .. " command")
      opts[kind] = data[kind]
    end
  end
  if data.tasks ~= nil then
    assert(type(data.tasks) == "table" and not vim.islist(data.tasks), "tasks must be an object")
    for name, cmd in pairs(data.tasks) do assert(M.name(name) and command(cmd), "invalid task") end
    opts.tasks = data.tasks
  end
  if data.ignore ~= nil then
    assert(type(data.ignore) == "table" and vim.islist(data.ignore), "ignore must be an array")
    for _, glob in ipairs(data.ignore) do
      assert(M.name(glob) and not glob:match("^/") and not ("/" .. glob .. "/"):find("/../", 1, true)
        and not glob:gsub("%*%*/", ""):find("**", 1, true)
        and not glob:match("[^/]%*%*"), "invalid root-relative ignore glob")
    end
    opts.ignore = data.ignore
  end
  return opts
end

function M.read(dir)
  local path = vim.fs.joinpath(dir, ".project.json")
  local stat, _, code = vim.uv.fs_lstat(path)
  if code == "ENOENT" then return {} end
  local bytes, err
  if stat and stat.type == "link" then stat = vim.uv.fs_stat(path) end
  if stat and stat.type == "file" then bytes, err = M.bytes(path) end
  local ok, opts = pcall(function()
    assert(bytes, err or "not a readable file")
    return validate(vim.json.decode(bytes))
  end)
  if ok then return opts, path, bytes end
  vim.notify(path .. ": " .. tostring(opts), vim.log.levels.WARN)
  return { invalid = true }, path
end

return M
