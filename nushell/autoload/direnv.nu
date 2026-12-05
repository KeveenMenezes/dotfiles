# direnv: loads/unloads .envrc. Runs before every prompt, so it also applies in the folder the pane opened in.
$env.config.hooks.pre_prompt = (
  $env.config.hooks.pre_prompt? | default [] | append {||
    if (which direnv | is-empty) { return }
    direnv export json | from json | default {} | load-env
    if 'ENV_CONVERSIONS' in $env and 'PATH' in $env.ENV_CONVERSIONS {
      $env.PATH = do $env.ENV_CONVERSIONS.PATH.from_string $env.PATH
    }
  }
)
