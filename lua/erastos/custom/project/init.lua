local roots = require("erastos.custom.project.roots")
local sessions = require("erastos.custom.project.sessions")
local run = require("erastos.custom.project.run")
local picker = require("erastos.custom.project.picker")
local worktrees = require("erastos.custom.project.worktrees")
local workspace = require("erastos.custom.project.workspace")
local bookmarks = require("erastos.custom.project.bookmarks")
local index = require("erastos.custom.project.index")
local api = vim.api
local M = {}

local function activate(root, buf, dir)
  local cwd = vim.fn.getcwd()
  if root then
    if not vim.w.project_root then vim.w.project_previous_cwd = cwd end
    vim.w.project_root = root
    if buf then
      workspace.enter(root)
      roots.remember(root)
      sessions.open(root).last = buf
    end
    dir = dir or root
    if vim.fn.getcwd() ~= dir then vim.cmd("lcd " .. vim.fn.fnameescape(dir)) end
  elseif vim.w.project_root then
    local previous = vim.w.project_previous_cwd
    if cwd == vim.w.project_root and previous and vim.fn.isdirectory(previous) == 1 then
      vim.cmd("lcd " .. vim.fn.fnameescape(previous))
    end
    vim.w.project_root = nil
    vim.w.project_previous_cwd = nil
  end
end

local last_file
local function follow_buffer(ev)
  if workspace.busy or ev.buf ~= api.nvim_get_current_buf() or vim.fn.win_gettype() ~= "" or vim.wo.previewwindow then return end
  local name = api.nvim_buf_get_name(ev.buf)
  if ev.event == "TabEnter" and vim.t.project_root then roots.remember(vim.t.project_root) end
  if vim.bo.buftype == "terminal" and vim.b.project_root then
    activate(vim.b.project_root, nil, vim.b.project_dir)
  elseif name:match("^oil://") then
    local dir = require("oil").get_current_dir(ev.buf)
    if dir then activate(roots.find(dir)) end
  elseif vim.bo.buftype == "" and name ~= "" and not name:find("://", 1, true) then
    local root = roots.for_buffer(ev.buf)
    if root and ev.event == "BufReadPost" then roots.remember(root, true) end
    activate(root, ev.buf)
    if ev.event == "BufEnter" and vim.bo.buflisted and last_file ~= ev.buf then
      last_file = ev.buf
      if root and vim.fn.filereadable(name) == 1 then index.visit(root, name) end
    end
  elseif vim.bo.buftype == "" and name == "" then
    if not vim.w.project_root then
      activate(vim.t.project_root or (ev.event == "VimEnter" and roots.find(vim.fn.getcwd()) or nil))
    end
    if vim.t.project_root then vim.b.project_workspace = vim.t.project_root end
  end
end

local function belongs(buf, root)
  return not root or roots.belongs(buf, root)
end

function M.visible(buf)
  return belongs(buf, vim.w.project_root)
end

function M.buffers()
  local root = vim.w.project_root
  return vim.tbl_filter(function(buf)
    return vim.bo[buf].buflisted and belongs(buf, root)
  end, api.nvim_list_bufs())
end

