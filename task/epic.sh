# shellcheck shell=bash
# Epics, spaces and role agents for bin/task (sourced after task/lib.sh and the config).
#
# Model: Epic → Task → roles. An epic is a folder TASK_ROOT/_epics/<id>/ with EPIC.md; a task folder's
# TASK.md points to it (`epic:`). Each epic is one herdr workspace: a "control" tab with the controller agent
# and one tab per task, where the role agents (implementer, tester, reviewer) live. Every role keeps one
# Claude session for good: its id is in the front matter (`session_<role>`), and the agent is started with
# `--session-id` the first time and `--resume` afterwards, in the task (or epic) folder.
#
# Spaces: "work" (TASK_ROOT, TASK_REPOS_DIR; epics from Azure Boards) and "personal" (TASK_PERSONAL_ROOT,
# TASK_PERSONAL_REPOS_DIR; epics are GitHub issues with sub-issues). Which Claude account and gh account
# apply comes from direnv in those folders, so agents only need the right working folder.

TASK_ROLES=(implementer tester reviewer)
TEMPLATES="$DOT/task/templates"
ROLES_DIR="$DOT/task/roles"
# The hooks a folder's .claude/settings.json runs: those of the home checkout (TASK_DOTFILES, ~/dotfiles) when it has
# them, else this checkout's. A task made or synced from a worktree of the dotfiles would otherwise point its hooks
# there, and they break once that worktree is removed (and `task hooks --apply` from it re-pointed every folder).
HOOK_DIR="${TASK_DOTFILES:-$HOME/dotfiles}/task/hooks"
[[ -f $HOOK_DIR/post-tool.sh && -f $HOOK_DIR/session-start.sh && -f $HOOK_DIR/stop-reminder.sh && -f $HOOK_DIR/note.sh &&
    -f $HOOK_DIR/agent-state.sh ]] ||
    HOOK_DIR="$DOT/task/hooks" # (note.sh: the hooks that read either layout, ADR 0007; agent-state.sh: baton ADR 0008)
HOOK_DIR=$(cd "$HOOK_DIR" && pwd)
SESSION_HOOK="$HOOK_DIR/session-start.sh"
STOP_HOOK="$HOOK_DIR/stop-reminder.sh" # task folders only (it does nothing elsewhere)
POST_HOOK="$HOOK_DIR/post-tool.sh"     # task folders only: automatic Log lines, TASK.md rotation / size check
STATE_HOOK="$HOOK_DIR/agent-state.sh"  # the agent's status for baton's registry (mux tmux / none)

WORK_ROOT=$TASK_ROOT
WORK_NOTES=${TASK_NOTES:-}
TASK_NOTES=$WORK_NOTES
WORK_REPOS=$TASK_REPOS_DIR
WORK_BRANCH_PREFIX=$TASK_BRANCH_PREFIX
TASK_SPACE=work

use_space() { # work|personal
    case $1 in
    personal)
        [[ -n ${TASK_PERSONAL_ROOT:-} ]] || die "configure TASK_PERSONAL_ROOT in $CONFIG"
        TASK_ROOT=$TASK_PERSONAL_ROOT TASK_REPOS_DIR=${TASK_PERSONAL_REPOS_DIR:-$HOME} TASK_SPACE=personal
        TASK_NOTES=${TASK_PERSONAL_NOTES:-}
        TASK_BRANCH_PREFIX=${TASK_PERSONAL_BRANCH_PREFIX:-feat}
        ;;
    *) TASK_ROOT=$WORK_ROOT TASK_NOTES=$WORK_NOTES TASK_REPOS_DIR=$WORK_REPOS TASK_SPACE=work TASK_BRANCH_PREFIX=$WORK_BRANCH_PREFIX ;;
    esac
}

all_spaces() { echo work; [[ -n ${TASK_PERSONAL_ROOT:-} ]] && echo personal; return 0; }
space_root() { if [[ $1 == personal ]]; then echo "$TASK_PERSONAL_ROOT"; else echo "$WORK_ROOT"; fi; }
space_notes() { if [[ $1 == personal ]]; then echo "${TASK_PERSONAL_NOTES:-}"; else echo "$WORK_NOTES"; fi; }

