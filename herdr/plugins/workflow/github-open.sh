#!/usr/bin/env bash
# Opens the GitHub preview popup.
#   (no args)   clicked link (HERDR_PLUGIN_CLICKED_URL)
#   --current   PR of the focused pane's branch (cwd comes from the herdr context)
set -euo pipefail

herdr="${HERDR_BIN_PATH:-herdr}"
ctx="${HERDR_PLUGIN_CONTEXT_JSON:-}"
[[ -n $ctx ]] || ctx='{}'
args=(plugin pane open --plugin keveen.workflow --entrypoint github --focus)

if [[ ${1:-} == --current ]]; then
    cwd=$(jq -r '.focused_pane_cwd // .workspace_cwd // empty' <<<"$ctx" 2>/dev/null || true)
    [[ -n $cwd && -d $cwd ]] || cwd=$HOME
    # don't use --cwd: the pane command is relative to the plugin folder; the preview does the cd
    args+=(--env "GITHUB_MODE=current" --env "GITHUB_CWD=$cwd")
else
    url="${HERDR_PLUGIN_CLICKED_URL:-}"
    [[ -n $url ]] || { echo "no HERDR_PLUGIN_CLICKED_URL" >&2; exit 0; }
    args+=(--env "GITHUB_URL=$url")
fi

exec "$herdr" "${args[@]}"
