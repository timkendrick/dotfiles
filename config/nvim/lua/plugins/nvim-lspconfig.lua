local copilot_excluded_filetypes = {
  "markdown",
  "markdown.mdx",
  "text",
  "rst",
  "asciidoc",
  "org",
  "norg",
  "tex",
  "help",
}

return {
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        ["*"] = {
          keys = {
            { "<Leader>ck", vim.lsp.buf.hover, desc = "Lsp Hover" },
          },
        },
        copilot = {
          cmd_env = { GH_COPILOT_TOKEN = vim.env.GITHUB_COPILOT_OAUTH_REFRESH_TOKEN },
          root_markers = { { ".jj", ".git" } },
          root_dir = function(bufnr, on_dir)
            if vim.tbl_contains(copilot_excluded_filetypes, vim.bo[bufnr].filetype) then
              return
            end
            on_dir(vim.fs.root(bufnr, vim.lsp.config.copilot.root_markers))
          end,
        },
      },
    },
  },
}