# ── where the notes are (ADR 0007 of baton) ──────────────────────────────────
# Two layouts live side by side while `task doctor migrate` moves the notes out: the old one keeps the note in the
# code folder (<root>/<id>/TASK.md, LOG.md, .task/, analises/; <root>/_epics/<id>/EPIC.md); with a notes vault
# (TASK_NOTES / TASK_PERSONAL_NOTES) a migrated task's note is <vault>/tasks/<id>/<id>.md, beside <id>.log.md,
# .task/ and analises/, and an epic's <vault>/epics/<id>/<id>.md. The code stays in <root>/<id> (task_dir) and
# <root>/_epics/<id> (epic_dir), the agents' working folders. The vault wins when both exist. Each helper takes an
# optional space (default: the current one).
task_md() { # id [space] -> the task's note: where it is, or where a new one goes (the vault when there is one)
    local r=$TASK_ROOT v=$TASK_NOTES
    [[ -n ${2:-} ]] && { r=$(space_root "$2"); v=$(space_notes "$2"); }
    if [[ -n $v && ( -f $v/tasks/$1/$1.md || ! -f $r/$1/TASK.md ) ]]; then echo "$v/tasks/$1/$1.md"; else echo "$r/$1/TASK.md"; fi
}
task_note_dir() { local f; f=$(task_md "$@"); echo "${f%/*}"; } # id [space] -> .task/, analises/ and the log
epic_md() { # id [space] -> the epic's note (same rule as task_md)
    local r=$TASK_ROOT v=$TASK_NOTES
    [[ -n ${2:-} ]] && { r=$(space_root "$2"); v=$(space_notes "$2"); }
    if [[ -n $v && ( -f $v/epics/$1/$1.md || ! -f $r/_epics/$1/EPIC.md ) ]]; then echo "$v/epics/$1/$1.md"; else echo "$r/_epics/$1/EPIC.md"; fi
}
epic_note_dir() { local f; f=$(epic_md "$@"); echo "${f%/*}"; }
task_ids() { # [space] -> ids of the space's tasks (the vault's first, then the old ones; a linked folder is an alias)
    local r=$TASK_ROOT v=$TASK_NOTES md id seen=" "
    [[ -n ${1:-} ]] && { r=$(space_root "$1"); v=$(space_notes "$1"); }
    if [[ -n $v ]]; then
        for md in "$v"/tasks/*/*.md; do
            id=${md%/*}; id=${id##*/}
            [[ $md == "$v/tasks/$id/$id.md" && -f $md ]] || continue
            seen+="$id "; echo "$id"
        done
    fi
    for md in "$r"/*/TASK.md; do
        [[ -f $md ]] || continue
        id=${md%/TASK.md}
        [[ -L $id ]] && continue
        id=${id##*/}; [[ $seen == *" $id "* ]] && continue
        echo "$id"
    done
}
task_mds() { local id; while read -r id; do [[ -n $id ]] && task_md "$id" "${1:-}"; done < <(task_ids "${1:-}"); } # [space]
epic_ids() { # [space] -> ids of the space's epics (the vault's first)
    local r=$TASK_ROOT v=$TASK_NOTES md id seen=" "
    [[ -n ${1:-} ]] && { r=$(space_root "$1"); v=$(space_notes "$1"); }
    if [[ -n $v ]]; then
        for md in "$v"/epics/*/*.md; do
            id=${md%/*}; id=${id##*/}
            [[ $md == "$v/epics/$id/$id.md" && -f $md ]] || continue
            seen+="$id "; echo "$id"
        done
    fi
    for md in "$r"/_epics/*/EPIC.md; do
        [[ -f $md ]] || continue
        id=${md%/EPIC.md}; id=${id##*/}; [[ $seen == *" $id "* ]] && continue
        echo "$id"
    done
}
epic_mds() { local id; while read -r id; do [[ -n $id ]] && epic_md "$id" "${1:-}"; done < <(epic_ids "${1:-}"); }
note_log() { # note -> its old-entries file (TASK.md/EPIC.md: LOG.md; <id>.md: <id>.log.md)
    case ${1##*/} in TASK.md | EPIC.md) echo "${1%/*}/LOG.md" ;; *) echo "${1%.md}.log.md" ;; esac
}
note_migrated() { [[ ${1##*/} != TASK.md && ${1##*/} != EPIC.md ]]; } # note -> 0 when it lives in a vault
note_at() { # folder -> the note it holds at that level, either layout: a task's or epic's code folder (its vault
    # note first), an old note's folder, or a vault note's folder; fails when none
    local x=$1 id=${1##*/} p=${1%/*} s r v
    for s in $(all_spaces); do
        r=$(space_root "$s") v=$(space_notes "$s")
        [[ -n $v ]] || continue
        if [[ $p == "$r" || $p == "$v/tasks" ]] && [[ -f $v/tasks/$id/$id.md ]]; then echo "$v/tasks/$id/$id.md"; return 0; fi
        if [[ $p == "$r/_epics" || $p == "$v/epics" ]] && [[ -f $v/epics/$id/$id.md ]]; then echo "$v/epics/$id/$id.md"; return 0; fi
    done
    [[ -f $x/TASK.md ]] && { echo "$x/TASK.md"; return 0; }
    [[ -f $x/EPIC.md ]] && { echo "$x/EPIC.md"; return 0; }
    return 1
}
note_is_epic() { [[ ${1##*/} == EPIC.md || ${1%/*/*} == */epics ]]; } # note -> 0 for an epic's
note_id() { local d=${1%/*}; echo "${d##*/}"; } # note -> its task or epic id (the folder's name in both layouts)

space_of_id() { # task id -> space that has it
    local s
    for s in $(all_spaces); do [[ -f $(task_md "$1" "$s") ]] && { echo "$s"; return 0; }; done
    return 0
}

space_of_path() { # path -> space whose task root, notes vault or repositories folder holds it (default work)
    if [[ -n ${TASK_PERSONAL_ROOT:-} && ($1 == "$TASK_PERSONAL_ROOT"* || $1 == "${TASK_PERSONAL_REPOS_DIR:-/nonexistent}"* ||
        ( -n ${TASK_PERSONAL_NOTES:-} && $1 == "$TASK_PERSONAL_NOTES"* )) ]]; then
        echo personal
    else
        echo work
    fi
}

# ── templates / small helpers ────────────────────────────────────────────────
render() { # template KEY=VALUE... -> stdout, replacing {{KEY}}
    local t=$1
    shift
    perl -e 'my $t = do { local $/; open my $f, "<", shift or die "$!"; <$f> };
             for (@ARGV) { my ($k, $v) = split /=/, $_, 2; $t =~ s/\{\{\Q$k\E\}\}/$v/g }
             print $t' "$t" "$@"
}

short_slug() { # text -> slug of at most 28 chars, cut at a word boundary
    local x
    x=$(slugify "$1")
    ((${#x} <= 28)) && { echo "$x"; return; }
    x=${x:0:29}
    echo "${x%-*}"
}

new_uuid() { uuidgen | tr '[:upper:]' '[:lower:]'; }

session_exists() { # uuid -> 0 if a Claude transcript with that id exists (sessions with no message are not saved)
    local d
    for d in ${TASK_CLAUDE_DIRS:-$HOME/.claude $HOME/.claude-wiipo}; do
        compgen -G "$d/projects/*/$1.jsonl" >/dev/null && return 0
    done
    return 1
}

role_short() { case $1 in implementer) echo impl ;; tester) echo test ;; reviewer) echo rev ;; controller) echo ctl ;; *) return 1 ;; esac; }

role_of() { # alias -> role
    case $1 in
    impl | implementer) echo implementer ;;
    test | tester) echo tester ;;
    rev | review | reviewer) echo reviewer ;;
    ctl | controller) echo controller ;;
    *) die "unknown role: $1 (implementer, tester, reviewer; controller)" ;;
    esac
}

section_first_line() { # file heading -> first non-empty line under "## heading" (pure bash: called per task on
    # every status/board/hub refresh; "non-empty" as awk's NF: something besides spaces and tabs)
    local line h="## $2" f=0
    while IFS= read -r line || [[ -n $line ]]; do
        if ((f == 0)); then [[ $line == "$h" ]] && f=1; continue; fi
        [[ $line == '## '* || $line == '<!-- auto:start'* ]] && return 0 # the generated block is not the agent's line
        if [[ $line == *[!$' \t']* ]]; then printf '%s\n' "$line"; return 0; fi
    done <"$1"
}

write_claude_settings() { # dir: the hooks (SessionStart brings the note in; Stop; PostToolUse). The same file in both
    # layouts: a vault note's folder goes to the agent as --add-dir (role_up), not permissions.additionalDirectories,
    # which would bring back Claude's trust prompt in every new task folder (ADR 0007)
    mkdir -p "$1/.claude"
    render_settings >"$1/.claude/settings.json"
}

render_settings() { # -> the folder's .claude/settings.json
    render "$TEMPLATES/settings.json" "HOOK=$SESSION_HOOK" "STOP_HOOK=$STOP_HOOK" "POST_HOOK=$POST_HOOK" "STATE_HOOK=$STATE_HOOK"
}

vault_claude() { # note: stdin (a rendered CLAUDE.md) -> stdout; for a vault note the @TASK.md / @EPIC.md import becomes
    # the line that names the note (baton store.VaultPointer): an import from outside the folder would ask for
    # approval in every new folder, so the SessionStart hook brings the note in instead
    if note_migrated "$1"; then
        perl -pe 'BEGIN { $n = shift } $_ = "The note is `$n` (in the notes vault, outside this folder): the SessionStart hook brings it in at\nevery start; read and edit it there.\n" if /^\@(TASK|EPIC)\.md$/' "$1"
    else cat; fi
}

# ── epics ────────────────────────────────────────────────────────────────────
epics_dir() { echo "$TASK_ROOT/_epics"; }
epic_dir() { echo "$TASK_ROOT/_epics/$1"; }

epic_find_by_ref() { # ref -> epic id in the current space
    local e
    while read -r -u 3 e; do
        [[ $(fm_get "$(epic_md "$e")" ref) == "$1" ]] && { echo "$e"; return 0; }
    done 3< <(epic_ids)
    return 0
}

space_of_epic() { # epic id -> space
    local s
    for s in $(all_spaces); do [[ -f $(epic_md "$1" "$s") ]] && { echo "$s"; return 0; }; done
    return 0
}

require_epic() { # epic id (or ref) -> switches space and sets EPIC (no subshell: the space must stick)
    local s e=$1 x
    s=$(space_of_epic "$e")
    if [[ -z $s ]]; then
        for x in $(all_spaces); do
            use_space "$x"
            e=$(epic_find_by_ref "$1")
            [[ -n $e ]] && { s=$x; break; }
        done
    fi
    [[ -n $s ]] || die "epic not found: $1 (task epic list)"
    use_space "$s"
    EPIC=$e
}

split_title() { # "[RC16] Taxas e Tarifas" -> "RC16<TAB>Taxas e Tarifas"
    if [[ $1 =~ ^\[([^]]+)\][[:space:]]*(.*)$ ]]; then
        printf '%s\t%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
        printf '%s\t%s\n' "${1%% *}" "$1"
    fi
}

epic_label() { # epic id -> herdr workspace label "SHORT · title"
    local md
    md="$(epic_md "$1")"
    printf '%s · %s' "$(fm_get "$md" short)" "$(fm_get "$md" title)"
}

epic_short() { # epic id -> its short name (the herdr group): "short" in EPIC.md, else the long label
    local s
    s=$(fm_get "$(epic_md "$1")" short)
    if [[ -n $s ]]; then printf '%s' "$s"; else epic_label "$1"; fi
}

epic_ws() { # epic id -> workspace id of its control workspace ("controller" in its group, or the old label)
    hj workspace list | jq -r --arg o "$(epic_label "$1")" --arg g "$(epic_short "$1")" "$EPIC_WS_JQ"' .result.workspaces[] | select(epic_ws($o; $g)) | .workspace_id' | head -1
}

epic_group_now() { # epic id -> the group new workspaces of the epic go to: the live control workspace's group, else
    # the short name (an epic not yet renamed by `task visual sync` keeps its long group until then)
    local ws g=""
    ws=$(epic_ws "$1")
    [[ -n $ws ]] && g=$(hj workspace get "$ws" | jq -r '.result.workspace.group // empty')
    if [[ -n $g ]]; then printf '%s' "$g"; else epic_short "$1"; fi
}

epic_create() { # id source ref short title -> creates the folder if missing
    local id=$1 d md
    d=$(epic_dir "$id")
    md=$(epic_md "$id") # the vault when there is one (ADR 0007)
    mkdir -p "$d" "${md%/*}"
    if [[ ! -f $md ]]; then
        render "$TEMPLATES/EPIC.md" "SOURCE=$2" "REF=$3" "SHORT=$4" "TITLE=${5//\"/\'}" \
            "DATE=$(date +%F)" "NOW=$(date '+%F %H:%M')" >"$md"
        # in the vault the Tasks block is a Bases view over the tasks' front matter (ADR 0008 in baton)
        [[ ${md##*/} == EPIC.md ]] || epic_tasks_view "$md"
        info "epic created: $id ($4 · $5)"
    fi
    render "$TEMPLATES/CLAUDE-epic.md" "LABEL=$4 · $5" | vault_claude "$md" >"$d/CLAUDE.md"
    write_claude_settings "$d"
}

loose_epic() { # the epic of tasks with no epic upstream
    epic_create 0-loose local - Loose "Tasks without an epic" >/dev/null 2>&1
    echo 0-loose
}

epic_tasks() { # epic id -> active task ids in it (current space)
    local md id
    while read -r -u 3 id; do md=$(task_md "$id")
        [[ $(fm_get "$md" epic) == "$1" ]] || continue
        case $(task_status "$md") in active | ativa) basename "$(dirname "$md")" ;; esac
    done 3< <(task_ids)
}

t_title() { local x; x=$(fm_get "$1" upstream_title); [[ -n $x ]] || x=$(fm_get "$1" title); echo "$x"; }

epic_tasks_view() { # epic note: its generated Tasks block becomes the Bases view (the same text as baton's
    # memory.EpicTasksView: templates/epic-tasks.base.md); a note without the block is left as it is
    grep -q '^<!-- tasks:start -->' "$1" || return 0
    awk -v vf="$TEMPLATES/epic-tasks.base.md" '
        /^<!-- tasks:start -->/ && !done {while ((getline l < vf) > 0) print l; skip=1; next}
        skip && /<!-- tasks:end -->/ {skip=0; done=1; next}
        !skip {print}' "$1" >"$1.tmp" && cat "$1.tmp" >"$1"
    rm -f "$1.tmp"
}

refresh_epic_block() { # epic id: rewrites the "Tasks" block of EPIC.md from the TASK.md files; an epic without the
    # block (in the vault: a Bases view, ADR 0008 in baton) has nothing to rewrite
    local e=$1 md list id t next st ext
    md="$(epic_md "$e")"
    [[ -f $md ]] || return 0
    grep -q '<!-- tasks:start -->' "$md" || return 0
    list=$(mktemp)
    while read -r t; do
        [[ $(fm_get "$t" epic) == "$e" ]] || continue
        id=$(note_id "$t")
        st=$(task_status "$t")
        [[ $st == ativa ]] && st=active
        [[ $st == encerrada ]] && st=closed
        ext=$(fm_get "$t" upstream_state)
        [[ -n $(fm_get "$t" parked) && $st != closed ]] && st="$st, parked"
        next=$(section_first_line "$t" "Next step" | cut -c1-110)
        printf -- '- `%s` %s%s — %s%s\n' "$id" "$st" "${ext:+ (${ext})}" "$(t_title "$t")" "${next:+ — next: $next}" >>"$list"
    done < <(task_mds)
    awk -v lf="$list" '
        /<!-- tasks:start -->/ {print; while ((getline l < lf) > 0) print l; skip=1; next}
        /<!-- tasks:end -->/ {skip=0}
        !skip {print}' "$md" >"$md.tmp" && { cmp -s "$md.tmp" "$md" || cat "$md.tmp" >"$md"; }
    rm -f "$md.tmp" "$list"
}

# A task whose work item / issue is finished upstream stops being "active" (no tab, no agents on epic open);
# its worktrees stay until `task close`.
mark_done_if_finished() { # TASK.md upstream-state: the stage becomes done (front matter; an older note without
    # one: status done)
    case $2 in Closed | Done | Removed | closed | CLOSED) ;; *) return 0 ;; esac
    case $(task_status "$1") in
    active | ativa)
        note_scan "$1"
        if ((NOTE_FM)); then fm_stage_write "$1" done; else fm_set "$1" status done; fi
        printf -- '- %s marked done: %s upstream\n' "$(date '+%F %H:%M')" "$2" >>"$1"
        warn "$(basename "$(dirname "$1")"): $2 upstream → stage done (task close $(basename "$(dirname "$1")") removes its worktrees)"
        ;;
    esac
}

# ── Azure Boards (work space; read-only) ─────────────────────────────────────
AZ_CACHE=""
az_cache_init() { [[ -n $AZ_CACHE ]] || { AZ_CACHE=$(mktemp -d); trap 'rm -rf "$AZ_CACHE"' EXIT; }; }
az_item() { # id -> work item JSON (cached for this run; call az_cache_init in the main shell first)
    az_cache_init
    local f="$AZ_CACHE/$1.json"
    if [[ ! -s $f ]]; then
        "${TASK_AZ:-az}" boards work-item show --id "$1" --expand relations -o json >"$f" 2>/dev/null || { rm -f "$f"; return 1; }
    fi
    cat "$f"
}

az_line() { # id -> "type<TAB>title<TAB>state<TAB>parent id"
    az_item "$1" | jq -r '[.fields["System.WorkItemType"], .fields["System.Title"], .fields["System.State"],
        ([.relations[]? | select(.rel == "System.LinkTypes.Hierarchy-Reverse") | .url | split("/")[-1]][0] // "")] | @tsv'
}

az_link_task() { # task id: finds the Azure epic above the task's ticket and links both
    local id=$1 md ticket cur type title state parent plabel="" e="" eid short etitle hops=0
    md="$(task_md "$id")"
    ticket=$(fm_get "$md" ticket)
    [[ $ticket =~ ^[0-9]+$ ]] || return 1
    IFS=$'\t' read -r type title state parent < <(az_line "$ticket") || { warn "$id: work item $ticket not readable in Azure"; return 1; }
    fm_set "$md" upstream_state "$state"
    mark_done_if_finished "$md" "$state"
    fm_set "$md" upstream_title "\"${title//\"/\'}\""
    cur=$parent
    while [[ -n $cur ]] && ((hops < 8)); do
        IFS=$'\t' read -r type title state parent < <(az_line "$cur") || break
        [[ -z $plabel ]] && plabel="$cur $type · $title"
        if [[ $type == Epic ]]; then e=$cur; break; fi
        cur=$parent
        hops=$((hops + 1))
    done
    [[ -n $plabel ]] && fm_set "$md" parent "\"${plabel//\"/\'}\""
    if [[ -z $e ]]; then
        eid=$(loose_epic)
    else
        eid=$(epic_find_by_ref "$e")
        if [[ -z $eid ]]; then
            IFS=$'\t' read -r short etitle < <(split_title "$title")
            eid="$e-$(short_slug "$etitle")"
            epic_create "$eid" azure "$e" "$short" "$etitle"
        fi
    fi
    fm_set "$md" epic "$eid"
    echo "$eid"
}

# ── GitHub (personal space) ──────────────────────────────────────────────────
gh_personal() { # gh with the personal account (direnv of the personal repositories folder)
    if [[ ${TASK_DIRENV:-1} == 1 ]] && command -v direnv >/dev/null; then
        (cd "${TASK_PERSONAL_REPOS_DIR:-$HOME}" && DIRENV_LOG_FORMAT= direnv exec . "${TASK_GH:-gh}" "$@")
    else
        "${TASK_GH:-gh}" "$@"
    fi
}

gh_space_of_owner() { # owner/repo -> the space whose gh account owns it: work for TASK_WORK_GH_ORGS, else personal
    [[ -n ${TASK_PERSONAL_ROOT:-} ]] || { echo work; return 0; }
    if [[ " ${TASK_WORK_GH_ORGS:-} " == *" ${1%%/*} "* ]]; then echo work; else echo personal; fi
}

space_of_repo() { # owner/repo -> the space a task on it belongs to: where it is cloned (personal first), else its owner's
    local r=${1#*/}
    [[ -n ${TASK_PERSONAL_ROOT:-} && -n ${TASK_PERSONAL_REPOS_DIR:-} && -d $TASK_PERSONAL_REPOS_DIR/$r/.git ]] && { echo personal; return 0; }
    [[ -d $WORK_REPOS/$r/.git ]] && { echo work; return 0; }
    gh_space_of_owner "$1"
}

gh_use_repo_account() { # owner/repo: exports the GH_TOKEN of the account that owns the repo (the direnv of its space's
    # folder), whatever folder this runs from; no probing. Without TASK_WORK_GH_ORGS, probes the logged-in accounts.
    local dir tok
    [[ -n ${TASK_WORK_GH_ORGS:-} ]] || { gh_use_account_for "$1"; return 0; }
    [[ ${TASK_DIRENV:-1} == 1 ]] && command -v direnv >/dev/null || return 0
    if [[ $(gh_space_of_owner "$1") == work ]]; then dir=$WORK_ROOT; else dir=${TASK_PERSONAL_REPOS_DIR:-$HOME}; fi
    tok=$(cd "$dir" && DIRENV_LOG_FORMAT= direnv exec . printenv GH_TOKEN 2>/dev/null) || tok=""
    if [[ -n $tok ]]; then export GH_TOKEN=$tok; else unset GH_TOKEN; fi
}

gh_require_issues() { # owner/repo: issues must be enabled (changing that is the user's call)
    [[ $(gh_personal api "repos/$1" --jq .has_issues 2>/dev/null) == true ]] ||
        die "$1 has issues disabled; enable them (gh repo edit $1 --enable-issues) and run again"
}

gh_issue_create() { # owner/repo title [label] -> number
    local args=(issue create --repo "$1" --title "$2" --body "Tracked with \`task\`.")
    [[ -n ${3:-} ]] && args+=(--label "$3")
    gh_personal "${args[@]}" | sed -nE 's#.*/issues/([0-9]+)$#\1#p'
}

gh_add_sub_issue() { # owner/repo parent-number child-owner/repo child-number
    local child_id
    child_id=$(gh_personal api "repos/$3/issues/$4" --jq .id) || die "issue not found: $3#$4"
    gh_personal api -X POST "repos/$1/issues/$2/sub_issues" -F "sub_issue_id=$child_id" >/dev/null
}

gh_sync_epic() { # epic id: copies the sub-issues' state into the tasks (upstream_state)
    local e=$1 ref repo n t ticket st key lab who
    ref=$(fm_get "$(epic_md "$e")" ref)
    repo=${ref%#*}
    n=${ref##*#}
    declare -A states=() labels=() assignees=()
    # fields split by \x1f: a tab is IFS whitespace and an empty labels field would collapse into the next one
    while IFS=$'\x1f' read -r key st lab who; do states[$key]=$st; labels[$key]=$lab; assignees[$key]=$who; done < <(
        gh_personal api "repos/$repo/issues/$n/sub_issues" --paginate \
            --jq '.[] | [(.repository_url | split("/") | .[-2:] | join("/")) + "#" + (.number | tostring), .state,
                ([.labels[]?.name] | join(",")), ([.assignees[]?.login] | join(","))] | join("\u001f")' 2>/dev/null)
    while read -r t; do
        [[ $(fm_get "$t" epic) == "$e" ]] || continue
        ticket=$(fm_get "$t" ticket)
        if [[ -n ${states[$ticket]:-} ]]; then
            fm_set "$t" upstream_state "${states[$ticket]}"
            fm_set "$t" upstream_labels "${labels[$ticket]:-}" # the epic board: label qa/test → test
            fm_set "$t" upstream_assignees "${assignees[$ticket]:-}" # assigned and open → in progress
            mark_done_if_finished "$t" "${states[$ticket]}"
        fi
    done < <(task_mds)
}

# ── herdr: epic workspace, task tabs, role agents ────────────────────────────
tab_find() { # ws label -> tab id
    hj tab list --workspace "$1" | jq -r --arg l "$2" '.result.tabs[] | select(.label == $l) | .tab_id' | head -1
}

tab_pane_labeled() { # tab label -> pane id
    hj pane list --workspace "${1%%:*}" | jq -r --arg t "$1" --arg l "$2" \
        '.result.panes[] | select(.tab_id == $t and .label == $l) | .pane_id' | head -1
}

tab_root_pane() { # tab -> first pane
    hj pane list --workspace "${1%%:*}" | jq -r --arg t "$1" '[.result.panes[] | select(.tab_id == $t)][0].pane_id // empty'
}

epic_workspace() { # epic id -> workspace id (creates it with the "control" tab)
    local e=$1 label ws tab pane
    label=$(epic_label "$e")
    ws=$(epic_ws "$e")
    if [[ -z $ws ]]; then
        if [[ $(layout_mode) == workspaces ]]; then # "controller" in the epic's group (the group names the epic)
            label=controller
            read -r ws tab pane < <(ws_create "$(epic_dir "$e")" controller "$(epic_short "$e")") || true
        else
            read -r ws tab pane < <(ws_create "$(epic_dir "$e")" "$label") || true
        fi
        [[ -n $ws && $ws != null ]] || die "herdr did not create the workspace (is the server running?)"
        hj tab rename "$tab" control >/dev/null
        pane_label "$pane" controller
        info "workspace: $label"
    fi
    visual_report_epic "$ws" # role=epic: the sidebar marks the controller with ◆ in the epic color
    echo "$ws"
}

task_tab() { task_up "$@"; } # task id -> "ws tab" (task/layout.sh: on demand, either layout)

agent_name_for() { # kind(task|epic) id role -> herdr agent name ([a-z][a-z0-9_-]{0,31})
    local key md
    if [[ $1 == epic ]]; then
        key=$(fm_get "$(epic_md "$2")" ref)
        key=${key##*/} # owner/repo#1 -> repo#1
        [[ $key == - || -z $key ]] && key=$2
        printf 'e%s-ctl' "$(slugify "$key" | cut -c1-24)"
    else
        md="$(task_md "$2")"
        key=$(fm_get "$md" ticket)
        key=${key##*/} # owner/repo#12 -> repo#12
        [[ -n $key ]] || key=$2
        printf 't%s-%s' "$(slugify "$key" | cut -c1-24)" "$(role_short "$3")"
    fi
}

agent_of_session() { # uuid -> "pane name" of the live agent running that Claude session
    hj agent list | jq -r --arg s "$1" '.result.agents[] | select(.agent_session.value == $s) | "\(.pane_id) \(.name // "")"' | head -1
}

role_pane() { # tab role -> pane for the role (existing, labeled, or a new split)
    local tab=$1 role=$2 p base
    p=$(tab_pane_labeled "$tab" "$role")
    [[ -n $p ]] && { echo "$p"; return; }
    case $role in
    implementer | controller | triage)
        # the tab's first pane, unless it already belongs to another role (e.g. the implementer pane was closed)
        p=$(tab_root_pane "$tab")
        if [[ -n $(hj pane get "$p" | jq -r '.result.pane.label // empty') ]]; then
            p=$(pane_split "$p" right "$PANE_CWD" 0.55)
            hj pane swap --source-pane "$p" --target-pane "$(tab_root_pane "$tab")" >/dev/null || true
        fi
        ;;
    tester | reviewer) p=$(tab_root_pane "$tab") ;; # their own stage tab (task_role_tab): its only pane, never a split
    docs) p=$(pane_split "$(tab_root_pane "$tab")" right "$PANE_CWD" 0.5) ;;
    infra)
        base=$(tab_pane_labeled "$tab" docs)
        if [[ -n $base ]]; then p=$(pane_split "$base" down "$PANE_CWD"); else p=$(pane_split "$(tab_root_pane "$tab")" right "$PANE_CWD" 0.5); fi
        ;;
    esac
    pane_label "$p" "$role"
    echo "$p"
}

role_up() { # kind(task|epic) id role [--focus] -> prints the herdr agent name once it is ready
    local kind=$1 id=$2 role=$3 focus=${4:-} md dir ws tab name uuid live="" pane="" model model_var label args=() out
    if [[ $kind == epic ]]; then
        dir=$(epic_dir "$id")
        md=$(epic_md "$id")
        ws=$(epic_workspace "$id")
        tab=$(tab_find "$ws" control)
        [[ -n $tab ]] || read -r tab _ < <(tab_create "$ws" "$dir" control)
    else
        dir=$(task_dir "$id")
        md=$(task_md "$id")
        read -r ws tab < <(task_role_tab "$id" "$role") || true
    fi
    [[ -n $tab ]] || die "no herdr tab for $kind $id ($role)"
    name=$(agent_name_for "$kind" "$id" "$role")
    uuid=$(fm_get "$md" "session_$role")
    if [[ -n $uuid ]]; then
        read -r pane live < <(agent_of_session "$uuid") || true
        if [[ -n $pane ]]; then
            [[ $live == "$name" ]] || hj agent rename "$pane" "$name" >/dev/null
            [[ $focus == --focus ]] && { hj workspace focus "$ws" >/dev/null; hj tab focus "$tab" >/dev/null; hj agent focus "$pane" >/dev/null || true; }
            echo "$name"
            return 0
        fi
    fi
    # the name may be held by an agent whose session changed (/clear): adopt its new session
    out=$(hj agent get "$name" | jq -r '.result.agent | "\(.pane_id) \(.agent_session.value // "")"' 2>/dev/null || true)
    if [[ -n $out && $out != "null "* ]]; then
        read -r pane live <<<"$out"
        if [[ -n $live && $live != "$uuid" ]]; then
            # keep the earlier sessions: task stats still attributes them to this role
            local prev
            prev=$(fm_get "$md" "previous_$role")
            [[ -n $uuid ]] && fm_set "$md" "previous_$role" "$uuid${prev:+,$prev}"
            fm_set "$md" "session_$role" "$live"
        fi
        echo "$name"
        return 0
    fi
    [[ -n $uuid ]] || { uuid=$(new_uuid); fm_set "$md" "session_$role" "$uuid"; }
    PANE_CWD=$dir
    pane=$(role_pane "$tab" "$role")
    [[ -n $pane && $pane != null ]] || die "could not get a pane for $role in $tab"
    case $kind in epic) label=$(epic_label "$id") ;; *) label=$(task_label "$id") ;; esac
    args=(--append-system-prompt-file "$ROLES_DIR/$role.md" -n "$label · $role")
    model_var="TASK_MODEL_$role"
    model=${!model_var:-}
    [[ -n $model ]] && args+=(--model "$model")
    model_var="TASK_EFFORT_$role"
    [[ -n ${!model_var:-} ]] && args+=(--effort "${!model_var}")
    # the standard 200k window (opus/sonnet run with 1M by default): auto-compaction + the TASK.md/EPIC.md the
    # SessionStart hook re-injects do the /clear's job. TASK_1M_<role>=1 keeps the 1M window for that role.
    model_var="TASK_1M_$role"
    [[ ${!model_var:-0} == 1 ]] || args+=(--settings "$ROLES_DIR/settings-200k.json")
    # a vault note's folder (ADR 0007): read and edited without a prompt. On the command line: in the folder's
    # settings (permissions.additionalDirectories) Claude would ask the trust question in every new task folder
    note_migrated "$md" && args+=(--add-dir "${md%/*}")
    if session_exists "$uuid"; then
        args+=(--resume "$uuid")
        info "$name: resuming session $uuid" >&2
    else
        args+=(--session-id "$uuid")
        info "$name: new session $uuid" >&2
    fi
    [[ $focus == --focus ]] && { hj workspace focus "$ws" >/dev/null; hj tab focus "$tab" >/dev/null; }
    # a pane that was just created is still loading its shell (direnv, prompt): retry while herdr says so
    local tries=0
    while ! out=$("$TASK_HERDR" agent start "$name" --kind "${TASK_AGENT_KIND:-claude}" --pane "$pane" --timeout 60000 -- "${args[@]}" 2>&1) &&
        grep -q 'not an available shell' <<<"$out" && ((tries++ < 40)); do
        sleep 0.25
    done
    if ! jq -e '.result.agent' <<<"$out" >/dev/null 2>&1; then
        if grep -q agent_not_ready <<<"$out"; then
            warn "$name is waiting in pane $pane (first time in this folder tree: accept the trust prompt once)"
            echo "$name"
            return 0
        fi
        die "could not start $name: $(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || echo "$out")"
    fi
    echo "$name"
}

# ── commands ─────────────────────────────────────────────────────────────────
cmd_agent() { # task-id|epic-id role [--focus]
    local id=${1:?usage: task agent <task-id|epic-id> [role] [--focus]} role=${2:-implementer} focus=${3:-}
    [[ $role == --focus ]] && { focus=--focus; role=implementer; }
    role=$(role_of "$role")
    # a task's role is baton's (Phase 5a); the controller stays here with epic open until the epic commands move
    if [[ $role != controller ]] && baton_on agent; then baton_run agent "$id" "$role" ${focus:+"$focus"}; return; fi
    if [[ $role == controller ]]; then
        require_epic "$id"
        role_up epic "$EPIC" controller "$focus"
    else
        require_task "$id"
        role_up task "$id" "$role" "$focus"
    fi
}

cmd_epic() {
    local sub=${1:-list}
    shift || true
    if [[ $sub =~ ^(list|ls|sync|new|close|relayout|__dir|__note)$ ]] && baton_on epic; then baton_run epic "$sub" "$@"; return; fi # Phase 5a
    if [[ $sub == open ]] && baton_on epic; then epic_open_baton "$@"; return; fi
    case $sub in
    list | ls) epic_list "$@" ;;
    open) epic_open "$@" ;;
    sync) epic_sync "$@" ;;
    new) epic_new "$@" ;;
    pick) epic_pick ;;
    relayout) if baton_on doctor; then baton_run doctor relayout "$@"; else epic_relayout "$@"; fi ;;
    close) epic_close "$@" ;;
    __dir) require_epic "$1"; epic_dir "$EPIC" ;;
    __note) require_epic "$1"; epic_md "$EPIC" ;;
    *) die "usage: task epic list|open|sync|new|pick|relayout|close" ;;
    esac
}

