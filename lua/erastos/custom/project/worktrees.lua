local M = {}

local function parse(bytes)
  local trees, record = {}, {}
  for field in vim.gsplit(bytes, "\0", { plain = true }) do
    if field == "" then
      if record.worktree and not record.bare and not record.prunable and vim.fn.isdirectory(record.worktree) == 1 then
        record.path = vim.fs.normalize(record.worktree)
        record.ref = record.branch and record.branch:gsub("^refs/heads/", "") or (record.HEAD or ""):sub(1, 8)
        table.insert(trees, record)
      end
      record = {}
    else
      local key, value = field:match("^(%S+) ?(.*)$")
      record[key] = value
    end
  end
  return trees
end

function M.list(root, callback, quiet)
  local function fail(reason)
    if not quiet then vim.notify(reason, vim.log.levels.WARN) end
  end
  if vim.fn.executable("git") == 0 then return fail("Git not found") end
  local ok, err = pcall(vim.system, { "git", "-C", root, "worktree", "list", "--porcelain", "-z" }, {},
    vim.schedule_wrap(function(result)
      if result.code ~= 0 then return fail(result.stderr or "Could not list worktrees") end
      callback(parse(result.stdout))
    end))
  if not ok then fail(tostring(err)) end
end

return M
