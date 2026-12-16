return {
  "famiu/bufdelete.nvim",
  lazy = false,
  config = function()
    local project = require("erastos.custom.project")
    vim.g.bufdelete_buf_filter = project.buffers
    vim.api.nvim_create_user_command("BdeleteRight", function()
      local current = vim.fn.bufnr("%")
      local bufs_right = vim.tbl_map(function(b)
        return b.bufnr
      end, vim.tbl_filter(function(b)
        return b.bufnr > current and vim.bo[b.bufnr].buftype == "" and project.visible(b.bufnr)
      end, vim.fn.getbufinfo({ buflisted = 1, bufloaded = 1 })))
      project.delete(bufs_right)
    end, {
      desc = "Delete Buffers to the Right of the Current Buffer",
    })
  end,

  keys = {
    { "<leader>bdd", "<cmd>Bdelete<CR>", desc = "Delete buffer (keep split)" },
    { "<leader>bdr", "<cmd>BdeleteRight<CR>", desc = "Delete buffers to the right (keep split)" },
  },
}
