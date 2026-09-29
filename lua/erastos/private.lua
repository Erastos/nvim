vim.g.private.module.path = "erastos.lua.private"

local private_path = vim.fn.expand(vim.g.private_var_path)
if vim.uv.fs_stat(private_path) then
  vim.g.private = require(private_path)
end
