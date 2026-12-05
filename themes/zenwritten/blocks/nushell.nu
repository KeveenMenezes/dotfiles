# Tema do terminal (comando `tema`): fzf com as cores do tema e bat/delta com o tema de sintaxe dele.
$env.FZF_DEFAULT_OPTS = ([
  "--color=fg:#bbbbbb,bg:-1,hl:#a8a8a8,fg+:#d4d4d4,bg+:#404040,hl+:#a8a8a8"
  "--color=info:#6e6e6e,prompt:#8e8e8e,pointer:#a8a8a8,marker:#819b69,spinner:#8e8e8e"
  "--color=header:#828282,border:#303030,gutter:-1,query:#d4d4d4,label:#828282"
] | str join " ")
$env.BAT_THEME = "zenwritten"
