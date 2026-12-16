return {
  "ibhagwan/fzf-lua",
  dependencies = { "nvim-tree/nvim-web-devicons" },
  keys = {
    { "<leader>ff", "<cmd>ProjectFiles<CR>", desc = "Find project files" },
    { "<leader>fr", "<cmd>ProjectRecent<CR>", desc = "Recent project files" },
    { "<leader>fs", "<cmd>ProjectGrep<CR>", desc = "Live grep project" },
    { "<leader>fc", "<cmd>ProjectGrepWord<CR>", desc = "Grep word under cursor" },
    { "<leader>fb", "<cmd>ProjectBuffers<CR>", desc = "Find project buffers" },
    { "<leader>fh", "<cmd>FzfLua help_tags<CR>", desc = "Help tags" },
    { "<leader>fd", "<cmd>FzfLua diagnostics_workspace<CR>", desc = "Workspace diagnostics" },
    { "<leader>fk", "<cmd>FzfLua keymaps<CR>", desc = "Find keymaps" },
    { "<leader>fg", "<cmd>FzfLua git_commits<CR>", desc = "Git commits" },
  },
  opts = {
    winopts = {
      height = 0.85,
      width = 0.80,
      preview = {
        layout = "horizontal",
        ratio = 0.5,
      },
    },
  },
}
