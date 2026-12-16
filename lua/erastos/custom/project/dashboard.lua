local api = vim.api
local config = require("erastos.custom.project.config")
local tasks = require("erastos.custom.project.tasks")
local run = require("erastos.custom.project.run")
local index = require("erastos.custom.project.index")
local workspace = require("erastos.custom.project.workspace")
local devicons = require("nvim-web-devicons")
local namespace = api.nvim_create_namespace("erastos_project_dashboard")
local M = {}

local function file_item(file, label, detail, action)
  local icon, hl = devicons.get_icon(vim.fs.basename(file), nil, { default = true })
  return { icon = icon, hl = hl, label = label, detail = detail, action = action }
end

local function sections(root, dir)
  local projects = { title = "Workspace" }
  local navigate = { title = "Navigate" }
  local marks = { title = "Bookmarks", empty = "No bookmarks yet" }
  local commands = { title = "Commands" }
  local recent = { title = "Recent files", empty = "No recent files" }
  local named = { title = "Tasks", empty = "No tasks found" }

  local function shortcut(group, icon, label, key, command, hl)
    table.insert(group, { icon = icon, label = label, key = key, action = vim.cmd[command], hl = hl })
  end
  shortcut(projects, "", "Switch project", "p", "ProjectSwitch")
  shortcut(projects, "", "Open projects", "o", "ProjectOpen")
  shortcut(projects, "", "Select package", "u", "ProjectSubproject")
  shortcut(projects, "", "Worktrees", "W", "ProjectWorktree")
  shortcut(projects, "", "Invalidate index", "I", "ProjectInvalidate")
  shortcut(projects, "", "Close project", "K", "ProjectClose", "DiagnosticError")
  shortcut(navigate, "", "Files", "f", "ProjectFiles")
  shortcut(navigate, "", "Buffers", "b", "ProjectBuffers")
  shortcut(navigate, "", "Grep", "g", "ProjectGrep")
  shortcut(navigate, "", "Replace", "s", "ProjectReplace")
  shortcut(navigate, "", "Explore in Oil", "e", "ProjectExplore")

  local function execute(entry)
    if entry then return function() run.execute(root, dir, entry) end end
  end
  local available = tasks.commands(dir)
  local function command(kind, icon, label, key)
    local entry = available[kind]
    table.insert(commands, { icon = icon, label = label, key = entry and key, action = execute(entry),
      detail = entry and run.display(entry) or "Unavailable", hl = "DiagnosticOk" })
  end
  command("build", "", "Build", "C")
  command("test", "", "Test", "t")
  command("run", "", "Run", "R")
  for _, entry in ipairs(tasks.list(dir)) do
    table.insert(named, file_item(entry.source, entry.label, run.display(entry), execute(entry)))
  end
  local bookmarks = require("erastos.custom.project.sessions").open(root).bookmarks
  local names = vim.tbl_keys(bookmarks)
  table.sort(names)
  for _, name in ipairs(names) do
    local mark = bookmarks[name]
    table.insert(marks, file_item(mark.file, name, vim.fs.basename(mark.file) .. ":" .. mark.line, function()
      require("erastos.custom.project.bookmarks").jump(root, name)
    end))
  end
  return { projects, navigate, marks }, { commands, recent, named }, recent
end

local function column(groups)
  local rows = {}
  for _, group in ipairs(groups) do
    if #rows > 0 then table.insert(rows, {}) end
    table.insert(rows, group)
    if #group == 0 then table.insert(rows, { empty = group.empty }) else vim.list_extend(rows, group) end
  end
  return rows
end