function M.cycle(direction)
  local list = M.buffers()
  if #list == 0 then return end
  local current = api.nvim_get_current_buf()
  local index = direction == 1 and 0 or 1
  for i, buf in ipairs(list) do
    if buf == current then
      index = i
      break
    end
  end
  api.nvim_set_current_buf(list[(index - 1 + direction * vim.v.count1) % #list + 1])
end

function M.delete(buffers)
  if type(buffers) == "number" then buffers = { buffers } end
  if #buffers == 0 then return end
  for _, buf in ipairs(buffers) do
    local reason = workspace.unsafe(buf, api.nvim_get_current_tabpage())
    if reason then return vim.notify(reason, vim.log.levels.WARN) end
  end
  require("bufdelete").bufdelete(buffers, false, M.buffers())
end

local function pick(provider)
  local root, dir = workspace.scope()
  local fzf = require("fzf-lua")
  if provider == "buffers" then
    return fzf.buffers({ filter = function(buf) return belongs(buf, root) end, actions = { ["ctrl-x"] = false } })
  end
  if not root then return fzf[provider]() end
  local current = api.nvim_buf_get_name(0)
  index.files(root, dir, workspace.guard(function(files, patterns)
    if provider == "oldfiles" then files = index.recent(root, dir, files, current) end
    if provider == "files" or provider == "oldfiles" then return picker.files(dir, files) end
    if #files == 0 then return vim.notify("No matching files") end
    -- fzf-lua shellescapes each search_paths entry itself.
    fzf[provider]({
      cwd = root, strip_cwd_prefix = true, file_ignore_patterns = vim.list_extend({}, patterns),
      rg_opts = "--column --line-number --no-heading --color=always --smart-case --max-columns=4096 "
        .. "--hidden -g '!.git' -g '!.jj' -g '!.hg' -g '!.svn' -e",
      search_paths = dir ~= root and { vim.fs.relpath(root, dir) } or nil,
    })
  end))
end

local function subproject(root)
  if vim.t.project_root ~= root then return vim.notify("Switch to the owning workspace first") end
  index.files(root, root, workspace.guard(function(files)
    picker.choose("Subprojects", index.packages(files), function(rel)
      vim.t.project_scope = rel ~= "." and vim.fs.joinpath(root, rel) or nil
      workspace.scope()
    end, function(rel) return rel, rel == "." and "" or "" end)
  end))
end

local function switch(root, startup)
  if vim.fn.isdirectory(root) ~= 1 then
    vim.notify("No such project directory: " .. root, vim.log.levels.WARN)
    return
  end
  root = roots.resolve(root)
  roots.remember(root, not startup)
  roots.invalidate()
  local shown = workspace.switch(root)
  if shown == nil then return end
  last_file = roots.for_buffer(0) == root and api.nvim_get_current_buf() or nil
  activate(root, last_file, vim.b.project_dir)
  if not shown then require("oil").open(root) end
end

local function directory(opts)
  local path = vim.fs.abspath(vim.fs.normalize(table.concat(opts.fargs, " ")))
  if vim.fn.isdirectory(path) == 1 then return path end
  vim.notify("No such project directory: " .. path, vim.log.levels.WARN)
end

local function select_project(opts)
  if #opts.fargs > 0 then
    local dir = directory(opts)
    if dir then switch(dir) end
    return
  end
  roots.discover(workspace.guard(function(paths) picker.choose("Projects", paths, switch) end))
end

local function project(callback)
  return function(opts)
    local root, dir = workspace.scope()
    if not root then return vim.notify("No active project") end
    callback(root, dir, opts)
  end
end

local function previous()
  for _, root in ipairs(roots.list(true)) do
    if root ~= vim.w.project_root then
      switch(root)
      return
    end
  end
  vim.notify("No other project found")
end

function M.setup(opts)
  local entries = (opts or {}).workspaces
  if entries == nil then entries = { { path = "~/projects", depth = 3 } } end
  local workspaces = {}
  if type(entries) ~= "table" or not vim.islist(entries) then
    vim.notify("Expected a list of project workspaces", vim.log.levels.WARN)
    entries = {}
  end
  for _, entry in ipairs(entries) do
    if type(entry) == "table" and type(entry.path) == "string" and entry.path:find("%S")
      and type(entry.depth) == "number" and entry.depth > 0 and entry.depth % 1 == 0 then
      table.insert(workspaces, { path = vim.fs.abspath(vim.fs.normalize(entry.path)), depth = entry.depth })
    else
      vim.notify("Skipping invalid project workspace: " .. vim.inspect(entry), vim.log.levels.WARN)
    end
  end
  roots.setup(workspaces)
  -- Register before LSP's FileType handlers. Changing cwd in BufReadPre
  -- would invalidate the relative filename Neovim is still reading.
  local group = api.nvim_create_augroup("erastos_project", { clear = true })
  api.nvim_create_autocmd({ "BufWritePost", "BufFilePost" }, { group = group, callback = function(ev)
    roots.invalidate()
    local root = roots.for_buffer(ev.buf)
    if ev.event == "BufFilePost" or vim.list_contains(require("erastos.custom.project.config").markers, vim.fs.basename(ev.file))
      or vim.list_contains(roots.boundaries, vim.fs.basename(ev.file)) then
      index.invalidate()
    elseif root then index.written(root, api.nvim_buf_get_name(ev.buf)) end
  end })
  api.nvim_create_autocmd("FocusGained", { group = group, callback = function() index.invalidate() end })
  api.nvim_create_autocmd("User", { group = group, pattern = "OilActionsPost", callback = function() index.invalidate() end })
  api.nvim_create_autocmd({ "FileType", "BufReadPost", "BufEnter", "BufFilePost", "WinEnter", "TabEnter" }, {
    group = group,
    callback = follow_buffer,
  })
  local stdin = false
  api.nvim_create_autocmd("StdinReadPre", { group = group, callback = function() stdin = true end })
  api.nvim_create_autocmd("VimEnter", {
    group = group,
    nested = true,
    callback = function(ev)
      follow_buffer(ev)
      -- Restore focus only on a blank launch, never over a file or stdin.
      if not stdin and vim.w.project_root and vim.fn.argc() == 0 and #api.nvim_list_tabpages() == 1 and workspace.blank() then
        switch(vim.w.project_root, true)
      end
    end,
  })
  workspace.events(group)

  local function action(key, name, desc, callback, opts)
    local command = "Project" .. name
    api.nvim_create_user_command(command, callback, vim.tbl_extend("force", { desc = desc }, opts or {}))
    if key then vim.keymap.set("n", "<leader>p" .. key, "<cmd>" .. command .. "<CR>", { desc = desc }) end
  end
  action("p", "Switch", "Switch project", select_project, { nargs = "*", complete = "dir" })
  action("l", "Previous", "Previous project", previous)
  action("q", "Open", "Switch open project", function() picker.choose("Open projects", workspace.list(), switch) end)
  action("k", "Close", "Close project buffers", project(workspace.close))
  action("m", "Bookmark", "Bookmark position", project(bookmarks.set))
  action("M", "Bookmarks", "Jump to bookmark", project(function(root) bookmarks.choose(root) end))
  action(nil, "BookmarkDelete", "Delete bookmark", project(function(root) bookmarks.choose(root, true) end))
  action("e", "Explore", "Explore project", project(function(_, dir) require("oil").open(dir) end))
  action(nil, "Discover", "Refresh project discovery", function(opts)
    local dir
    if #opts.fargs > 0 then
      dir = directory(opts)
      if not dir then return end
    end
    roots.discover(function(paths) vim.notify(#paths .. " known projects") end, dir, true)
  end, { nargs = "*", complete = "dir" })
  action(nil, "Add", "Add a project", function(opts)
    local dir = directory(opts)
    if dir then roots.add(dir) end
  end, { nargs = "+", complete = "dir" })
  action("D", "Forget", "Forget a project", function()
    roots.discover(workspace.guard(function(paths)
      picker.choose("Projects", paths, function(path)
        if picker.confirm("Forget " .. path .. "?") then roots.forget(path) end
      end)
    end))
  end)
  action(nil, "Cleanup", "Remove missing projects", function()
    vim.notify("Removed " .. roots.cleanup() .. " missing projects")
  end)
  action("W", "Worktree", "Switch Git worktree", project(function(root)
    worktrees.list(root, workspace.guard(function(trees)
      picker.choose("Other worktrees", vim.tbl_filter(function(tree) return tree.path ~= root end, trees),
        function(tree) switch(tree.path) end, function(tree) return tree.ref .. "  " .. tree.path, "" end)
    end))
  end))
  action("i", "Dashboard", "Project dashboard", project(function(root, dir)
    require("erastos.custom.project.dashboard").open(root, dir)
  end))
  action("u", "Subproject", "Select project package", project(subproject))
  action("a", "Alternate", "Toggle source and test", project(function(root, dir)
    require("erastos.custom.project.related").open(root, dir, "alternate")
  end))
  action("A", "Related", "Find related files", project(function(root, dir)
    require("erastos.custom.project.related").open(root, dir, "related")
  end))
  action(nil, "Invalidate", "Refresh project index", project(function(root) index.invalidate(root, true) end))
  action(nil, "GrepWord", "Grep word in project", function() pick("grep_cword") end)
  action("f", "Files", "Find project files", function() pick("files") end)
  action("b", "Buffers", "Find project buffers", function() pick("buffers") end)
  action("g", "Grep", "Grep project", function() pick("live_grep") end)
  action("s", "Replace", "Review project replacements", project(function(root, dir, opts)
    require("erastos.custom.project.replace").start(root, dir, opts)
  end), { bang = true })
  action("o", "Recent", "Recent project files", function() pick("oldfiles") end)
  action("d", "Root", "Show project root", project(function(root, dir)
    print(dir == root and root or root .. " (package: " .. dir .. ")")
  end))
  action("r", "Run", "Run saved file from root", function() run.buffer(vim.w.project_root or vim.fn.getcwd()) end)
  action("C", "Build", "Build project", project(function(root, dir) run.project(root, dir, "build") end))
  action("t", "Test", "Test project", project(function(root, dir) run.project(root, dir, "test") end))
  action("R", "RunProject", "Run project", project(function(root, dir) run.project(root, dir, "run") end))
  action("x", "Tasks", "Choose project task", project(run.tasks))
  action("c", "Command", "Run command in project scope", function(opts)
    local root, dir = workspace.scope()
    run.command(root or vim.fn.getcwd(), dir or vim.fn.getcwd(), opts.args)
  end, { nargs = "*", complete = "shellcmd" })
end

return M
