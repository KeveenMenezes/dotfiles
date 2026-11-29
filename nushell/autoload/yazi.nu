# Navegar pelos arquivos sem sair do terminal (yazi/ nos dotfiles tem a config e os atalhos).

# y [pasta]: abre o yazi; ao sair com q o shell fica na pasta onde você parou (Q sai sem mudar)
def --env y [...args] {
    let tmp = (mktemp -t "yazi-cwd.XXXXXX")
    ^yazi ...$args --cwd-file $tmp
    let cwd = (open $tmp)
    if $cwd != "" and $cwd != $env.PWD {
        cd $cwd
    }
    rm -fp $tmp
}

# cpath [arquivo]: copia o caminho completo do arquivo (sem argumento, o da pasta atual)
def cpath [arquivo?: path] {
    let p = if $arquivo == null { $env.PWD } else { $arquivo | path expand }
    if not ($p | path exists) {
        error make { msg: $"não existe: ($p)" }
    }
    $p | ^pbcopy
    print $"copiado: ($p)"
}
