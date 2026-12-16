local config = require("erastos.custom.project.config")
local index = require("erastos.custom.project.index")
local picker = require("erastos.custom.project.picker")
local workspace = require("erastos.custom.project.workspace")
local M = {}

local rules = {}
function rules.go(dir, stem)
  local name = stem:match("^(.+)_test$")
  if name then return { dir .. name .. ".go" } end
  return { dir .. stem .. "_test.go" }, true
end

function rules.python(dir, stem)
  local name = stem:match("^test_(.+)$") or stem:match("^(.+)_test$")
  if name then
    local file = name .. ".py"
    if dir:match("^tests/") then
      local rel = dir:sub(7) .. file
      return { "src/" .. rel, rel, dir .. file }
    end
    return { dir .. file }
  end
  local test = "test_" .. stem .. ".py"
  return { "tests/" .. dir:gsub("^src/", "") .. test, dir .. test, dir .. stem .. "_test.py" }, true
end

function rules.elixir(dir, stem, ext)
  if ext == "ex" and dir:match("^lib/") then return { "test/" .. dir:sub(5) .. stem .. "_test.exs" }, true end
  local name = stem:match("^(.+)_test$")
  if ext == "exs" and dir:match("^test/") and name then return { "lib/" .. dir:sub(6) .. name .. ".ex" } end
end

function rules.rust(dir, stem)
  if dir:match("^src/") then return { "tests/" .. dir:sub(5) .. stem .. ".rs" }, true end
  if dir:match("^tests/") then return { "src/" .. dir:sub(7) .. stem .. ".rs" } end
end

function rules.node(dir, stem, ext)
  local name = stem:match("^(.+)%.spec$") or stem:match("^(.+)%.test$")
  if name then return { dir:gsub("__tests__/$", "") .. name .. "." .. ext } end
  local spec, test = stem .. ".spec." .. ext, stem .. ".test." .. ext
  return { dir .. spec, dir .. test, dir .. "__tests__/" .. spec, dir .. "__tests__/" .. test }, true
end

local function alternate(relative, files)
  local prefix = ""
  for _, file in ipairs(files) do
    local dir, name = file:match("^(.*/)([^/]+)$")
    if dir and #dir > #prefix and vim.startswith(relative, dir) and vim.list_contains(config.markers, name) then prefix = dir end
  end
  local dir, stem, ext = relative:sub(#prefix + 1):match("^(.-)([^/]+)%.([%w]+)$")
  if not ext then return {} end
  for id, spec in pairs(config.types) do
    if spec.alternate and vim.list_contains(spec.alternate, ext) then
      local paths, suggest = rules[id](dir, stem, ext)
      for i, file in ipairs(paths or {}) do paths[i] = prefix .. file end
      return paths or {}, suggest
    end
  end
  return {}
end

local function basename(file)
  return (vim.fs.basename(file):gsub("%.[^.]+$", ""))
end

function M.candidates(relative, files, mode)
  local wanted, matches, suggestion = {}, {}
  if mode == "related" then
    local stem = basename(relative)
    for _, file in ipairs(files) do if basename(file) == stem then wanted[file] = true end end
  else
    local paths, suggest = alternate(relative, files)
    for _, path in ipairs(paths) do wanted[path] = true end
    if suggest then suggestion = paths[1] end
  end
  for _, file in ipairs(files) do
    if file ~= relative and wanted[file] then
      matches[#matches + 1] = file
      wanted[file] = nil
    end
  end
  local dir = vim.fs.dirname(relative)
  table.sort(matches, function(a, b)
    local left, right = vim.fs.dirname(a) == dir, vim.fs.dirname(b) == dir
    if left ~= right then return left end
    return a < b
  end)
  if #matches == 0 then return matches, suggestion end
  return matches
end

local function creatable(dir, file)
  if vim.uv.fs_lstat(file) or not vim.fs.relpath(dir, file) then return false end
  local parent = vim.fs.dirname(file)
  while parent ~= dir do
    local stat = vim.uv.fs_lstat(parent)
    if stat and stat.type ~= "directory" then return false end
    for _, marker in ipairs(require("erastos.custom.project.roots").boundaries) do
      if vim.uv.fs_stat(vim.fs.joinpath(parent, marker)) then return false end
    end
    parent = vim.fs.dirname(parent)
  end
  return true
end

function M.open(root, dir, mode)
  local relative = vim.fs.relpath(dir, vim.api.nvim_buf_get_name(0))
  if not relative or vim.bo.buftype ~= "" then return vim.notify("Choose a file in the active scope") end
  index.files(root, dir, workspace.guard(function(files, patterns)
    local matches, suggestion = M.candidates(relative, files, mode)
    if #matches > 1 then return picker.files(dir, matches) end
    if #matches == 1 then
      local file = vim.fs.joinpath(dir, matches[1])
      if vim.fn.filereadable(file) == 1 then return vim.cmd.edit(vim.fn.fnameescape(file)) end
    elseif suggestion then
      local file = vim.fs.normalize(vim.fs.joinpath(dir, suggestion))
      if creatable(dir, file) and not index.excluded(vim.fs.relpath(root, file), patterns) then
        if not picker.confirm("Create test " .. suggestion .. "?") then return end
        if not creatable(dir, file) then return vim.notify("Test path changed") end
        vim.fn.mkdir(vim.fs.dirname(file), "p")
        return vim.cmd.edit(vim.fn.fnameescape(file))
      end
    end
    vim.notify("No " .. mode .. " file in scope")
  end))
end

return M
