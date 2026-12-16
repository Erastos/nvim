local api = vim.api
local config = require("erastos.custom.project.config")
local index = require("erastos.custom.project.index")
local picker = require("erastos.custom.project.picker")
local workspace = require("erastos.custom.project.workspace")
local M = {}

local function text(bytes)
  if bytes:find("%z") then return false end
  local i = 1
  while true do
    i = bytes:find("[\128-\255]", i)
    if not i then return true end
    local a, b = bytes:byte(i, i + 1)
    if a < 194 or a > 244 or not b or (a == 224 and b < 160) or (a == 237 and b >= 160)
      or (a == 240 and b < 144) or (a == 244 and b >= 144) then return false end
    local n = a < 224 and 2 or a < 240 and 3 or 4
    for j = i + 1, i + n - 1 do
      local byte = bytes:byte(j)
      if not byte or byte < 128 or byte >= 192 then return false end
    end
    i = i + n
  end
end

local function identity(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat or stat.type ~= "file" or vim.uv.fs_realpath(path) ~= path or vim.fn.filereadable(path) == 0 then return end
  return table.concat({ stat.dev, stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, ":")
end

local function buffer(path)
  local buf = vim.fn.bufnr(path)
  if buf > 0 and api.nvim_buf_get_name(buf) == path then return buf end
  return -1
end

local function snapshot(path)
  local id = identity(path)
  if not id then return end
  local buf = buffer(path)
  if buf > 0 and api.nvim_buf_is_loaded(buf) then
    if vim.bo[buf].binary or vim.bo[buf].buftype ~= "" then return end
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    for _, line in ipairs(lines) do if line:find("\n", 1, true) or not text(line) then return end end
    return { path = path, id = id, buf = buf, tick = api.nvim_buf_get_changedtick(buf) }, lines
  end
  local bytes = config.bytes(path)
  if not bytes or not text(bytes) then return end
  local lines = vim.split(bytes:gsub("\r\n", "\n"), "\n", { plain = true })
  if #lines > 1 and lines[#lines] == "" then table.remove(lines) end
  return { path = path, id = id, hash = vim.fn.sha256(bytes) }, lines
end

local function expand(replacement, match)
  return (replacement:gsub("\\([0-9\\])", function(key)
    if key == "\\" then return "\\" end
    return key == "0" and match.text or match.submatches[tonumber(key)]
  end))
end

local function scan(dir, files, pattern, replacement, regex, callback)
  local matches, skipped, pos = {}, 0, 1
  local batch
  batch = workspace.guard(function()
    for _ = 1, 20 do
      local rel = files[pos]
      if not rel then
        if skipped > 0 then vim.notify(("Skipped %d binary, unreadable or linked files"):format(skipped)) end
        if #matches == 0 then return vim.notify("No matches") end
        return callback(matches)
      end
      pos = pos + 1
      local file, lines = snapshot(vim.fs.joinpath(dir, rel))
      if not file then
        skipped = skipped + 1
      else
        local ok, results = pcall(vim.fn.matchstrlist, lines, pattern, { submatches = true })
        if not ok then return vim.notify("Invalid search: " .. tostring(results), vim.log.levels.WARN) end
        for _, hit in ipairs(results) do
          if hit.text == "" then return vim.notify("Zero-width matches are not supported") end
          local after = regex and expand(replacement, hit) or replacement
          table.insert(matches, { file = file, rel = rel, row = hit.idx, col = hit.byteidx, before = hit.text,
            line = lines[hit.idx + 1], after = after })
        end
      end
    end
    vim.schedule(batch)
  end)
  vim.schedule(batch)
end

local function apply_file(file, edits)
  local path = file.path
  if identity(path) ~= file.id or vim.fn.filewritable(path) ~= 1 then return false end
  local buf = buffer(path)
  if file.buf then
    if buf ~= file.buf or not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= file.tick then return false end
  else
    local bytes = config.bytes(path)
    if not bytes or vim.fn.sha256(bytes) ~= file.hash then return false end
    if buf <= 0 then buf = vim.fn.bufadd(path) end
    if not api.nvim_buf_is_loaded(buf) then vim.fn.bufload(buf) end
    if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].modified or identity(path) ~= file.id then return false end
  end
  if vim.bo[buf].readonly or not vim.bo[buf].modifiable or vim.bo[buf].buftype ~= "" then return false end
  table.sort(edits, function(a, b)
    if a.row == b.row then return a.col > b.col end
    return a.row > b.row
  end)
  for _, edit in ipairs(edits) do
    if api.nvim_buf_get_lines(buf, edit.row, edit.row + 1, false)[1] ~= edit.line then return false end
  end
  vim.bo[buf].buflisted = true
  api.nvim_buf_call(buf, function()
    -- End any prior undo block without clearing the undo history.
    vim.cmd("let &l:undolevels = &l:undolevels")
    for i, edit in ipairs(edits) do
      if i > 1 then vim.cmd.undojoin() end
      api.nvim_buf_set_text(buf, edit.row, edit.col, edit.row, edit.col + #edit.before, { edit.after })
    end
  end)
  return true
end

local function apply(root, dir, groups)
  -- Recheck membership, including new ignores or nested repositories, after review.
  index.invalidate(root, true)
  index.files(root, dir, workspace.guard(function(files)
    local live, applied, skipped = {}, 0, 0
    for _, rel in ipairs(files) do live[rel] = true end
    for file, edits in pairs(groups) do
      local ok, changed = pcall(function() return live[edits[1].rel] and apply_file(file, edits) end)
      if ok and changed then
        applied = applied + #edits
      else
        skipped = skipped + #edits
        vim.notify("Skipped stale or unavailable file: " .. file.path .. (ok and "" or ": " .. tostring(changed)), vim.log.levels.WARN)
      end
    end
    vim.notify(("Applied %d replacements, skipped %d; buffers not written"):format(applied, skipped))
  end))
end

local function review(root, dir, matches)
  local rows = {}
  for i, edit in ipairs(matches) do
    local label = ("%s:%d:%d  %s → %s"):format(edit.rel, edit.row + 1, edit.col + 1, edit.before, edit.after)
    rows[i] = i .. "  " .. picker.file_icon(edit.rel) .. "  " .. vim.fn.strtrans(label)
  end
  require("fzf-lua").fzf_exec(rows, {
    prompt = "Tab toggle · Alt-A all · Enter review · Esc cancel> ",
    fzf_opts = { ["--multi"] = true, ["--bind"] = "alt-a:toggle-all" },
    actions = { default = workspace.guard(function(selected)
      local groups = {}
      for _, row in ipairs(selected) do
        local edit = matches[tonumber(row:match("^%d+"))]
        groups[edit.file] = groups[edit.file] or {}
        table.insert(groups[edit.file], edit)
      end
      if #selected > 0 and picker.confirm(("Replace %d matches in %d files?"):format(#selected, vim.tbl_count(groups))) then
        apply(root, dir, groups)
      end
    end) },
  })
end

function M.start(root, dir, opts)
  local regex = opts.bang
  vim.ui.input({ prompt = regex and "Vim regex: " or "Literal search: " }, workspace.guard(function(search)
    if not search then return end
    if search == "" then return vim.notify("Search cannot be empty") end
    local pattern = regex and "\\C" .. search or "\\C\\V" .. vim.fn.escape(search, "\\")
    local ok, hits = pcall(vim.fn.matchstrlist, { "" }, pattern)
    if not ok then return vim.notify("Invalid search: " .. tostring(hits), vim.log.levels.WARN) end
    if #hits > 0 then return vim.notify("Zero-width matches are not supported") end
    vim.ui.input({ prompt = "Replace with: " }, workspace.guard(function(replacement)
      if replacement == nil then return end
      if replacement:find("[%z\r\n]") or search:find("[%z\r\n]") then return vim.notify("Single-line replacements only") end
      index.files(root, dir, workspace.guard(function(files)
        scan(dir, files, pattern, replacement, regex, function(matches) review(root, dir, matches) end)
      end))
    end))
  end))
end

return M
