# Tema do terminal (comando `tema`): fzf com as cores do tema e bat/delta com o tema de sintaxe dele.
$env.FZF_DEFAULT_OPTS = ([
  "--color=fg:#c9b997,bg:-1,hl:#84a598,fg+:#ebdbb2,bg+:#5a524d,hl+:#84a598"
  "--color=info:#857a6e,prompt:#a89984,pointer:#84a598,marker:#b8bb26,spinner:#a89984"
  "--color=header:#928374,border:#45403d,gutter:-1,query:#ebdbb2,label:#928374"
] | str join " ")
$env.BAT_THEME = "gruvbox"