epic_list() { # [--json]
    local s md e rows=() ws_json
    ws_json=$(hj workspace list || echo '{}')
    for s in $(all_spaces); do
        use_space "$s"
        while read -r -u 3 e; do
            md=$(epic_md "$e")
            rows+=("$(jq -n --arg id "$e" --arg space "$s" --arg label "$(epic_label "$e")" --arg ref "$(fm_get "$md" ref)" \
                --arg short "$(epic_short "$e")" \
                --arg source "$(fm_get "$md" source)" --arg n "$(epic_tasks "$e" | grep -c . || true)" --argjson ws "$ws_json" "$EPIC_WS_JQ"'
                ($ws.result.workspaces // [] | map(select(epic_ws($label; $short))) | first) as $w |
                {id: $id, space: $space, label: $label, short: $short, ref: $ref, source: $source, tasks: ($n | tonumber),
                 workspace: ($w.workspace_id // null), agents: ($w.agent_status // null)}')")
        done 3< <(epic_ids)
    done
    if [[ ${1:-} == --json ]]; then
        printf '%s\n' "${rows[@]}" | jq -s '.'
    else
        printf '%s\n' "${rows[@]}" | jq -r -s '.[] | [(if .workspace then "●" else "○" end), .id, .label, "\(.tasks) tasks", .source + ":" + .ref] | @tsv' |
            column -t -s $'\t'
    fi
}

epic_open() { # epic [--agent] [--no-focus] [--no-board]: the control tab (a shell in the epic folder + the hub pane);
    # task tabs on demand. The controller is an agent on demand (planning, splitting, deciding): --agent, C in the
    # hub or task agent <epic> controller start it in the tab's left pane; the mechanical part is task watch's.
    local e ws name agent=0 focus=1 board=1 a
    require_epic "${1:?usage: task epic open <epic> [--agent] [--no-focus] [--no-board]}"
    e=$EPIC
    shift
    for a in "$@"; do case $a in --agent) agent=1 ;; --no-agent) ;; --no-focus) focus=0 ;; --no-board) board=0 ;; esac; done
    ws=$(epic_workspace "$e")
    if ((focus)); then
        hj workspace focus "$ws" >/dev/null || true
        hj tab focus "$(tab_find "$ws" control)" >/dev/null || true
    fi
    if ((agent)); then
        name=$(role_up epic "$e" controller) && info "controller: $name"
    fi
    ((board)) && hub_pane_up "$e" # the hub pane next to the controller: the epic by Azure/GitHub column
    autopark_epic "$e" 0
}

