# Browse files without leaving the terminal (yazi/ in the dotfiles has the config and the keys).

# y [dir]: opens yazi; quitting with q leaves the shell in the folder you stopped at (Q quits without changing it).
# Enter on a file or folder closes yazi and opens nvim: in herdr, a file in the nvim already open in the same git
# worktree, else a new tab named after the folder (herdr/plugins/workflow/nvim-tab.sh); elsewhere, right here, in place of yazi.
def --env y [...args] {
    let tmp = (mktemp -t "yazi-cwd.XXXXXX")
    let chosen = (mktemp -t "yazi-chosen.XXXXXX")
    ^yazi ...$args --cwd-file $tmp --chooser-file $chosen
    let cwd = (open --raw $tmp)
    let files = (open --raw $chosen | lines | where $it != "")
    rm -fp $tmp $chosen
    if $cwd != "" and $cwd != $env.PWD {
        cd $cwd
    }
    if ($files | is-empty) { return }
    if ($env.HERDR_ENV? == "1") {
        ^($env.HOME | path join "dotfiles/herdr/plugins/workflow/nvim-tab.sh") ...$files
    } else if ($files | length) == 1 and ($files.0 | path type) == "dir" {
        cd $files.0
        ^nvim .
    } else {
        ^nvim ...$files
    }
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
