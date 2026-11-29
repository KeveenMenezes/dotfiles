# Tema do terminal (comando `tema`): fzf com as cores do tema e bat/delta com o tema de sintaxe dele.
$env.FZF_DEFAULT_OPTS = ([
  "--color=fg:#c4cce9,bg:-1,hl:#89b4fa,fg+:#dde3f8,bg+:#585b70,hl+:#89b4fa"
  "--color=info:#8a8fa8,prompt:#a6adc8,pointer:#89b4fa,marker:#a6e3a1,spinner:#a6adc8"
  "--color=header:#9399b2,border:#45475a,gutter:-1,query:#dde3f8,label:#9399b2"
] | str join " ")
$env.BAT_THEME = "catppuccin"
