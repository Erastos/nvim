return {
  "coffebar/neovim-project",
  lazy = false,
  priority = 100,
  opts = {
    projects = {
      "~/projects/*"
    },
    picker = {
      type = "fzf-lua",
    },
  },
  init = function()
    vim.opt.sessionoptions:append("globals")
    vim.api.nvim_create_autocmd("User", {
      pattern = "SessionLoadPost",
      callback = function()
        vim.schedule(function()
          if not require("neovim-project.project").in_session() then
            require("oil").open(vim.fn.getcwd())
          end
        end)
      end,
    })
  end,
  config = function(_, opts)
    require("neovim-project").setup(opts)
  end,
  dependencies = {
    { "nvim-lua/plenary.nvim" },
    -- optional picker
    { "ibhagwan/fzf-lua" },
    { "Shatur/neovim-session-manager" },
  }
}
