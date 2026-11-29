-- Active terminal theme (`theme` command, state in ~/.config/tema/atual): "prometheus", "catppuccin", "kanagawa", "gruvbox" or "zenwritten"
local function tema_atual()
  local ok, linhas = pcall(vim.fn.readfile, vim.fn.expand("~/.config/tema/atual"))
  return ok and linhas[1] or "prometheus"
end

local cores = {
  text = "#b6b6b6",
  subtext0 = "#969696",
  subtext1 = "#a4a4a4",
  -- accent in Prometheus blue (#29b8db) instead of the plugin's cyan #00d0ff, like the rest of the terminal
  sky = "#29b8db",
}
-- Catppuccin, Kanagawa, Gruvbox and Zenwritten use the official colorschemes; Prometheus uses promo-wiki.nvim
local esquema = ({ catppuccin = "catppuccin-mocha", kanagawa = "kanagawa-wave", gruvbox = "gruvbox", zenwritten = "zenwritten" })[tema_atual()] or "promo-wiki"

return {
  {
    "catppuccin/nvim",
    name = "catppuccin",
    opts = { flavour = "mocha", transparent_background = true, term_colors = true },
  },
  {
    "rebelot/kanagawa.nvim",
    lazy = true,
    opts = { theme = "wave", transparent = true, terminalColors = true },
  },
  {
    "ellisonleao/gruvbox.nvim",
    lazy = true,
    opts = { contrast = "", transparent_mode = true },
  },
  {
    "zenbones-theme/zenbones.nvim",
    dependencies = "rktjmp/lush.nvim",
    lazy = true,
    init = function()
      vim.g.zenwritten = { transparent_background = true }
      if esquema == "zenwritten" then
        vim.o.background = "dark"
      end
    end,
  },
  {
    "KeveenMenezes/promo-wiki.nvim",
    main = "promowiki",
    lazy = false,
    priority = 1000,
    opts = {
      transparent_background = true,
      terminal_colors = true,
      color_overrides = {
        all = cores,
      },
      highlight_overrides = {
        all = function(palette)
          return {
            LspReferenceRead = { bg = palette.surface2 },
            LspReferenceText = { bg = palette.surface2 },
            LspReferenceWrite = { bg = palette.overlay0 },
          }
        end,
      },
    },
  },
  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = esquema,
    },
  },
}
