# Tema do terminal (comando `tema`): fzf com as cores do tema e bat/delta com o tema de sintaxe dele.
$env.FZF_DEFAULT_OPTS = ([
  "--color=fg:#d0caa6,bg:-1,hl:#7e9cd8,fg+:#ebe7cf,bg+:#454559,hl+:#7e9cd8"
  "--color=info:#727169,prompt:#9b988a,pointer:#7e9cd8,marker:#98bb6c,spinner:#9b988a"
  "--color=header:#8a8980,border:#363646,gutter:-1,query:#ebe7cf,label:#8a8980"
] | str join " ")
$env.BAT_THEME = "kanagawa"
