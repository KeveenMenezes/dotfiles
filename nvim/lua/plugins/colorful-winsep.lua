return {
  {
    "nvim-zh/colorful-winsep.nvim",
    event = { "WinLeave" },
    opts = {
      border = "bold",
      -- destaque do tema ativo (comando `tema`): o azul de cada tema
      highlight = (function()
        local ok, linhas = pcall(vim.fn.readfile, vim.fn.expand("~/.config/tema/atual"))
        local azul = { catppuccin = "#89b4fa", kanagawa = "#7e9cd8", gruvbox = "#83a598", zenwritten = "#8e8e8e" }
        return (ok and azul[linhas[1]]) or "#29b8db"
      end)(),
      indicator_for_2wins = {
        position = "center",
      },
      animate = {
        enabled = false,
      },
    },
  },
}
