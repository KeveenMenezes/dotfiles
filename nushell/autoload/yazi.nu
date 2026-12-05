# Browse files without leaving the terminal (yazi/ in the dotfiles has the config and the keys).

# y [dir]: opens yazi; quitting with q leaves the shell in the folder you stopped at (Q quits without changing it)
def --env y [...args] {
    let tmp = (mktemp -t "yazi-cwd.XXXXXX")
    ^yazi ...$args --cwd-file $tmp
    let cwd = (open $tmp)
    if $cwd != "" and $cwd != $env.PWD {
        cd $cwd
    }
    rm -fp $tmp
}

# cpath [file]: copies the file's full path (no argument: the current folder's)
def cpath [file?: path] {
    let p = if $file == null { $env.PWD } else { $file | path expand }
    if not ($p | path exists) {
        error make { msg: $"does not exist: ($p)" }
    }
    $p | ^pbcopy
    print $"copied: ($p)"
}