-- Layout uses display cells; highlights and cursor positions use byte offsets.
local function layout(view, width)
  local lines, highlights, cells = {}, {}, {}
  local wide = width >= 74
  local margin = width >= 50 and 3 or 1
  local edge = width - margin
  local split = wide and math.floor(width * 0.41) or edge
  local line, col = "", 0
  local function put(text, hl, limit)
    local room = (limit or edge) - col
    if room <= 0 then return end
    local size = vim.fn.strdisplaywidth(text)
    if size > room then
      text = vim.fn.strcharpart(text, 0, room - 1)
      while vim.fn.strdisplaywidth(text) >= room do text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1) end
      text = text .. "…"
      size = vim.fn.strdisplaywidth(text)
    end
    if hl then table.insert(highlights, { #lines, #line, { end_col = #line + #text, hl_group = hl } }) end
    line, col = line .. text, col + size
  end
  local function pad(target)
    if target > col then put(string.rep(" ", target - col)) end
  end
  local function newline()
    lines[#lines + 1], line, col = line, "", 0
  end
  newline()
  pad(margin)
  local branch = view.branch and "  " .. vim.fn.strtrans(view.branch) or ""
  local branch_col = edge - math.min(vim.fn.strdisplaywidth(branch), math.floor(width / 3))
  put("  " .. vim.fn.strtrans(view.name), "Title", branch_col - 2)
  if view.branch then pad(branch_col) put(branch, "DiagnosticOk") end
  newline()
  pad(margin)
  put(vim.fn.strtrans(view.path), "Comment")
  newline()
  pad(margin)
  put("  " .. vim.fn.strtrans(view.scope), "Special", math.max(margin + 9, edge - #view.kind - 24))
  put("   ·   ", "NonText")
  put(view.kind, "Type")
  put("   ·   ", "NonText")
  put(view.buffers, "Comment")
  newline()
  newline()

  local function cell(item, side, right)
    if not item then return end
    if item.title then
      put(item.title, "Title", right)
      if item.empty then put("  " .. #item, "Comment", right) end
      if right > col + 3 then put("  " .. string.rep("─", right - col - 2), "NonText") end
    elseif item.empty then
      put("  " .. item.empty, "Comment", right)
    elseif item.label then
      local start = #line
      local limit = item.key and right - 4 or right
      put("  " .. item.icon .. "  ", item.action and (item.hl or "Directory") or "Comment", limit)
      put(vim.fn.strtrans(item.label), not item.action and "Comment" or nil, limit)
      if item.detail and col + 3 < limit then put("  " .. vim.fn.strtrans(item.detail), "Comment", limit) end
      if item.key then pad(right - 2) put(item.key, "Special") end
      pad(right)
      if item.action then
        local row = #lines + 1
        cells[row] = cells[row] or {}
        cells[row][side] = { item = item, start = start, stop = #line, row = row }
      end
    end
  end

  local left, right = column(view.left), column(view.right)
  if not wide then
    table.insert(left, {})
    vim.list_extend(left, right)
    right = {}
  end
  for i = 1, math.max(#left, #right) do
    pad(margin)
    cell(left[i], 1, split)
    if right[i] then pad(split + 4) cell(right[i], 2, edge) end
    newline()
  end
  newline()
  return lines, highlights, cells, wide
end

function M.open(root, dir)
  local origin, tab = api.nvim_get_current_win(), api.nvim_get_current_tabpage()
  local count = #require("erastos.custom.project").buffers()
  local view = {
    name = config.read(root).name or vim.fs.basename(root), path = vim.fn.fnamemodify(root, ":~"),
    scope = dir == root and "Repository" or (config.read(dir).name or vim.fs.relpath(root, dir)),
    kind = config.detect(dir), buffers = count .. (count == 1 and " buffer" or " buffers"),
  }
  local recent
  view.left, view.right, recent = sections(root, dir)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win, cells, selected
  local function valid()
    return api.nvim_win_is_valid(win) and api.nvim_win_is_valid(origin) and api.nvim_get_current_tabpage() == tab
      and vim.w[origin].project_root == root and (vim.t[tab].project_root == root and vim.t[tab].project_scope or root) == dir
  end
  local function current()
    local pos = api.nvim_win_get_cursor(win)
    local row = cells[pos[1]] or {}
    local side = row[2] and pos[2] >= row[2].start and 2 or 1
    return row[side], side, pos[1]
  end
  local function highlight()
    local cell = current()
    if cell == selected then return end
    if selected then api.nvim_buf_del_extmark(buf, namespace, selected.mark) end
    selected = cell
    if cell then
      cell.mark = api.nvim_buf_set_extmark(buf, namespace, cell.row - 1, cell.start, {
        end_col = cell.stop, hl_group = "CursorLine", hl_mode = "combine",
        virt_text = { { "▎", "Special" } }, virt_text_pos = "overlay",
      })
    end
  end
  local function focus(cell)
    api.nvim_win_set_cursor(win, { cell.row, cell.start + 1 })
    highlight()
  end
  local function render()
    local width = math.max(1, math.min(104, vim.o.columns - 6))
    local lines, highlights, positions, wide = layout(view, width)
    local height = math.max(1, math.min(#lines, vim.o.lines - 5))
    local footer = wide and " h/l column   j/k move   Enter select   q close " or " Enter select   q close "
    local opts = {
      relative = "editor", style = "minimal", border = "rounded", title = " Project ",
      footer = footer, footer_pos = "right", width = width, height = height,
      row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2) - 1,
    }
    local target = selected and selected.item or view.left[1][1]
    cells, selected = positions, nil
    vim.bo[buf].modifiable, vim.bo[buf].readonly = true, false
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    for _, mark in ipairs(highlights) do api.nvim_buf_set_extmark(buf, namespace, mark[1], mark[2], mark[3]) end
    vim.bo[buf].modifiable, vim.bo[buf].readonly = false, true
    if win then
      api.nvim_win_set_config(win, opts)
    else
      win = api.nvim_open_win(buf, true, opts)
      vim.wo[win].wrap, vim.wo[win].sidescrolloff, vim.wo[win].scrolloff = false, 0, 2
    end
    for _, row in pairs(cells) do
      for _, cell in pairs(row) do if cell.item == target then return focus(cell) end end
    end
  end
  render()

  local function dismiss(action)
    local live = valid()
    api.nvim_win_close(win, false)
    if live then
      api.nvim_set_current_win(origin)
      if action then action() end
    end
  end
  local function map(key, fn) vim.keymap.set("n", key, fn, { buffer = buf, nowait = true }) end
  for _, key in ipairs({ "q", "<Esc>" }) do map(key, function() dismiss() end) end
  map("<CR>", function()
    local cell = current()
    if cell then dismiss(cell.item.action) end
  end)
  for _, row in pairs(cells) do
    for _, cell in pairs(row) do
      local item = cell.item
      if item.key then map(item.key, function() dismiss(item.action) end) end
    end
  end
  local function move(step)
    local _, side, row = current()
    local remaining = vim.v.count1
    for i = row + step, step > 0 and api.nvim_buf_line_count(buf) or 1, step do
      if cells[i] and cells[i][side] then
        remaining = remaining - 1
        if remaining == 0 then return focus(cells[i][side]) end
      end
    end
  end
  local function across(side)
    local _, _, row = current()
    for distance = 0, api.nvim_buf_line_count(buf) do
      for _, i in ipairs({ row + distance, row - distance }) do
        if cells[i] and cells[i][side] then return focus(cells[i][side]) end
      end
    end
  end
  for key, step in pairs({ j = 1, k = -1, ["<Down>"] = 1, ["<Up>"] = -1 }) do map(key, function() move(step) end) end
  for key, side in pairs({ h = 1, l = 2, ["<Left>"] = 1, ["<Right>"] = 2 }) do map(key, function() across(side) end) end
  api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = highlight })
  local resize = api.nvim_create_autocmd("VimResized", { callback = function() if valid() then render() end end })
  api.nvim_create_autocmd("BufWipeout", { buffer = buf, once = true, callback = function() api.nvim_del_autocmd(resize) end })

  require("erastos.custom.project.worktrees").list(root, function(trees)
    if not valid() then return end
    for _, tree in ipairs(trees) do
      if tree.path == root then view.branch = tree.ref render() break end
    end
  end, true)
  index.files(root, dir, function(files)
    if not valid() then return end
    local paths = index.recent(root, dir, files)
    for i = 1, math.min(#paths, 5) do
      local path = vim.fs.joinpath(dir, paths[i])
      local parent = vim.fs.dirname(paths[i])
      table.insert(recent, file_item(path, vim.fs.basename(path), parent ~= "." and parent or nil, function()
        if vim.fn.filereadable(path) == 0 then return vim.notify("Missing file: " .. path) end
        vim.cmd.edit(vim.fn.fnameescape(path))
      end))
    end
    if #recent > 0 then render() end
  end)
end

return M
