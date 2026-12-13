#!/usr/bin/env bash
# Functions shared by `task` and task/epic.sh.
# Talks to herdr only through its CLI (JSON); no company-specific rules here.

TASK_HERDR="${HERDR_BIN_PATH:-herdr}"

die() { printf 'task: %s\n' "$*" >&2; exit 1; }
info() { printf '\033[38;2;41;184;219m▸\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[38;2;255;192;102m!\033[0m %s\n' "$*" >&2; }

in_herdr() { [[ ${HERDR_ENV:-} == 1 ]] || [[ -S ${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock} ]]; }

hj() { "$TASK_HERDR" "$@" 2>/dev/null; }

# ── workspaces / tabs / panes ────────────────────────────────────────────────
# a task's workspace may show its stage after the label ("6424 · inatividade · dev", "… · pr r2"): it still matches
LABEL_JQ='def labeled($l): . == $l or (startswith($l + " · ") and (.[($l | length) + 3:] | test("^((build|check|ship|plan|dev|review|test|docs|pr)( r[0-9]+)?|stage not set|paused)$")));'

# a task workspace: the new label ("8880 migracao-plataforma") or the old one ("8880 · migracao-plataforma[ · stage]")
TASK_WS_JQ='def task_ws($old; $new): (.label | labeled($old)) or .label == $new;'
# an epic's control workspace: "controller" in the epic's group (short name; the old long group too), or the old label
EPIC_WS_JQ='def epic_ws($old; $grp): .label == $old or (.label == "controller" and ((.group // "") == $grp or (.group // "") == $old));'

ws_find() { # label -> workspace_id
    hj workspace list | jq -r --arg l "$1" "$LABEL_JQ"' .result.workspaces[] | select(.label | labeled($l)) | .workspace_id' | head -1
}

ws_create() { # cwd label [group] -> "ws tab pane" (group: only on a herdr with workspace groups)
    local args=(workspace create --cwd "$1" --label "$2" --no-focus)
    [[ -n ${3:-} ]] && args+=(--group "$3")
    hj "${args[@]}" |
        jq -r '.result | "\(.workspace.workspace_id) \(.tab.tab_id) \(.root_pane.pane_id)"'
}

tab_create() { # ws cwd label -> "tab pane"
    hj tab create --workspace "$1" --cwd "$2" --label "$3" --no-focus |
        jq -r '.result | "\(.tab.tab_id) \(.root_pane.pane_id)"'
}

pane_split() { # pane right|down cwd [ratio] -> new pane id
    local args=(pane split --pane "$1" --direction "$2" --cwd "$3" --no-focus)
    [[ -n ${4:-} ]] && args+=(--ratio "$4")
    hj "${args[@]}" | jq -r '.result.pane.pane_id'
}

pane_label() { hj pane rename "$1" "$2" >/dev/null; }

# ── GitHub ───────────────────────────────────────────────────────────────────
gh_use_account_for() { # owner/repo: if the active gh account cannot see the repo, exports GH_TOKEN from another logged-in one
    local repo=$1 login token
    [[ -n ${GH_TOKEN:-} ]] && return 0
    gh api "repos/$repo" --silent >/dev/null 2>&1 && return 0
    while read -r login; do
        token=$(gh auth token --user "$login" 2>/dev/null) || continue
        if GH_TOKEN=$token gh api "repos/$repo" --silent >/dev/null 2>&1; then
            export GH_TOKEN=$token
            return 0
        fi
    done < <(gh auth status --json hosts --jq '.hosts["github.com"][] | select(.active | not) | .login' 2>/dev/null)
    return 0
}

# ── git ──────────────────────────────────────────────────────────────────────
git_main_of() { # path of a worktree -> path of the main repository
    git -C "$1" worktree list --porcelain 2>/dev/null | awk '/^worktree /{print substr($0, 10); exit}'
}

git_default_base() { # main repo -> origin's default branch (develop, main…)
    local b
    b=$(git -C "$1" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) && { echo "${b#origin/}"; return; }
    for b in develop main master; do
        git -C "$1" show-ref --verify --quiet "refs/remotes/origin/$b" && { echo "$b"; return; }
    done
    echo main
}

ticket_of() { # branch -> ticket (first 3- to 5-digit number between separators)
    sed -nE 's#(^|.*[/_-])([0-9]{3,5})([/_-].*|$)#\2#p' <<<"$1" | head -1
}

slugify() { # "Ação de Teste" -> acao-de-teste (NFD + strips marks; macOS iconv transliterates poorly)
    perl -CSA -MUnicode::Normalize -e '
        my $s = NFD(lc join(" ", @ARGV)); $s =~ s/\pM//g; $s =~ s/[^a-z0-9]+/-/g; $s =~ s/^-+|-+$//g;
        $s = substr($s, 0, 40); $s =~ s/-+$//; print $s' -- "$1"
}

# ── memory files ─────────────────────────────────────────────────────────────
TASK_MEMORY_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/memory.py"
# shellcheck source=baton.sh
source "${TASK_MEMORY_PY%/*}/baton.sh"
mem_log() { # TASK.md|EPIC.md text: a Log entry (the newest TASK_LOG_KEEP stay, older ones move to LOG.md)
    mem log "$1" "$2" || warn "could not write the log of $1"
}
