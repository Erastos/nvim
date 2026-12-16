local M = {}

-- Load the same icon provider as grep and buffers, only when a picker opens.
local devicons, utils
local colored = {}
local function load_icons()
  if devicons then return end
  utils = require("fzf-lua").utils
  devicons = require("fzf-lua.devicons")
  devicons.load()
end

function M.file_icon(file)
  load_icons()
  -- Let the provider resolve special filenames and compound extensions, but
  -- format each glyph/color pair only once, regardless of the number of paths.
  local icon, color = devicons.get_devicon(file)
  if not color then return icon end
  local colors = colored[icon]
  if not colors then
    colors = {}
    colored[icon] = colors
  end
  if not colors[color] then colors[color] = utils.ansi_from_rgb(color, icon) end
  return colors[color]
end

function M.choose(prompt, items, callback, label)
  if #items == 0 then return vim.notify("No " .. prompt:lower()) end
  callback = require("erastos.custom.project.workspace").guard(callback)
  local rows = {}
  for i, item in ipairs(items) do
    local text, icon = item, ""
    if label then text, icon = label(item) end
    rows[i] = i .. "  " .. icon .. "  " .. vim.fn.strtrans(text)
  end
  require("fzf-lua").fzf_exec(rows, {
    prompt = prompt .. "> ",
    fzf_opts = { ["--no-multi"] = true, ["--with-nth"] = "2.." },
    actions = { default = function(selected)
      local item = selected[1] and items[tonumber(selected[1]:match("^%d+"))]
      if item then callback(item) end
    end },
  })
end

-- Cache by the provider's rule, not by path: even a tree of unique filenames
-- only needs one formatted prefix per file type. Leave ambiguous names to fzf.
local function file_prefix(path, separator)
  load_icons()
  local function resolve(file) return M.file_icon(file) .. separator end
  local state = devicons.state()
  local icons = state and state.icons
  if not icons or icons.by_filetype or icons.by_filename_case_sensitive then return resolve end

  local prefixes = {}
  return function(file)
    local name = path.tail(file):lower()
    local ext = path.extension(name, true)
    if icons.by_filename[name] or (icons.ext_has_2part[ext] and name:find(".", 1, true) < #name - #ext) then
      return resolve(file)
    end
    local rule = icons.by_ext[ext] or false
    local prefix = prefixes[rule]
    if not prefix then
      prefix = resolve(file)
      prefixes[rule] = prefix
    end
    return prefix
  end
end

function M.files(dir, files)
  if #files == 0 then return vim.notify("No matching files") end
  local fzf = require("fzf-lua")
  -- fzf-lua recognizes its icon separator in both previews and file actions.
  local separator = fzf.utils.nbsp
  local function stream(_, write)
    local prefix = file_prefix(fzf.path, separator)
    -- Assemble raw fzf records directly, without allocating a decorated
    -- string per path and then joining the whole batch again in fzf-lua.
    local rows = require("string.buffer").new()
    local first, stopped = 1, false
    local function send()
      if stopped or first > #files then return end
      local last = math.min(first + 1023, #files)
      for i = first, last do
        local file = files[i]
        rows:put(prefix(file), file, "\0")
      end
      first = last + 1
      write(rows:get(), function(err)
        if err then
          stopped = true
        elseif last == #files then
          write(nil)
        elseif first <= #files then
          vim.schedule(send)
        end
      end)
    end
    -- Overlap formatting with pipe I/O, with at most two batches in flight.
    send()
    if first <= #files then vim.schedule(send) end
  end
  local function action(fn)
    return require("erastos.custom.project.workspace").guard(function(selected, opts)
      local live = vim.tbl_filter(function(row)
        local file = fzf.path.entry_to_file(row, opts).path
        return file and vim.fn.filereadable(file) == 1
      end, selected)
      if #live ~= #selected then vim.notify("Skipping missing files") end
      if #live > 0 then fn(live, opts) end
    end)
  end
  fzf.fzf_exec(stream, {
    cwd = dir, previewer = "builtin",
    fzf_opts = {
      ["--read0"] = true, ["--multi"] = true, ["--tiebreak"] = "index",
      ["--delimiter"] = separator, ["--nth"] = "2..",
    },
    actions = {
      enter = action(fzf.actions.file_edit_or_qf), ["ctrl-s"] = action(fzf.actions.file_split),
      ["ctrl-v"] = action(fzf.actions.file_vsplit), ["alt-q"] = action(fzf.actions.file_sel_to_qf),
    },
  })
end

function M.confirm(message)
  return vim.fn.confirm(message, "&Yes\n&Cancel", 2) == 1
end

return M
