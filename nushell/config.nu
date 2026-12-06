# config.nu
#
# Installed by:
# version = "0.111.0"
#
# This file is used to override default Nushell settings, define
# (or import) custom commands, or run any other startup tasks.
# See https://www.nushell.sh/book/configuration.html
#
# Nushell sets "sensible defaults" for most configuration settings, 
# so your `config.nu` only needs to override these defaults if desired.
#
# You can open this file in your default editor using:
#     config nu
#
# You can also pretty-print and page through the documentation for configuration
# options using:
#     config nu --doc | nu-highlight | less -R

# Disable startup banner / ASCII art
$env.config.show_banner = false
$env.config.edit_mode = "vi"

# Colors (syntax highlighting of what you type, tables): they live in theme-colors.nu, which the `theme`
# command recolors and copies into autoload/zz-tema.nu together with fzf/bat. Shells already open pick up
# a theme switch at the next prompt: this hook re-sources zz-tema.nu whenever the file changes.
const tema_nu = ($nu.default-config-dir | path join autoload zz-tema.nu)
if ($tema_nu | path exists) {
    $env.__TEMA_MTIME = (ls $tema_nu | get 0.modified)
    $env.config.hooks.pre_prompt = ($env.config.hooks.pre_prompt? | default [] | append r#'
        const tema_nu = ($nu.default-config-dir | path join autoload zz-tema.nu)
        let m = (try { ls $tema_nu | get 0.modified } catch { null })
        if $m != null and $m != ($env.__TEMA_MTIME? | default null) {
            source $tema_nu
            $env.__TEMA_MTIME = $m
        }
    '#)
}

# Zoxide (z command)
source ~/.zoxide.nu
alias cd = z

