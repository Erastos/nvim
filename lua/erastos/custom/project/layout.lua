local api = vim.api
local roots = require("erastos.custom.project.roots")
local M = {}

local function branch(kind, children)
  if #children < 2 then return children[1] end
  local width, height = 0, 0
  for _, child in ipairs(children) do
    width = kind == "row" and width + child.width or math.max(width, child.width)
    height = kind == "col" and height + child.height or math.max(height, child.height)
  end
  return { kind = kind, children = children, width = width, height = height }
end

function M.capture(tab, root)
  local current, last = api.nvim_tabpage_get_win(tab), vim.t[tab].project_win
  local fallback, active
  local function capture(tree)
    local kind, value = tree[1], tree[2]
    if kind ~= "leaf" then
      local children = {}
      for _, child in ipairs(value) do children[#children + 1] = capture(child) end
      return branch(kind, children)
    end
    local win = value
    local buf = api.nvim_win_get_buf(win)
    local file = api.nvim_buf_get_name(buf)
    if vim.fn.win_gettype(win) ~= "" or vim.wo[win].previewwindow or not vim.bo[buf].buflisted
      or vim.bo[buf].buftype ~= "" or not roots.belongs(buf, root) or vim.fn.filereadable(file) == 0 then return end
    local leaf = { kind = kind, file = file, width = api.nvim_win_get_width(win), height = api.nvim_win_get_height(win),
      view = api.nvim_win_call(win, vim.fn.winsaveview), active = false }
    if current == win then active = leaf end
    if last == win or not fallback then fallback = leaf end
    return leaf
  end
  local tree = capture(vim.fn.winlayout(api.nvim_tabpage_get_number(tab)))
  active = active or fallback
  if active then active.active = true end
  return tree, active and active.file
end

local function integer(n)
  return type(n) == "number" and n >= 0 and n % 1 == 0 and n <= 2147483647
end

-- Rebuild only the live subset; an individually deleted buffer stays deleted.
function M.validate(layout, files)
  local active, first, selected
  local function prune(node)
    assert(integer(node.width) and node.width > 0 and integer(node.height) and node.height > 0)
    if node.kind == "leaf" then
      assert(type(node.file) == "string" and type(node.active) == "boolean" and type(node.view) == "table")
      assert(integer(node.view.lnum) and integer(node.view.col))
      for _, n in pairs(node.view) do assert(integer(n)) end
      if node.active then assert(not active) active = true end
      if not files[node.file] then return end
      first = first or node
      if node.active then selected = node end
      return node
    end
    assert((node.kind == "row" or node.kind == "col") and vim.islist(node.children) and #node.children >= 2)
    local children = {}
    for _, child in ipairs(node.children) do children[#children + 1] = prune(child) end
    return branch(node.kind, children)
  end
  if not layout then return end
  local ok, tree = pcall(prune, layout)
  if not ok or not active then return end
  if first and not selected then first.active = true end
  return tree
end

function M.restore(tree, tab, files)
  local windows, leaves, active, small = {}, {}, nil, false
  local function build(node, win)
    windows[node] = win
    if node.kind == "leaf" then
      api.nvim_win_set_buf(win, files[node.file])
      table.insert(leaves, node)
      if node.active then active = win end
      return
    end
    local previous = win
    windows[node.children[1]] = win
    for i = 2, #node.children do
      local ok, peer = pcall(api.nvim_open_win, api.nvim_win_get_buf(win), false,
        { win = previous, split = node.kind == "row" and "right" or "below" })
      if not ok then small = true break end
      windows[node.children[i]], previous = peer, peer
    end
    for _, child in ipairs(node.children) do
      if windows[child] then build(child, windows[child]) end
    end
  end
  local function resize(node, width, height)
    if node.kind == "leaf" then return end
    local row = node.kind == "row"
    local size = row and "width" or "height"
    local set = row and api.nvim_win_set_width or api.nvim_win_set_height
    local remaining = (row and width or height) - #node.children + 1
    local weight = node[size]
    for i, child in ipairs(node.children) do
      local win = windows[child]
      if win then
        local amount = math.max(1, math.floor(remaining * child[size] / weight + 0.5))
        if i < #node.children then pcall(set, win, amount) end
        remaining, weight = remaining - amount, weight - child[size]
        resize(child, row and amount or width, row and height or amount)
      end
    end
  end
  local win = api.nvim_tabpage_get_win(tab)
  local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  build(tree, win)
  resize(tree, width, height)
  api.nvim_tabpage_set_win(tab, active or win)
  for _, leaf in ipairs(leaves) do
    api.nvim_win_call(windows[leaf], function()
      local view = vim.deepcopy(leaf.view)
      view.lnum = math.max(1, math.min(view.lnum, vim.fn.line("$")))
      view.topline = math.max(1, math.min(view.topline or 1, view.lnum))
      view.col = math.min(view.col, #vim.fn.getline(view.lnum))
      vim.fn.winrestview(view)
    end)
  end
  if small then vim.notify("Not enough room for all project splits; files remain listed", vim.log.levels.WARN) end
end

return M
