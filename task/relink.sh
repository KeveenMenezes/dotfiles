# shellcheck shell=bash
# task relink <id> <ticket> [--rename] [--slug S] [--yes]: links an existing task to an Azure work item (a number) or
# a GitHub issue (owner/repo#n). It fetches the title, updates the TASK.md front matter (ticket, title, upstream state,
# parent and epic for Azure) and both EPIC.md lists. With --rename the folder becomes the standard name
# (<ticket>-<slug>, <repo>-<n>-<slug> for GitHub; the slug from the current name unless --slug): every worktree moves
# with `git worktree move`, the Claude transcript folders of both accounts move (a symlink stays at the old name) so
# the role sessions resume by id, the herdr label follows, and a compatibility symlink old → new keeps `task open
# <old>` working. Branches are never renamed (PRs are open on them). It refuses, changing nothing, while an agent of
# the task is working or blocked; idle agents are stopped and resumed by id in the new folder. Without --yes it only
# prints the steps (dry run).

relink_enc() { printf '%s' "$1" | sed 's#[/.]#-#g'; } # a folder -> Claude's projects/<name>

cmd_relink() {
    if baton_on relink; then baton_run relink "$@"; return; fi # ported to baton (Phase 5a); TASK_BATON=0 runs the rest
    local id="" ticket="" rename=0 yes=0 slug="" a
    while (($#)); do
        case $1 in
        --rename) rename=1 ;; --yes) yes=1 ;; --slug) slug=$2; shift ;;
        *) if [[ -z $id ]]; then id=$1; elif [[ -z $ticket ]]; then ticket=$1; else die "usage: task relink <id> <ticket> [--rename] [--slug S] [--yes]"; fi ;;
        esac
        shift
    done
    [[ -n $id && -n $ticket ]] || die "usage: task relink <id> <ticket> [--rename] [--slug S] [--yes]"
    require_task "$id"
    local dir md busy title state kind new newdir oldenc newenc roles=() r u pane _ steps=() wt main
    dir=$(task_dir "$id")
    md=$(task_md "$id")
    busy=$(task_busy "$id" agents 2>/dev/null | grep '^agent:' || true)
    [[ -z $busy ]] || die "$id: an agent is busy, nothing changed — $(sed 's/^agent: //' <<<"$busy" | paste -sd';' -)"
    # the ticket and its title
    if [[ $ticket =~ ^[0-9]+$ ]]; then
        kind=azure
        IFS=$'\t' read -r _ title state _ < <(az_line "$ticket") || die "work item $ticket not readable in Azure"
    elif [[ $ticket =~ ^[^/]+/[^#]+#[0-9]+$ ]]; then
        kind=github
        read -r state title < <(gh_personal issue view "${ticket##*#}" --repo "${ticket%#*}" --json state,title --jq '"\(.state | ascii_downcase) \(.title)"' 2>/dev/null) ||
            die "issue $ticket not readable on GitHub"
    else
        die "ticket: an Azure work item number or owner/repo#n"
    fi
    new=$id
    if ((rename)); then
        [[ -n $slug ]] || slug=$(sed -E 's/^[0-9]+-//' <<<"$id")
        if [[ $kind == azure ]]; then new="$ticket-$slug"; else new="$(slugify "$(cut -d'#' -f1 <<<"${ticket#*/}")")-${ticket##*#}-$slug"; fi
        newdir="$TASK_ROOT/$new"
        [[ $new == "$id" ]] && rename=0
        [[ $rename == 0 || ! -e $newdir ]] || die "$newdir already exists"
    fi
    for r in "${TASK_ROLES[@]}"; do # the role agents running now (idle: checked above) come back by id afterwards
        u=$(fm_get "$md" "session_$r")
        [[ -n $u ]] || continue
        read -r pane _ < <(agent_of_session "$u") || true
        [[ -n $pane ]] && roles+=("$r")
    done
    steps+=("front matter: ticket $ticket, title \"$title\", upstream state ${state:-?}$([[ $kind == azure ]] && echo ", parent and epic from Azure")")
    if ((rename)); then
        steps+=("on screen: close $(task_label "$id") (${roles[*]:-no agent running}; sessions kept)")
        for wt in "$dir"/*/; do
            wt=${wt%/}
            [[ -e $wt/.git ]] || continue
            steps+=("git worktree move $wt → $newdir/$(basename "$wt") (branch $(git -C "$wt" branch --show-current) unchanged)")
        done
        if note_migrated "$md"; then
            steps+=("move the rest of $dir (CLAUDE.md, .claude/…) to $newdir; symlink $id → $new")
            steps+=("move the note's folder ${md%/*} → ${md%/*/*}/$new ($id.md → $new.md, $id.log.md → $new.log.md)")
        else
            steps+=("move the rest of $dir (TASK.md, .task/, .claude/…) to $newdir; symlink $id → $new")
        fi
        oldenc=$(relink_enc "$dir") newenc=$(relink_enc "$newdir")
        while IFS= read -r a; do steps+=("transcripts: $a → ${a/$oldenc/$newenc} (a symlink stays)"); done < <(relink_transcripts "$oldenc" "$dir")
        steps+=("TASK.md heading and CLAUDE.md for $new; herdr label $(task_label "$new")")
        ((${#roles[@]})) && steps+=("resume by id in $newdir: ${roles[*]}")
    fi
    steps+=("EPIC.md task lists refreshed")
    printf '%s %s → %s\n' "$( ((yes)) && echo relink || echo "relink (dry run)")" "$id" "$new"
    printf '  - %s\n' "${steps[@]}"
    ((yes)) || { info "dry run: nothing changed (task relink $id $ticket$( ((rename)) && echo " --rename") --yes)"; return 0; }
    local olde
    olde=$(fm_get "$md" epic)
    fm_set "$md" ticket "$ticket"
    fm_set "$md" title "\"${title//\"/\'}\""
    [[ -n $state ]] && fm_set "$md" upstream_state "$state"
    if ((rename)); then
        local kind_place ref
        while read -r kind_place ref; do
            case $kind_place in workspace) hj workspace close "$ref" >/dev/null 2>&1 ;; tab) hj tab close "$ref" >/dev/null 2>&1 ;; esac
        done < <(task_places "$id")
        mkdir -p "$newdir"
        for wt in "$dir"/*/; do
            wt=${wt%/}
            [[ -e $wt/.git ]] || continue
            main=$(git_main_of "$wt")
            git -C "$main" worktree move "$wt" "$newdir/$(basename "$wt")" || die "git worktree move $wt failed (moved so far: see $newdir)"
        done
        shopt -s dotglob nullglob
        for a in "$dir"/*; do mv "$a" "$newdir/"; done
        shopt -u dotglob nullglob
        rmdir "$dir" && ln -s "$new" "$dir"
        local tlist
        tlist=$(relink_transcripts "$oldenc" "$newdir") # (the subfolders are in the new folder by now)
        while IFS= read -r a; do
            [[ -n $a ]] || continue
            [[ -e ${a/$oldenc/$newenc} ]] && continue
            mv "$a" "${a/$oldenc/$newenc}" && ln -s -- "$(basename "${a/$oldenc/$newenc}")" "$a"
        done <<<"$tlist"
        if note_migrated "$md"; then # the vault note's folder and files take the new id (no symlink in the vault)
            local nd=${md%/*} nnd="${md%/*/*}/$new"
            [[ -e $nnd ]] && die "$nnd already exists (the code moved to $newdir; move the note by hand)"
            mv "$nd" "$nnd"
            mv "$nnd/$id.md" "$nnd/$new.md"
            [[ -f $nnd/$id.log.md ]] && mv "$nnd/$id.log.md" "$nnd/$new.log.md"
            md="$nnd/$new.md"
            perl -pi -e "s/\\[\\[\\Q$id\\E\\.log\\]\\]/[[$new.log]]/g" "$md" # the Log's pointer to the old entries
        else
            md="$newdir/TASK.md"
        fi
        perl -0pi -e "s/^# \\Q$id\\E\$/# $new/m" "$md"
        mem_log "$md" "relinked to $ticket, renamed from $id"
    else
        mem_log "$md" "linked to $ticket"
    fi
    [[ $kind == azure ]] && { az_link_task "$new" >/dev/null 2>&1 || warn "$new: Azure epic link not refreshed"; }
    write_task_claude_md "$new" 2>/dev/null || true # its name and its epic (the Azure link may have changed it)
    [[ -n $olde && -f $(epic_md "$olde") ]] && refresh_epic_block "$olde"
    olde=$(fm_get "$md" epic)
    [[ -n $olde && -f $(epic_md "$olde") ]] && refresh_epic_block "$olde"
    for r in "${roles[@]}"; do # back on screen, each by its session id, in the new folder
        ("$SELF" agent "$new" "$r" >/dev/null 2>&1) || warn "could not resume the $r of $new (task agent $new $r)"
    done
    cycle_relabel "$new" 2>/dev/null || true
    info "$id → $new linked to $ticket"
}

relink_transcripts() { # encoded-old-folder [task folder] -> the transcript folders of both accounts for the task
    # folder and its own subfolders (worktrees), nothing that only shares the prefix
    local enc=$1 tdir=${2:-} d p e seen="" cands
    cands=("$enc")
    if [[ -n $tdir ]]; then for e in "$tdir"/*/; do e=${e%/}; cands+=("$enc-$(relink_enc "$(basename "$e")")"); done; fi
    for d in ${TASK_CLAUDE_DIRS:-$HOME/.claude $HOME/.claude-wiipo}; do
        [[ -d $d/projects ]] || continue
        for p in "${cands[@]/#/$d/projects/}"; do
            [[ -d $p && ! -L $p ]] || continue
            [[ $seen == *"|$(cd "$p" && pwd -P)|"* ]] && continue # the same folder through a symlinked projects/
            seen+="|$(cd "$p" && pwd -P)|"
            printf '%s\n' "$p"
        done
    done
    return 0 # (its output is assigned under set -e: a false last test must not end the caller)
}
