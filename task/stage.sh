# shellcheck shell=bash disable=SC2034 # NOTE_* are for the callers
# A task's stage lives in its note's front matter, `stage:` (baton's ADR 0008), written only by `task`/baton;
# .task/state.json keeps the rest of the cycle (stage_log, rounds, ready…) and, for a note not converted yet, its
# stage. The task's status (active / done / closed) is no longer written: it is read from the stage and `closed:`.
# Pure bash, no task library: bin/task, the hooks and cycle-summary.sh source it. Same rules as baton's
# memory.TaskStatus / TaskStage.

note_scan() { # note: NOTE_FM (1 with a front matter), NOTE_HAS_STAGE, NOTE_STAGE, NOTE_STATUS, NOTE_CLOSED (globals)
    local line n=0 v
    NOTE_FM=0 NOTE_HAS_STAGE=0 NOTE_STAGE="" NOTE_STATUS="" NOTE_CLOSED=""
    [[ -f $1 ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        if ((n++ == 0)); then [[ $line == --- ]] && continue; return 0; fi
        [[ $line == --- ]] && { NOTE_FM=1; return 0; }
        case $line in
        stage: | stage:\ *) NOTE_HAS_STAGE=1 ;;
        status:\ * | closed:\ *) ;;
        *) continue ;;
        esac
        v=${line#*:}
        v=${v#"${v%%[! ]*}"}
        v=${v#\"}
        v=${v%\"}
        case $line in stage*) NOTE_STAGE=$v ;; status*) NOTE_STATUS=$v ;; closed*) NOTE_CLOSED=$v ;; esac
    done <"$1"
    NOTE_FM=0 # no closing line: not a front matter
}

note_dir_note() { # note folder -> its task note: TASK.md (old layout) or <folder>/<name>.md (a vault)
    if [[ -f $1/TASK.md ]]; then printf '%s\n' "$1/TASK.md"; elif [[ -f $1/${1##*/}.md ]]; then printf '%s\n' "$1/${1##*/}.md"; fi
}

note_stage() { # note [state.json stage] -> the stage: the front matter's; an older note's state.json one, done when
    # its status says done or closed (discarded when the state already said so); call after note_scan or let it scan
    [[ ${3:-} == scanned ]] || note_scan "$1"
    if ((NOTE_HAS_STAGE)); then printf '%s\n' "$NOTE_STAGE"; return; fi
    case $NOTE_STATUS in
    done | closed | encerrada) case ${2:-} in discarded | descartada) echo discarded ;; *) echo done ;; esac ;;
    *) printf '%s\n' "${2:-}" ;;
    esac
}

task_status() { # note -> active | done | closed (an older note: its own status: as written)
    note_scan "$1"
    if ((!NOTE_HAS_STAGE)); then printf '%s\n' "$NOTE_STATUS"; return; fi
    if [[ -n $NOTE_CLOSED ]]; then echo closed; return; fi
    case $NOTE_STAGE in done | discarded) echo done ;; *) echo active ;; esac
}

task_open() { [[ $(task_status "$1") =~ ^(active|ativa)$ ]]; } # note -> 0 for an open task

note_state_stage() { # note folder -> the task's stage (front matter, else state.json's)
    local n s=""
    n=$(note_dir_note "$1")
    [[ -s $1/.task/state.json ]] && s=$(jq -r '.stage // ""' "$1/.task/state.json" 2>/dev/null || true)
    if [[ -n $n ]]; then note_stage "$n" "$s"; else printf '%s\n' "$s"; fi
}

fm_stage_write() { # note stage [kept]: writes "stage:" in the front matter (an older note's status: line becomes it,
    # in place; any other status: line goes) under the note's flock, rewritten in place, as fm_write. "kept": the
    # caller's transition kept the stage, read without this lock: only an older note (no stage: yet) is written, so a
    # stage set meanwhile under this lock alone (mark_done_if_finished, task close) is not overwritten (baton's
    # store.UpdateState does the same). A bare "stage:" or a block value Obsidian wrote is replaced whole.
    local v=${2:-}
    [[ -n $v ]] || v='""'
    perl -e '
        use Fcntl ":flock";
        my ($f, $v, $kept) = @ARGV;
        open(my $fh, "+<", $f) or exit 1;
        flock($fh, LOCK_EX) or exit 1;
        my @l = <$fh>;
        exit 0 unless @l && $l[0] =~ /\A---\n?\z/;
        my ($end) = grep { $_ > 0 && $l[$_] =~ /\A---\n?\z/ } 0 .. $#l;
        exit 0 unless defined $end;
        my $has = grep { /\Astage:( |\n|\z)/ } @l[1 .. $end - 1];
        exit 0 if $has && $kept;
        my (@o, $done, $skip);
        for my $i (0 .. $#l) {
            my $c = $l[$i];
            if ($i > 0 && $i < $end) {
                next if $skip && $c =~ /\A([ \t]|- |-\n?\z)/; # the old value'"'"'s block lines
                $skip = 0;
                if ($c =~ /\Astage:( |\n|\z)/ || (!$has && $c =~ /\Astatus:( |\n|\z)/)) {
                    push @o, "stage: $v\n" unless $done++;
                    $skip = 1;
                    next;
                }
                if ($c =~ /\Astatus:( |\n|\z)/) { $skip = 1; next }
            }
            push @o, "stage: $v\n" if $i == $end && !$done;
            push @o, $c;
        }
        my $new = join "", @o;
        exit 0 if $new eq join "", @l;
        seek($fh, 0, 0); print $fh $new; truncate($fh, tell($fh));' -- "$1" "$v" "${3:-}"
}