epic_open_baton() { # epic [--agent] …: the screen part in baton; the controller agent stays here until 5c
    local a agent=0 rest=() name
    for a in "$@"; do if [[ $a == --agent ]]; then agent=1; else rest+=("$a"); fi; done
    baton_run epic open "${rest[@]}" || return
    if ((agent)); then
        require_epic "$1"
        name=$(role_up epic "$EPIC" controller) && info "controller: $name"
    fi
}

epic_sync() { # [--all | task-id...]: links tasks to their epics and refreshes the EPIC.md task lists
    local ids=() s md id e epics=()
    az_cache_init
    if [[ ${1:-} == --all || $# -eq 0 ]]; then
        for s in $(all_spaces); do
            use_space "$s"
            while read -r -u 3 id; do ids+=("$s:$id"); done 3< <(task_ids)
        done
    else
        for id in "$@"; do ids+=("$(space_of_id "$id"):$id"); done
    fi
    for id in "${ids[@]}"; do
        s=${id%%:*}
        id=${id#*:}
        [[ -n $s ]] || { warn "task not found: $id"; continue; }
        use_space "$s"
        md="$(task_md "$id")"
        upgrade_task_md "$id"
        e=$(fm_get "$md" epic)
        if [[ $s == work && $(fm_get "$md" ticket) =~ ^[0-9]+$ ]]; then
            e=$(az_link_task "$id") || e=$(fm_get "$md" epic)
        fi
        if [[ -z $e ]]; then e=$(loose_epic); fm_set "$md" epic "$e"; fi
        write_task_claude_md "$id"
        epics+=("$s:$e")
        info "$id → $e"
    done
    for e in $(printf '%s\n' "${epics[@]}" | sort -u); do
        use_space "${e%%:*}"
        e=${e#*:}
        [[ $(fm_get "$(epic_md "$e")" source) == github ]] && gh_sync_epic "$e"
        refresh_epic_block "$e"
        [[ ${TASK_NO_AUTOPARK:-} == 1 ]] || autopark_epic "$e" 0
    done
}

epic_new() { # --github owner/repo "title" [--short S] | --local "title" [--short S] | --azure <epic work-item id>
    # (no arguments, with a terminal: a wizard asks which kind and the fields)
    local repo="" title="" short="" az="" n id type state parent etitle kind
    if (($# == 0)) && [[ -t 0 ]]; then # the wizard
        read -rp "epic kind — [g]ithub repo + title, [l]ocal, [a]zure epic by work-item id: " kind </dev/tty
        case $kind in
        g*) read -rp "owner/repo: " repo </dev/tty; read -rp "title: " title </dev/tty ;;
        a*) read -rp "Azure epic work-item id: " az </dev/tty ;;
        *) read -rp "title: " title </dev/tty ;;
        esac
        read -rp "short name (empty: automatic): " short </dev/tty
    fi
    while (($#)); do
        case $1 in
        --github) repo=$2; shift 2 ;;
        --azure) az=$2; shift 2 ;;
        --local) shift ;;
        --short) short=$2; shift 2 ;;
        *) title=$1; shift ;;
        esac
    done
    if [[ -n $az ]]; then # an Azure epic by its work-item id (work space)
        use_space work
        IFS=$'\t' read -r type etitle state parent < <(az_line "$az") || die "work item $az not readable in Azure"
        [[ $type == Epic ]] || warn "work item $az is a $type, not an Epic"
        id=$(epic_find_by_ref "$az")
        if [[ -z $id ]]; then
            local sh tt
            IFS=$'\t' read -r sh tt < <(split_title "$etitle")
            id="$az-$(short_slug "$tt")"
            epic_create "$id" azure "$az" "${short:-$sh}" "$tt"
        fi
        echo "$id"
        return 0
    fi
    [[ -n $title ]] || die 'usage: task epic new --github owner/repo "title" | --local "title" | --azure <id> [--short S]'
    if [[ -n $repo ]]; then
        use_space personal
        gh_require_issues "$repo"
        gh_personal label create epic --repo "$repo" --color 29b8db --description "task epic" >/dev/null 2>&1 || true
        n=$(gh_issue_create "$repo" "$title" epic)
        [[ -n $n ]] || die "could not create the issue in $repo"
        id="gh-$(slugify "${repo#*/}")-$n-$(short_slug "$title")"
        epic_create "$id" github "$repo#$n" "${short:-${repo#*/}}" "$title"
    else
        id="$(date +%y%m%d)-$(short_slug "$title")"
        epic_create "$id" local - "${short:-$(slugify "$title" | cut -c1-8)}" "$title"
    fi
    echo "$id"
}

epic_pick() {
    local sel
    sel=$(epic_list --json | jq -r '.[] | [.id, ((if .workspace then "●" else "○" end) + " " + .label + "  (\(.tasks) tasks)")] | @tsv' |
        fzf --ansi --delimiter=$'\t' --with-nth=2 --layout=reverse --prompt 'epic › ' \
            --preview "awk 'NR>1 && /^---/{f=1;next} f' \"\$($SELF epic __note {1})\" | bat -l md --style=plain --color=always --paging=never 2>/dev/null" \
            --preview-window 'right,60%,border-left') || exit 0
    epic_open "$(cut -f1 <<<"$sel")"
}

# TASK.md of older tasks: English headings, "Next step" section; CLAUDE.md regenerated with the epic import.
upgrade_task_md() {
    local md
    md="$(task_md "$1")"
    # only rewrite when something changes: TASK.md's mtime is the task's idle clock
    grep -qE '^(## (Contexto|Repositórios|Decisões)|status: (ativa|encerrada))$' "$md" &&
        perl -0pi -e 's/^## Contexto$/## Context/m; s/^## Repositórios$/## Repositories/m; s/^## Decisões$/## Decisions/m;
                  s/^status: ativa$/status: active/m; s/^status: encerrada$/status: closed/m' "$md"
    grep -q '^## Next step$' "$md" || perl -0pi -e 's/^## Log$/## Next step\n\n\n## Log/m' "$md"
}

write_task_claude_md() { # id
    local d md
    d=$(task_dir "$1") md=$(task_md "$1")
    render_task_claude "$1" >"$d/CLAUDE.md"
    write_claude_settings "$d"
}

render_task_claude() { # id -> the task folder's CLAUDE.md (current space)
    local md e elabel=none
    md=$(task_md "$1")
    e=$(fm_get "$md" epic)
    [[ -n $e && -f $(epic_md "$e") ]] && elabel=$(epic_label "$e")
    render "$TEMPLATES/CLAUDE-task.md" "LABEL=$(task_label "$1")" "EPIC_LABEL=$elabel" | vault_claude "$md"
}

# ── task status: the epic board, computed (no agent, no tokens) ──────────────
gh_in() { # dir gh-args… : gh with the account direnv picks for that folder
    if [[ ${TASK_DIRENV:-1} == 1 ]] && command -v direnv >/dev/null; then
        (cd "$1" && shift && DIRENV_LOG_FORMAT= direnv exec . "${TASK_GH:-gh}" "$@")
    else
        local d=$1
        shift
        (cd "$d" && "${TASK_GH:-gh}" "$@")
    fi
}

pr_line() { # worktree -> "repo #n state [draft] checks review" (empty when the branch has no PR). With
    # TASK_PR_CACHE_TTL (seconds; the board sets it) the answer is reused that long: gh is not called per refresh.
    local wt=$1 f
    if baton_on tracker; then baton_run tracker pr "$wt"; return 0; fi
    if [[ -n ${TASK_PR_CACHE_ONLY:-} ]]; then # the hub's preview: the cache as it is, never a network call
        f="${XDG_CACHE_HOME:-$HOME/.cache}/task/pr/$(printf '%s' "$wt" | tr '/ ' '__')"
        if [[ -f $f ]]; then cat "$f"; else printf '%s: ? (no PR data cached yet)\n' "$(basename "$wt")"; fi
        return 0
    fi
    if [[ -n ${TASK_PR_CACHE_TTL:-} ]]; then
        f="${XDG_CACHE_HOME:-$HOME/.cache}/task/pr/$(printf '%s' "$wt" | tr '/ ' '__')"
        if [[ -f $f ]] && (($(date +%s) - $(mtime "$f") < TASK_PR_CACHE_TTL)); then cat "$f"; return 0; fi
        mkdir -p "${f%/*}"
        pr_line_gh "$wt" >"$f.tmp" || true
        # gh failed (no VPN…): keep the last good answer, marked stale with its age, rather than guess
        if grep -q ': gh \(failed\|blocked\)' "$f.tmp" && [[ -s $f ]] && ! grep -q ': gh \(failed\|blocked\)' "$f"; then
            rm -f "$f.tmp"
            printf '%s · stale %s\n' "$(sed 's/ · stale .*//' "$f")" "$(dur $(($(date +%s) - $(mtime "$f"))))"
            return 0
        fi
        mv -f "$f.tmp" "$f"
        cat "$f"
        return 0
    fi
    pr_line_gh "$wt"
}

pr_line_gh() {
    local wt=$1 b j
    b=$(git -C "$wt" branch --show-current 2>/dev/null) || return 0
    [[ -n $b ]] || return 0
    if ! j=$(gh_in "$wt" pr view "$b" --json number,state,isDraft,reviewDecision,statusCheckRollup 2>&1); then
        grep -qi 'no pull requests found' <<<"$j" && return 0
        if grep -q 'IP allow list' <<<"$j"; then # right account, wrong network: the org only accepts listed IPs
            printf '%s: gh blocked by the %s IP allow list (VPN off?)\n' "$(basename "$wt")" \
                "$(grep -o 'the `[^`]*` organization' <<<"$j" | head -1 | cut -d'`' -f2)"
            return 0
        fi
        j=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$j" | grep -v '^direnv:' | grep -v '^[[:space:]]*$' | head -1)
        printf '%s: gh failed: %s\n' "$(basename "$wt")" "$(cut -c1-110 <<<"$j")"
        return 0
    fi
    j=$(sed -n '/^{/,$p' <<<"$j")
    jq -r --arg r "$(basename "$wt")" '
        ([.statusCheckRollup[]? | (.conclusion // .state // "") | ascii_upcase]) as $c |
        ($c | map(select(. == "FAILURE" or . == "ERROR" or . == "TIMED_OUT" or . == "CANCELLED")) | length) as $bad |
        ($c | map(select(. == "" or . == "PENDING" or . == "IN_PROGRESS" or . == "QUEUED" or . == "EXPECTED")) | length) as $wait |
        "\($r) #\(.number) \(.state | ascii_downcase)" + (if .isDraft == true then " draft" else "" end) +
        (if ($c | length) == 0 then "" elif $bad > 0 then " ✗\($bad) checks" elif $wait > 0 then " … checks" else " ✓ checks" end) +
        (if .reviewDecision == "APPROVED" then " approved" elif .reviewDecision == "CHANGES_REQUESTED" then " changes requested"
         elif .state == "OPEN" and .isDraft != true then " awaiting review" else "" end)' <<<"$j"
}

pr_dispatch() { # dir < worktrees, one per line: pr_line of each into dir/<key>, TASK_PR_JOBS (8) at a time, in input
    # order (the order status prints them); dir/.done marks the end. Each worktree's gh runs with its own folder's
    # account (gh_in → direnv), so jobs for work and personal repos can run side by side.
    local dir=$1 wt f n=${TASK_PR_JOBS:-8}
    while IFS= read -r wt; do
        [[ -n $wt ]] || continue
        while (($(jobs -rp | wc -l) >= n)); do wait -n 2>/dev/null || true; done
        f=$dir/$(pr_key "$wt")
        { { pr_line "$wt" || true; } >"$f.tmp" 2>/dev/null; mv -f "$f.tmp" "$f"; } &
    done
    wait || true
    : >"$dir/.done"
}

pr_key() { printf '%s' "$1" | tr '/ ' '__'; } # worktree -> file name (same as jq's gsub("[/ ]"; "_"))

# Epic board column of a task, from Azure / GitHub only (spec §1): never live agents, screen state, parking or the cycle
# stage. Azure (System.State): Closed/Done/Removed → done; Test/QA/validat* → test; Review or an open non-draft PR
# awaiting review → review; Active → in progress; New (and the rest) → planned. GitHub (issue): closed or PR merged →
# done; label qa/test → test; PR awaiting review → review; open draft PR → in progress; open → planned.
STATUS_COLUMN_JQ='def prflags: .pr_review = any(.prs[]; test("awaiting review")) |
        .pr_draft = any(.prs[]; test(" open draft")) | .pr_merged = any(.prs[]; test(" merged"));
    def column:
    if .status == "done" then "done"
    elif .source == "github" then
        (if (.state | test("^closed$"; "i")) or .pr_merged then "done"
         elif (.labels | test("(^|,)(qa|test)(,|$)"; "i")) then "test"
         elif .pr_review then "review"
         elif .pr_draft or ((.assignees // "") != "") then "in progress"
         else "planned" end)
    else
        (if (.state | test("^(closed|done|removed)$"; "i")) then "done"
         elif (.state | test("test|qa|validat"; "i")) then "test"
         elif (.state | test("review"; "i")) or .pr_review then "review"
         elif (.state | test("^active$"; "i")) then "in progress"
         else "planned" end) end;'

cmd_status() { # [epic] [--pr] [--json] [--all]  (--all: done and parked tasks too, as the board shows them)
    if baton_on status; then baton_run status "$@"; return; fi
    local want="" pr=0 json=0 all=0 a s md id e agents rows=() prs t wt st ws_json tabs_json wts sorted prdir="" disp=""
    for a in "$@"; do case $a in --pr) pr=1 ;; --json) json=1 ;; --all) all=1 ;; *) want=$a ;; esac; done
    if [[ -n $want ]]; then require_epic "$want"; want=$EPIC; fi
    agents=$(hj agent list || echo '{}')
    ws_json=$(hj workspace list || echo '{}')
    tabs_json=$(hj tab list || echo '{}')
    for s in $(all_spaces); do
        [[ -n $want && $s != "$TASK_SPACE" ]] && continue
        use_space "$s"
        while read -r -u 3 id; do md=$(task_md "$id")
            st=$(task_status "$md")
            case $st in active | ativa) st=active ;; done) ((all)) || continue ;; *) continue ;; esac
            e=$(fm_get "$md" epic)
            [[ -n $want && $e != "$want" ]] && continue
            prs="" wts="" # with --pr: the worktrees; their PR lines are looked up in parallel after this loop
            if ((pr)); then
                for wt in "$(task_dir "$id")"/*/; do
                    wt=${wt%/}
                    [[ -e $wt/.git ]] && wts+="$wt"$'\n'
                done
            fi
            rows+=("$(jq -n --arg id "$id" --arg epic "$e" --arg space "$s" --arg title "$(t_title "$md")" \
                --arg state "$(fm_get "$md" upstream_state)" --arg next "$(section_first_line "$md" "Next step")" \
                --arg status "$st" --arg parked "$(fm_get "$md" parked)" --arg label "$(task_label "$id")" --arg wslabel "$(task_wslabel "$id")" \
                --arg idle "$(task_idle_s "$id")" --arg prs "$prs" --arg wts "$wts" --argjson ag "$agents" --argjson ws "$ws_json" --argjson tb "$tabs_json" \
                --arg si "$(fm_get "$md" session_implementer)" --arg st "$(fm_get "$md" session_tester)" --arg sr "$(fm_get "$md" session_reviewer)" \
                --arg source "$([[ $(fm_get "$md" ticket) == *'#'* ]] && echo github || echo azure)" \
                --arg labels "$(fm_get "$md" upstream_labels)" --arg assignees "$(fm_get "$md" upstream_assignees)" --arg acc "$(accept_count "$id")" --argjson cyc "$(state_read "$id" 2>/dev/null || echo '{}')" "
                $STATUS_COLUMN_JQ $LABEL_JQ $TASK_WS_JQ"'
                ($ag.result.agents // []) as $a |
                def st($s): if $s == "" then null else ($a | map(select(.agent_session.value == $s)) | first | .agent_status // null) end;
                {id: $id, epic: $epic, space: $space, title: $title, state: $state, next: $next, status: $status,
                 parked: $parked, idle_s: ($idle | tonumber),
                 open: ((($ws.result.workspaces // []) | any(task_ws($label; $wslabel))) or (($tb.result.tabs // []) | any(.label == $label))),
                 roles: ({implementer: st($si), tester: st($st), reviewer: st($sr)} | with_entries(select(.value))),
                 source: $source, labels: $labels, assignees: $assignees, stage: ($cyc.stage // null), rounds: ($cyc.rounds // 0),
                 accept: (if $acc == "" then null else $acc end),
                 needs: ([(if ($cyc.ready.kind // "") == "plan" then "approve plan" + (if ($cyc.ready.check // "") == "no" then " (check no)" else "" end) elif ($cyc.ready.next // "") == "ship" then
                              "ship?" + (if $acc != "" and ($acc | split("/") | .[0] != .[1]) then " (acceptance \($acc))" else "" end)
                           elif $cyc.ready != null then "confirm \($cyc.ready.next)" else empty end),
                          (if (($cyc.env_blocked // []) | length) > 0 then "blocked env" else empty end)] | join(", ")),
                 prs: ($prs | split("\n") | map(select(. != "")))} | prflags |
                 .column = column | if $wts == "" then . else .wts = ($wts | split("\n") | map(select(. != ""))) end')")
        done 3< <(task_ids)
    done
    ((${#rows[@]})) || { ((json)) && echo '[]'; return 0; }
    sorted=$(printf '%s\n' "${rows[@]}" | jq -s 'sort_by(.space, .epic, .id)')
    if ((pr)); then # the PR lookups start now, in the order the text below prints them, TASK_PR_JOBS at a time
        prdir=$(mktemp -d "${TMPDIR:-/tmp}/task-pr.XXXXXX")
        jq -r 'group_by(.epic)[][] | .wts[]?' <<<"$sorted" | pr_dispatch "$prdir" >/dev/null 2>&1 &
        disp=$!
        trap "kill $disp 2>/dev/null || true; rm -rf '$prdir'" EXIT
    fi
    if ((json)); then
        if ((pr)); then
            wait "$disp" || true
            local m
            m=$(for t in "$prdir"/*; do [[ -f $t ]] && printf '%s\t%s\n' "${t##*/}" "$(head -1 "$t")"; done |
                jq -Rn '[inputs | split("\t") | {(.[0]): (.[1:] | join("\t"))}] | add // {}')
            jq --argjson m "$m" "$STATUS_COLUMN_JQ"'
                map(.prs = [.wts[]? | ($m[gsub("[/ ]"; "_")] // "") | select(. != "")] | del(.wts) |
                    prflags | .column = column)' <<<"$sorted"
            rm -rf "$prdir"
        else
            printf '%s\n' "$sorted"
        fi
        return
    fi
    local C=$'\033[38;2;41;184;219m' D=$'\033[38;2;107;107;107m' Y=$'\033[38;2;255;192;102m' R=$'\033[0m'
    # role states by color, as on the board: working green bold, blocked red bold, done cyan, idle grey
    local RW=$'\033[1;38;2;152;195;121m' RB=$'\033[1;38;2;244;71;71m' RD=$'\033[38;2;86;182;194m'
    local line n ws=()
    # streamed: each task's lines go out as soon as its PR lines are in (a line \x01 + worktrees marks where)
    while IFS= read -r line; do
        if [[ $line != $'\x01'* ]]; then printf '%s\n' "$line"; continue; fi
        IFS=$'\x1f' read -ra ws <<<"${line#?}"
        for wt in "${ws[@]}"; do
            t=$prdir/$(pr_key "$wt") n=0
            until [[ -e $t || -e $prdir/.done ]] || ((n++ > 1200)); do sleep 0.05; done
            [[ -s $t ]] && printf '     pr: %s\n' "$(head -1 "$t")"
        done
    done < <(jq -r --arg C "$C" --arg D "$D" --arg Y "$Y" --arg R "$R" --arg RW "$RW" --arg RB "$RB" --arg RD "$RD" '
        sort_by(.space, .epic, .id) | group_by(.epic)[] |
        ("\n" + $C + "▸ " + .[0].epic + $R + $D + "  (" + ([.[] | select(.open)] | length | tostring) + " open)" + $R),
        (.[] | "  " + (if .open then $C + "●" else $D + "○" end) + $R + " " + .id + "  " + $D + "cycle " + (.stage // "not set") + (if (.rounds // 0) > 0 then " r\(.rounds)" else "" end) +
            (if .accept then " · acceptance " + .accept + " passing" else "" end) +
            (if (.state // "") != "" then " · " + .state else "" end) +
            (if .parked != "" then " parked " + .parked elif .status == "done" then " done" else "" end) + $R +
            ([.roles | to_entries[] | " " + (if .value == "working" then $RW elif .value == "blocked" then $RB elif .value == "done" then $RD else $D end) + .key[0:4] + ":" + .value + $R] | join("")),
         "     " + $D + (.title | .[0:100]) + $R,
         (if .next != "" then "     next: " + (.next | .[0:140]) else "     " + $Y + "next: (empty — TASK.md has no Next step)" + $R end),
         (.prs[] | "     pr: " + .),
         (if (.wts // []) != [] then "\u0001" + (.wts | join("\u001f")) else empty end))' <<<"$sorted")
    [[ -n $prdir ]] && rm -rf "$prdir"
    return 0
}

# One-off move of an existing conversation's knowledge into TASK.md, by that conversation itself.
cmd_handoff() { # task-id agent-target (pane id or agent name)
    if baton_on handoff; then baton_run handoff "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    local id=${1:?usage: task handoff <task-id> <pane|agent>} target=${2:?usage: task handoff <task-id> <pane|agent>} md
    require_task "$id"
    md="$(task_md "$id")"
    "$TASK_HERDR" agent prompt "$target" "This work is moving to a dedicated session for task $id. Update $md with what you know about this task only (other topics stay out): '## Context' (what and why, a few lines), '## Decisions' ('- YYYY-MM-DD decision — why'), '## Next step' (one paragraph: where it stands, what comes next, open questions), and add milestones to '## Log' ('- YYYY-MM-DD HH:MM text'). Keep the front matter and the Repositories block as they are. Reply only: done." --wait --timeout 600000 >/dev/null ||
        die "the agent did not finish; check it with: herdr agent read $target"
    info "TASK.md of $id updated by $target"
}

# ── closing an epic, moving a task (spec §7) ─────────────────────────────────
epic_close() { # <epic> [--close-issue] [--yes]: every task closed, done or parked; the control workspace closes (idle
    # agents only), the folder goes to _epics/_archive; the GitHub issue closes only with confirmation
    local want="" close_issue=0 yes=0 a e d md st blockers=() ws busy src ref id em nd
    for a in "$@"; do case $a in --close-issue) close_issue=1 ;; --yes) yes=1 ;; *) want=$a ;; esac; done
    [[ -n $want ]] || die "usage: task epic close <epic> [--close-issue] [--yes]"
    require_epic "$want"
    e=$EPIC
    d=$(epic_dir "$e")
    while read -r -u 3 id; do md=$(task_md "$id")
        [[ -f $md && $(fm_get "$md" epic) == "$e" ]] || continue
        st=$(task_status "$md")
        [[ $st =~ ^(closed|encerrada|done)$ || -n $(fm_get "$md" parked) ]] && continue
        blockers+=("$(basename "$(dirname "$md")")")
    done 3< <(task_ids)
    ((${#blockers[@]} == 0)) || die "$(epic_label "$e"): tasks still open (close or park them first): ${blockers[*]}"
    ws=$(epic_ws "$e")
    if [[ -n $ws ]]; then
        busy=$(hj agent list | jq -r --arg w "$ws" '[.result.agents[]? | select(.workspace_id == $w and (.agent_status == "working" or .agent_status == "blocked")) | .name // .pane_id] | join(" ")')
        [[ -z $busy ]] || die "$(epic_label "$e"): agents still working or blocked in its workspace: $busy"
        hj workspace close "$ws" >/dev/null 2>&1 || warn "could not close the epic's workspace"
    fi
    em=$(epic_md "$e")
    src=$(fm_get "$em" source)
    ref=$(fm_get "$em" ref)
    fm_set "$em" status closed
    mem_log "$em" "epic closed (archived)"
    mkdir -p "$TASK_ROOT/_epics/_archive"
    mv "$d" "$TASK_ROOT/_epics/_archive/$e"
    if note_migrated "$em"; then # the vault note goes to <vault>/epics/_archive too (out of the epic lists)
        nd=${em%/*}
        mkdir -p "${nd%/*}/_archive" && mv "$nd" "${nd%/*}/_archive/$e"
    fi
    info "$e archived: $TASK_ROOT/_epics/_archive/$e"
    if [[ $src == github ]]; then
        if ((close_issue)) && { ((yes)) || outward_ask "close the GitHub issue $ref?"; }; then
            gh_personal issue close "${ref##*#}" --repo "${ref%#*}" >/dev/null && info "closed $ref"
        else
            info "the GitHub issue $ref stays open (task epic close … --close-issue --yes closes it)"
        fi
    fi
}

cmd_move() { # <task> <epic> [--relink] [--yes]: the task moves to another epic (front matter, both EPIC.md lists, the
    if baton_on move; then baton_run move "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    # herdr group of its workspace); the upstream link changes only with --relink and the user's confirmation
    local id=${1:-} to=${2:-} relink=0 yes=0 a md from ws ticket oref nref
    for a in "${@:3}"; do case $a in --relink) relink=1 ;; --yes) yes=1 ;; esac; done
    [[ -n $id && -n $to ]] || die "usage: task move <task> <epic> [--relink] [--yes]"
    require_task "$id"
    md="$(task_md "$id")"
    from=$(fm_get "$md" epic)
    require_epic "$to"
    to=$EPIC
    [[ $from != "$to" ]] || { info "$id is already in $to"; return 0; }
    fm_set "$md" epic "$to"
    write_task_claude_md "$id" # its CLAUDE.md names the epic
    mem_log "$md" "moved from epic ${from:-none} to $to"
    [[ -n $from && -f $(epic_md "$from") ]] && refresh_epic_block "$from"
    refresh_epic_block "$to"
    ws=$(task_ws "$id")
    if [[ -n $ws ]] && herdr_groups; then
        hj workspace set-group "$ws" "$(epic_group_now "$to")" >/dev/null 2>&1 && info "$(task_label "$id"): workspace now in $(epic_group_now "$to")"
        visual_wip "$from"; visual_wip "$to"
    elif [[ -n $(task_live "$id") ]]; then
        info "on screen it stays where it is until it is opened again (task park $id, then task open $id)"
    fi
    ticket=$(fm_get "$md" ticket)
    oref=""
    [[ -n $from && -f $(epic_md "$from") ]] && oref=$(fm_get "$(epic_md "$from")" ref)
    nref=$(fm_get "$(epic_md "$to")" ref)
    if [[ $ticket == *'#'* && $nref == *'#'* ]]; then # GitHub sub-issue
        if ((relink)) && { ((yes)) || outward_ask "move the sub-issue $ticket from ${oref:-none} to $nref on GitHub?"; }; then
            local cid
            cid=$(gh_personal api "repos/${ticket%#*}/issues/${ticket##*#}" --jq .id) || die "issue not found: $ticket"
            [[ $oref == *'#'* ]] && gh_personal api -X DELETE "repos/${oref%#*}/issues/${oref##*#}/sub_issue" -F "sub_issue_id=$cid" >/dev/null 2>&1
            gh_personal api -X POST "repos/${nref%#*}/issues/${nref##*#}/sub_issues" -F "sub_issue_id=$cid" >/dev/null && info "GitHub: $ticket is now a sub-issue of $nref"
        else
            info "GitHub link unchanged ($ticket under ${oref:-nothing}); --relink --yes moves the sub-issue"
        fi
    elif [[ $ticket =~ ^[0-9]+$ ]]; then
        info "Azure: the work item's parent is not changed by task (move it in Azure if the board should follow)"
    fi
    info "$id moved: ${from:-none} → $to"
}
