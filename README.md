# Dotfiles Repository

This repository contains configuration files and scripts for customizing your development environment on macOS.

## Structure

- **Brewfile** — every Homebrew package, cask and tap this setup needs. `install.sh` runs `brew bundle`; after installing something new, refresh it with `brew bundle dump --file=Brewfile --force --no-vscode`.

- **aerospace/**
	- `default-config.toml`: Configuration for the AeroSpace window manager, including layout settings, and normalization options.
	- `macos-defaults.sh`: macOS preferences that suit it, run by `install.sh`: clicking the wallpaper no longer hides every window, macOS edge-drag tiling off, one Space set across displays, faster key repeat (log out and back in for the last two).

- **android/** — `install-sdk.sh`: Android SDK without Android Studio in `~/Library/Android/sdk` (the path `env.nu` uses): command-line tools, `platform-tools` (adb), `build-tools;35.0.0` and `platforms;android-35`. Run it by hand; it asks you to accept the SDK licenses.

- **desktop/** — wallpapers (`dragon.png`, `universe.png`). Set them in System Settings → Wallpaper. `dark-app-icons.swift` sets the dark Chrome and Figma icons: it renders each app's own dark variant (from its Assets.car) and fixes it as the app icon, since the Dock shows the light one (install.sh runs it; Ghostty needs Privacy & Security → App Management, and an app update drops it: run `swift desktop/dark-app-icons.swift` again).

- **ghostty/**
	- `config`: Ghostty terminal config. Opens straight into herdr, so reopening Ghostty reattaches to the running agents.
	- `themes/prom-wiki`: Prom-Wiki color theme for Ghostty.

- **bin/theme** + **themes/** — switches the whole terminal theme: `theme prometheus | catppuccin | kanagawa | gruvbox | zenwritten` (or `ctrl+a s t`). Prometheus is the base; every other theme is a color table `themes/<theme>/map.tsv` (Prometheus hex → theme hex, bijective, so switching back is exact). It rewrites the colors of herdr, starship, nushell, Ghostty and the Claude statusline; points Ghostty/resterm/yazi/wiipo-pulse/Neovim at the theme by name (Neovim uses the official catppuccin, kanagawa, gruvbox and zenwritten colorschemes); writes the Claude Code theme `~/.claude*/themes/tema.json` (selected as `"theme": "custom:tema"` in settings; open sessions reload it on the spot): Catppuccin, Kanagawa, Gruvbox and Zenwritten have their own Claude colors (`claude/themes/<theme>.json`, generated from `claude/themes/fonte.json` by `theme generate`, so they switch live), while Prometheus uses Claude's `dark-ansi`, which takes the terminal palette (the Ghostty theme); and swaps the `# >>> tema` blocks of lazygit, lazydocker, gh-dash, atuin, lazysql and the nushell autoload (fzf, bat/delta). `theme generate` regenerates the other themes' files (blocks, bat, atuin, resterm, Ghostty) from the prom-wiki ones, and `theme restore` copies back the backup taken before the first switch. The current theme is kept in `~/.config/tema`.

- **herdr/** — [herdr](https://herdr.dev), terminal multiplexer built for AI coding agents
	- `config.toml`: Prometheus theme (promo-wiki palette over the Ghostty ANSI colors, transparent panels), nushell panes, one-line workspace rows with the task's stage bar (`▮`, colors in the Tasks section), group headers with the epic's WIP and the tasks indented under the epic's controller, state icons (`● ✕ ✓ ○ ◌`, glyphs the font has), idle rows dimmed after 4h, quiet groups collapsed after 8h, a compact rail, a focus mode (`prefix+shift+f` / `ctrl+a w f`: only what needs you), two-line Claude agent rows with a context bar (`▰▰▰▱▱`, the title shrinks so it never leaves the sidebar), the task cycle trail and Claude plan quota in the tab bar, the window title `herdr · <group> · <workspace> · <stage>`, popups. The stage bar (`glyph`/`hide_empty` on a token), the right-aligned context bar (`fill`), the focus mode (`toggle_sidebar_focus`), workspace groups (`[ui.sidebar.groups]`, with `member_indent`), per-state icons (`[ui.status_icons]`), idle dimming (`dim_idle_after`) and the `{group}`/`{$stage}` window title come from the fork's `keveen/main` (see the herdr section below).
	- `scripts/task-trail.sh`: tab bar segment with the focused task's cycle trail and `⚑ N` (`task visual trail`).
	- `scripts/claude-statusline.sh`: Claude Code `statusLine`. Reports model, context and the context bar to the herdr sidebar, caches the plan quota (`rate_limits` 5h/7d) and prints a compact line inside Claude Code.
	- `scripts/claude-quota.sh`: tab bar segment that shows the cached quota (`5h 23% ↻ 1h14m · 7d 41%`).
	- `plugins/workflow/`: local herdr plugin `keveen.workflow` (linked by `install.sh`):
		- Ctrl+click on a GitHub PR/issue link opens a popup with `gh pr view` / checks / diff (delta) instead of the browser; `prefix ctrl+r` does the same for the PR of the focused pane's branch. Falls back to the other logged-in `gh` account when the active one can't see the repo.
		- on `worktree.created`, copies the git-ignored local files (`.env*`, `.envrc`, `*.local*`, `settings.local.json`, `.lazysql.toml`) from the main worktree into the new one and runs `direnv allow`. Never overwrites.
		- on server startup (including after `herdr update`), keeps `~/.claude/skills/herdr/SKILL.md` equal to `herdr --skill`.

- **claude/skills/** — Claude Code skills linked into `~/.claude/skills`: `background-panes` (live panes for background jobs), `run-panes` (apps the user asked to run by hand: each in its own pane of a `run` tab, `run-pool.sh up|wait|focus|status|read|restart|stop`; they keep running after the agent), `multi-agent-panes` (one monitor pane per subagent) and `stacked-branches` (the checks before rebasing a branch whose base PR was merged; moved out of the global CLAUDE.md, which keeps one line). The official `herdr` skill is generated from the installed binary, not versioned.

- **bin/task** + **task/** — work organized as Epic → Task → role agents (see [Tasks](#tasks)). `task/lib.sh` holds the herdr/git helpers, `task/epic.sh` epics, spaces and role agents, `task/layout.sh` where tasks live in herdr (park, auto-park, WIP, bg tab, relayout), `task/board.sh` the live board, `task/roles/` the role prompts, `task/templates/` TASK.md / EPIC.md / CLAUDE.md, `task/memory.py` Log rotation and size limits (baton's when installed), `task/baton.sh` the hand-off to baton (`TASK_BATON`), `task/hooks/session-start.sh` the hook that brings the epic's Goal and Shared decisions (and TASK.md after a compaction) into the agents, `task/hooks/post-tool.sh` the hook that writes the Log lines and checks TASK.md's size, `task/hooks/agent-state.sh` the hook that feeds baton's agent registry (working / idle / blocked per Claude session, for mux tmux and none), `task/cycle-summary.sh` the cycle summary (briefings, session start, the Next step block), `task/watch.sh` + `task/launchd/` the `task watch` daemon, `task/stats.py` the token report, `task/tests/e2e.sh` the end-to-end test, `task/tests/unit.sh` the unit test (no herdr, no Claude), `task/tests/vault.sh` the notes vault in both layouts and `task doctor migrate`, `task/hooks/note.sh` how the hooks find a note in either layout, `task/config.sh.example` the template for `~/.config/task/config.sh`.

- **bin/pr-view** — PR panel for the terminal (fzf + delta): header with state, review, CI and size; Description, Checks, Comments and one entry per file with its diff in the preview; actions to open the task, review with Claude or open the browser. Used by Ctrl+click, `prefix ctrl+r` and gh-dash `V`.

- **gh-dash** — our fork, [KeveenMenezes/gh-dash](https://github.com/KeveenMenezes/gh-dash) (branch `boards` on the upstream tag), cloned in `~/Documents/personal/projects/gh-dash` (by `install.sh` if missing); `install.sh` builds it and installs it as the `gh dash` extension. It adds a third view, **Boards** (Azure Boards), present only where the config has `boardsSections` (the work space). `prefix ctrl+p` opens it. See [Issue → task](#issue--task-one-flow).
- **bin/chrome-open** — opens URLs in the work Chrome profile (`TASK_WORK_CHROME_PROFILE_DIR`, the profile's folder from `chrome://version`; the display name in `TASK_WORK_CHROME_PROFILE` only works where macOS lets it read Chrome's Local State); the Wiipo `.envrc` exports `BROWSER` to it.

- **bin/kb-ota** — builds Bluetooth (OTA) firmware packages for the keyboard from the CI `.uf2` (see [Keyboard firmware over Bluetooth](#keyboard-firmware-over-bluetooth-no-cable)).

- **bin/keymap-view** — text map of the keyboard layers, read from the keymap-drawer YAML of the keyboard repo (`prefix ctrl+k`).

- **nvim/** — LazyVim config (linked to `~/.config/nvim`). The dashboard images are third-party art and stay out of the repo (`nvim/.gitignore`).

- **bin/resterm-pick** — asks which resterm collection to open (fzf), then runs `resterm -R` in its folder; `resterm-pick swap` skips the menu. Collections live in `~/.config/resterm/collections.tsv` (local, `name<TAB>folder<TAB>description`; template `resterm/collections.tsv.example`). In herdr: `prefix+ctrl+u` or `ctrl+a o r`.
- **bin/wsql, bin/wsql-write** — the DEV SQL Server for agents and scripts: `wsql` reads (read-only twice over), `wsql-write` writes and asks the user every time (a separate name for a permission rule). Connection from the lazysql config, password from the Keychain only through sqlcmd's environment; details in `sql/README.md`.
- **wiipo-pulse/** — Rust status panel for the Wiipo DEV access chain: VPN (FortiClient, asked through SystemConfiguration; `scutil --nc list` only finds the service, every 10 min) → AWS SSO (the token in `~/.aws/sso/cache`; `aws sts get-caller-identity` only when it runs out, which also refreshes it) → SSM tunnels (the `wiipo-tunnel` config, one TCP probe per local port) → SQL Server and Postgres (`SELECT 1` over a connection kept open, with the lazysql config and the Keychain password, in ms), plus GitHub (`gh api user`, every 10 min while ok). Checks every 15 s (`r` now) and sleeps in one kqueue between rounds (no polling: ~0.01 % CPU idle); quits when its terminal or dtach goes away, writes `$TMPDIR/wiipo-pulse.XXXXXX/state` for herdr's bar (`herdr/scripts/pulse-status.sh`), follows the theme in `~/.cache/wiipo-pulse/theme`, says what to do at the first broken link (`l` runs `aws sso login`, `t` opens the tunnels) and reopens a tunnel that dropped once VPN and SSO are back (at most once a minute). Opened by herdr in a dtach popup (`ctrl+a o p`); `wiipo-pulse --once` runs one round and prints the state. `install.sh` builds it with `cargo install --path wiipo-pulse --root ~/.local`.
- **bin/wiipo-tunnel** — DEV databases on localhost through AWS SSM port forwarding: `wiipo-tunnel [up] [NAME|all]`, `fg`, `status`, `down`, `log`; reconnects on its own and keeps the session alive. The instance, hosts and ports are not versioned: `~/.config/wiipo-tunnel/config` (`PROFILE`, `REGION`, `TARGET`, one `tunnel.NAME=HOST REMOTE_PORT LOCAL_PORT` per tunnel; template `bin/wiipo-tunnel.config.example`, copied by `install.sh` when missing).
- **bin/lazysql-kc** — opens lazysql with the `${env:NAME}` placeholders of its config filled from the macOS Keychain (service `lazysql`). `lazysql-kc set NAME` stores a secret, `lazysql-kc list` shows which are present.
- **bin/kq** — read-only Elasticsearch queries for logs and traces (and for the `lookup` agent): `kq esql '<query>'`, `kq es GET|POST <path> [json]` (POST only to search endpoints), `kq indices [pattern]`, `kq whoami`. `kq login` stores the credential in the Keychain: the `sid` cookie of your Kibana browser session (queries go through Kibana's console proxy, the one Dev Tools uses, so a read-only `viewer` role is enough), or an API key when the account may create one. The URL comes from `KQ_URL` (the work folder's `.envrc`).

- **lazysql/** — `config.toml.example`: template for `~/Library/Application Support/lazysql/config.toml`. The real file is not linked: lazysql writes saved connections into it.

- **gh-dash/** — `config.yml.example`: template for `~/.config/gh-dash/config.yml` (PR sections, one "Mine" issues section, the `N` / `T` keys of the [issue → task](#issue--task-one-flow) flow). The real file is not versioned because it has the work org and paths.

- **nushell/** — login shell (`~/Library/Application Support/nushell`)
	- `config.nu`: vi mode, Prom-Wiki colors, zoxide (`cd` = `z`), aliases.
	- `env.nu`: `PATH` and tool variables. `FZF_CTRL_R_COMMAND = ""` leaves `Ctrl+R` to atuin.
	- `autoload/direnv.nu`: runs direnv before every prompt, so `.envrc` also applies in the folder a new pane opens in.
	- `autoload/_fzf_integration.nu`: fzf key bindings for nushell (`Ctrl+T`, `Alt+C`), from [junegunn/fzf#4122](https://github.com/junegunn/fzf/issues/4122#issuecomment-2607368316).
	- `autoload/yazi.nu`: `y [dir]` opens yazi and, on `q`, leaves the shell in the folder you stopped at (`Q` quits without changing it); `cpath [file]` copies a file's full path (no argument: the current folder).
	- `autoload/local.nu.example`: template for `autoload/local.nu`, machine-only variables (hosts, users, endpoints). Not versioned.
	- `atuin.nu`, `vendor/autoload/starship.nu`, `vendor/autoload/carapace.nu` and `~/.zoxide.nu` are generated by `install.sh` (`atuin init nu --disable-up-arrow`, `starship init nu`, `carapace _carapace nushell`, `zoxide init nushell`). Carapace loads from `vendor/autoload` so the fzf completer wraps it: `**<Tab>` goes to fzf, any other `<Tab>` to carapace (gh, docker, git, brew…).

- **yazi/** — terminal file manager that replaces Finder (files linked one by one into `~/.config/yazi`, since `ya pkg` writes plugins there). Open with `y` in nushell or as a popup with `ctrl+a o y` / `prefix ctrl+e` (in the active pane's folder).
	- `yazi.toml`: natural sort, folders first, modified date beside the name, hidden files shown; `Enter` opens in nvim, `O` offers the default macOS app or Reveal in Finder.
	- `keymap.toml`: `g o` Documents, `g D` Desktop, `g F` reveal in Finder. Defaults worth knowing: `c c` / `c d` / `c f` copy path / folder / name, `g <space>` type a path and go, `z` fzf, `Z` zoxide, `s` / `S` search by name / content, `~` all keys.
	- `init.lua`: folders visited in yazi feed zoxide.
	- Colors follow the terminal `theme` (`theme.toml` picks the flavor): `flavors/prom-wiki.yazi` lives here and `flavors/zenwritten.yazi` is generated from it by `theme generate`; the official Catppuccin Mocha, Kanagawa and Gruvbox Dark flavors are installed by `install.sh` with `ya pkg add`.

- **starship/** — `starship.toml`: prompt with Prom-Wiki colors; shows the .NET version, the active AWS profile, the dev RDS tunnel (port 14330, only with `AWS_PROFILE=dev`) and the duration of commands over 3s.

- **atuin/** — `config.toml`: `Ctrl+R` history with fuzzy search, compact style and the `workspace` filter (current git repo); `Ctrl+R` again cycles global / host / session / directory / workspace.

- **git/**
	- `gitconfig`: delta as pager (line numbers, `n`/`N` navigation), `zdiff3` conflicts, moved lines highlighted, `pull --rebase`. Includes `~/.gitconfig.local`.
	- `gitconfig.local.example`: template for `~/.gitconfig.local` (work `includeIf`, signing key). Not versioned.
	- `ignore`: global gitignore.

- **lazygit/** — `config.yml`: diffs through delta, file tree, nvim as editor.

- **colima/** — `default.yaml`: template for new Colima instances (`~/.colima/_templates/default.yaml`), 4 CPUs / 8 GB, Rosetta enabled for amd64 images. Colima rewrites the instance file itself, so it is not linked. The runtime is `docker`, so the `docker` CLI is installed (no Docker Desktop); lazydocker uses it too.

## Secrets and machine-only settings

This repository is public. Credentials, hosts and company settings stay in files that are not versioned (`.gitignore` covers `*.local`, `local.nu`, `.envrc`, `.env`):

- nushell: `autoload/local.nu`
- git: `~/.gitconfig.local`
- per project: `.envrc` (direnv)
- wiipo-tunnel: `~/.config/wiipo-tunnel/config` (instance and database hosts; template `bin/wiipo-tunnel.config.example`)
- lazysql and gh-dash: real configs stay outside the repo (only `*.example` templates here); database passwords live in the Keychain (`lazysql-kc set NAME`)
- gh account per folder: an `.envrc` with `export GH_TOKEN="$(gh auth token --user <login>)"` makes `gh` (and agents started there) use that account; the token comes from gh's keyring at load time

`install.sh` sets `core.hooksPath` to `.githooks/`: the pre-commit hook runs `gitleaks` on the staged diff and rejects URLs with an inline password (use `${env:NAME}`). Full scan:

```sh
gitleaks git . --no-banner --redact && gitleaks dir . --no-banner --redact
```

## herdr

Ghostty opens straight into herdr; closing the window only detaches, agents keep running.
`ctrl+a` opens a which-key menu (plugin `keveen.workflow`, `whichkey.py`): a small popup lists
mnemonic groups and you keep typing — `ctrl+a w` workspaces, `t` tabs, `T` tasks, `p` panes, `a` agents,
`g` git, `o` open tools, `s` system — e.g. `ctrl+a p v` splits right, `ctrl+a g g` opens lazygit,
`ctrl+a w w` picks a workspace with a live preview, `ctrl+a o p` shows the wiipo-pulse panel (it keeps
running in a dtach session: `q` hides it, `Q` quits). `/` searches every command, `⌫` goes up a
level and `esc` closes.
The tree lives in `herdr/plugins/workflow/whichkey.toml` (`ctrl+a s m` edits it); leaves with `bind`
reuse a `[[keys.command]]` of `herdr/config.toml`, so each command is defined once. `whichkey.py check`
validates it (also on herdr startup), `whichkey.py doc --write` regenerates the table below and
`herdr/plugins/workflow/tests/` has unit tests (`python3 -I -m unittest discover -s tests -t .`) and an
end-to-end run against an isolated herdr session (`tests/e2e.sh`).
herdr shows one popup at a time (a second one gets `ui_busy`), so menu actions that open another popup or
change focus run after the menu closes. With `ui.popup_follows_focus` an open popup follows the focused tab
instead of staying hidden on the tab it opened in.
The installed herdr is a local build: 0.9.5 plus the commits of the fork
[KeveenMenezes/herdr](https://github.com/KeveenMenezes/herdr), branch `keveen/main` (worktree
`~/Documents/personal/projects/herdr` (linked from `~/Documents/wiipo/projects/herdr`, where the work tasks reach it), built with `cargo build --release` using Rust from `rustup` (Brewfile) and Zig 0.16.0 unpacked from ziglang.org into `~/.local/share/zig`; Homebrew ships a newer zig; point `ZIG` at it: `ZIG=$(find ~/.local/share/zig -maxdepth 2 -name zig -type f) cargo build --release`):
`client.action.invoke` (menu leaves with `native = "<action>"`: copy mode, help, settings, detach, sidebar,
swap panes, native dialogs…), `ui.popup_follows_focus` (an open popup follows the focused tab instead of being
left hidden on its own), popup `position` (the `ctrl+a` menu sits at the bottom right), `pane.move_to_edge`
(`prefix shift+h/j/k/l`, `ctrl+a p h/j/k/l`), a rounded, macOS-like look (panes,
popups, dialogs and notifications always draw `╭╮╰╯` corners, and with `ui.rounded_tabs = true` each tab
is a pill with filled half-circle ends, Nerd Font Powerline glyphs), and in the sidebar: `glyph`/`hide_empty` on a
`{ token = … }` entry (draws a fixed glyph such as `▮ ` in the rule's color instead of the value; an empty value
drops out), the `fill` row item (takes the width left on the line, pushing the rest right; `char` for a rule) and
the `toggle_sidebar_focus` action (`prefix shift+f`, `ctrl+a w f`: the Spaces list keeps only what needs you, plus
the focused space), and workspace groups (`workspace create --group`, `workspace set-group`, `group
report-metadata`; `[ui.sidebar.groups]` draws a header per group with `gap` and `auto_collapse_after`), `dim_idle_after`
on space rows and `{group}`/`{$name}` in `window_title`. It replaces the Homebrew binary, so `brew upgrade herdr` or
`brew reinstall herdr` brings back the official build, where those options and leaves stop working until the
commits are rebased and rebuilt; the original 0.9.5 binary is kept in `~/.local/share/herdr-local/`. To switch
a running server, `herdr server live-handoff --import-exe <binary>`, then reopen Ghostty (the tab bar and
popups are drawn by the client, which only picks up the new binary when it reattaches). Installing the build:
the Cellar file and its `bin/` folder are read-only, and macOS kills a binary overwritten in place (exit 137),
so remove it and copy a new file, then sign it ad hoc: `chmod u+w <bin> <bin>/herdr && rm <bin>/herdr && cp
target/release/herdr <bin>/ && codesign --force -s - <bin>/herdr && chmod 555 <bin> <bin>/herdr`.
herdr is pinned in Homebrew (`brew pin herdr`) so `brew upgrade` leaves the local build alone. For a new herdr
release: rebase `keveen/main` on the new tag and rebuild, then `brew unpin herdr && brew upgrade herdr`, copy
the new binary over the one in the new Cellar folder, `herdr server live-handoff --import-exe <it>`, reopen
Ghostty and `brew pin herdr` again.
herdr's native prefix is `ctrl+b` (its default; `prefix ?` shows every key): it is what the keyboard's
Fluxo layer sends (macro `hx`) and covers what has no API (detach, settings, copy mode). In the table
below, `prefix` = `ctrl+b`.

<details>
<summary>which-key map (generated by <code>whichkey.py doc --write</code>)</summary>

<!-- whichkey:begin -->
| Keys | Action |
| --- | --- |
| `ctrl+a w` | **workspaces** |
| `ctrl+a w w` | switch workspace |
| `ctrl+a w n` | new workspace |
| `ctrl+a w r` | rename workspace |
| `ctrl+a w x` | close workspace |
| `ctrl+a w j` | next workspace (menu stays open) |
| `ctrl+a w k` | previous workspace (menu stays open) |
| `ctrl+a w g` | herdr navigator |
| `ctrl+a w p` | sidebar picker |
| `ctrl+a w f` | sidebar focus mode (only what needs you) |
| `ctrl+a t` | **tabs** |
| `ctrl+a t t` | switch tab (`^b ^a`) |
| `ctrl+a t n` | new tab |
| `ctrl+a t r` | rename tab |
| `ctrl+a t x` | close tab |
| `ctrl+a t h` | move tab left |
| `ctrl+a t l` | move tab right |
| `ctrl+a t 1` | tab 1 |
| `ctrl+a t 2` | tab 2 |
| `ctrl+a t 3` | tab 3 |
| `ctrl+a t 4` | tab 4 |
| `ctrl+a t 5` | tab 5 |
| `ctrl+a t a` | previous tab |
| `ctrl+a t p` | next tab |
| `ctrl+a T` | **tasks** |
| `ctrl+a T t` | task hub: all tasks and epics (`^b ^t`) |
| `ctrl+a T n` | new task (ticket, title, repos) |
| `ctrl+a T c` | capture to the task log (`^b ^n`) |
| `ctrl+a T a` | add a repository to the task |
| `ctrl+a T i` | new task from an issue |
| `ctrl+a T r` | review a PR (task's reviewer agent) |
| `ctrl+a p` | **panes** |
| `ctrl+a p v` | split right |
| `ctrl+a p s` | split down |
| `ctrl+a p z` | zoom |
| `ctrl+a p r` | rename pane |
| `ctrl+a p x` | close pane |
| `ctrl+a p b` | bring a pane from another tab |
| `ctrl+a p e` | copy mode (v selects, y copies) |
| `ctrl+a p o` | scrollback in the editor |
| `ctrl+a p h` | move to the left edge |
| `ctrl+a p j` | move to the bottom edge |
| `ctrl+a p k` | move to the top edge |
| `ctrl+a p l` | move to the right edge |
| `ctrl+a p c` | clear the pane screen |
| `ctrl+a p w` | **swap with a neighbor** |
| `ctrl+a p w h` | left |
| `ctrl+a p w j` | down |
| `ctrl+a p w k` | up |
| `ctrl+a p w l` | right |
| `ctrl+a p f` | **focus (h/j/k/l, stays open)** |
| `ctrl+a p f h` | left |
| `ctrl+a p f j` | down |
| `ctrl+a p f k` | up |
| `ctrl+a p f l` | right |
| `ctrl+a p f n` | next pane |
| `ctrl+a p f p` | previous pane |
| `ctrl+a p f u` | last used pane |
| `ctrl+a p R` | **resize (h/j/k/l, stays open)** |
| `ctrl+a p R h` | divider ← |
| `ctrl+a p R j` | divider ↓ |
| `ctrl+a p R k` | divider ↑ |
| `ctrl+a p R l` | divider → |
| `ctrl+a p R m` | herdr resize mode |
| `ctrl+a a` | **agents** |
| `ctrl+a a a` | what needs you (`^b o`) |
| `ctrl+a a l` | list / jump to agent |
| `ctrl+a a n` | new claude alongside |
| `ctrl+a a j` | next agent |
| `ctrl+a a k` | previous agent |
| `ctrl+a a o` | go to the last notification |
| `ctrl+a g` | **git** |
| `ctrl+a g g` | lazygit (`^b ^g`) |
| `ctrl+a g p` | current branch PR (`^b ^r`) |
| `ctrl+a g d` | gh dash (PRs · Issues · Boards) (`^b ^p`) |
| `ctrl+a g w` | **worktrees** |
| `ctrl+a g w n` | new worktree |
| `ctrl+a g w o` | open worktree |
| `ctrl+a g w x` | remove worktree |
| `ctrl+a g w c` | create (herdr dialog) |
| `ctrl+a g w a` | open (herdr dialog) |
| `ctrl+a g w r` | remove (herdr dialog) |
| `ctrl+a o` | **open** |
| `ctrl+a o y` | yazi (files) (`^b ^e`) |
| `ctrl+a o d` | lazydocker (`^b ^d`) |
| `ctrl+a o s` | lazysql (`^b ^s`) |
| `ctrl+a o r` | resterm (collections) (`^b ^u`) |
| `ctrl+a o p` | wiipo-pulse (q hides, Q quits) (`^b ^w`) |
| `ctrl+a o k` | keyboard map (`^b ^k`) |
| `ctrl+a o f` | floating shell (`^b f`) |
| `ctrl+a s` | **system** |
| `ctrl+a s r` | reload config |
| `ctrl+a s c` | edit config.toml |
| `ctrl+a s m` | edit this menu |
| `ctrl+a s h` | help: every herdr shortcut |
| `ctrl+a s s` | herdr settings |
| `ctrl+a s b` | show/hide the sidebar |
| `ctrl+a s q` | detach (closes the window) |
| `ctrl+a s t` | **terminal theme** |
| `ctrl+a s t p` | Prometheus |
| `ctrl+a s t c` | Catppuccin Mocha |
| `ctrl+a s t k` | Kanagawa Wave |
| `ctrl+a s t g` | Gruvbox Dark |
| `ctrl+a s t z` | Zenwritten Dark (gray) |
| `ctrl+a ^a` | send ctrl+a to the pane (start of line) |
| `ctrl+a ?` | what only the native prefix has (ctrl+b) |
<!-- whichkey:end -->

</details>

AeroSpace keeps only `alt-h/j/k/l` (window focus); everything else uses `ctrl+alt+⌘` (sent by the keyboard's Fluxo layer), which leaves `alt+1..9` to herdr. Workspaces: 1 code, 2 infra, 3 term, 4 personal, 5 client, 6 work, 7 observability, 8 obsidian, 9 scratch. 4/5/6 are Chrome profiles (`aerospace/scripts/chrome-profile.sh <workspace> <profile name>`: goes to the workspace and opens a window of that profile if it has none; new windows are routed by the profile at the end of the title). `ctrl+alt+⌘+shift+I` enters the infra mode: then `w` opens the Wiipo infra workspace (resterm · lazysql · lazydocker · gh dash, with Boards) and `p` the personal one, `infra-personal` (gh dash · lazydocker). `aerospace/scripts/infra.sh` opens each tool in its own Ghostty window (no herdr) with the direnv environment of `~/Documents/wiipo` or `~/Documents/personal`, so gh, AWS, databases and Kibana are the right accounts, all in an accordion ("carousel", `alt-h/l` between them); pressing it again only focuses the workspace. Any workspace: `ctrl+alt+⌘+W` then `a` for accordion, `b`/`v` back to tiles. Also `ctrl+alt+⌘` + `F` fullscreen, `B` previous workspace, `T` float/tile, and the `S`/`W`/`R`/`M` modes (service, windows, resize, move). `ctrl+alt+⌘+V` is Vorssaint's clipboard history (set in Vorssaint → Settings → Clipboard history).

| Keys | Action |
| --- | --- |
| `prefix c` / `prefix n` / `prefix p` | New / next / previous tab |
| `prefix v` / `prefix -` | Split right / down |
| `prefix h/j/k/l` | Move between panes |
| `prefix z` | Zoom pane |
| `prefix w` / `prefix g` | Workspace picker / goto |
| `prefix shift+n` | New workspace |
| `prefix a` / `prefix shift+a` | Next / previous agent (sidebar is sorted by attention: blocked first) |
| `alt+1..9` | Switch to herdr workspace N (epic control or open task, in sidebar order) |
| `prefix shift+g` / `prefix ctrl+o` / `prefix ctrl+x` | New / open / remove git worktree (as a workspace) |
| `prefix o` | Jump to the agent from the last notification |
| `prefix ctrl+a` | Tab picker (same as `ctrl+a t t`) |
| `prefix b` | Toggle sidebar |
| `prefix f` | Floating shell popup |
| `prefix ctrl+g` / `prefix ctrl+d` | lazygit / lazydocker popup |
| `prefix ctrl+s` / `prefix ctrl+p` | lazysql (secrets from Keychain) / gh dash popup (PRs · Issues · Boards) |
| `prefix ctrl+t` | Task picker: tasks, projects, zoxide folders (`ctrl-n` new task, `ctrl-x` close task) |
| `prefix ctrl+n` | Quick capture: one line into the current task's log, or the Inbox |
| `prefix ctrl+e` | yazi file manager popup in the pane's folder (`c c` copies the path) |
| `prefix ctrl+k` | Keyboard map (←/→ switch layers) |
| `prefix ctrl+r` | Panel of the PR of the focused pane's branch (`pr-view`) |
| Ctrl+click on a GitHub PR/issue link | Same popup for that PR/issue |
| `prefix [` | Copy mode (`v` select, `y` copy) |
| `prefix q` | Detach |
| `prefix shift+r` | Reload config |
| `prefix shift+h/j/k/l` | Move the pane to the left/bottom/top/right edge, full height/width (like Neovim `ctrl-w H/J/K/L`) |

### Keyboard (Crosses, ZMK)

The split keyboard ([zmk-for-crosses](https://github.com/KeveenMenezes/zmk-for-crosses), layout in `img/crosses.svg`) sends these shortcuts in one press from the home position:

- **Herdr prefix:** the key above the left pinky (left of `Y`) sends `ctrl+a`; it is the only herdr key on the base layer.
- **Mission Control:** the left pinky outer home key (left of `H`) sends `ctrl+↑`, like the Mac's F3 key.
- **Copy / paste:** the inner column under the left index sends `⌘C` (top row) and `⌘V` (bottom row).
- **Fluxo layer:** hold the left outer thumb (tapping it still gives sticky punctuation).
	- **Left hand, herdr:**
		- top row: PR of current branch · yazi · lazygit · previous tab · next tab · split right
		- home row: quick capture · show/hide sidebar · sidebar picker · pane ← · pane → · split down
		- bottom row: keyboard map · goto · gh dash · pane ↓ · pane ↑ · floating shell
		- tabs ◀ ▶ sit above panes ← → (`E`, `A`), panes ↓ ↑ below them (`J`, `K`): the shape of the number layer's arrows; the inner index column makes room (split right, split down, floating shell)
	- **Right thumbs:** task hub · tab picker · notified agent.
	- **Right hand, AeroSpace** (sent as `ctrl+alt+⌘`): workspaces on the same keys as the digits of the number layer (code 1 … scratch 9; 4/5/6 = Chrome profiles personal/client/work), the service/windows/resize/move modes and, in the outer two columns, fullscreen · previous workspace · resize · clipboard (Vorssaint) · infra screen · float/tile.
- **Func layer** (sticky): left home row `ão` (index) and `ões` (middle), volume −/+ and mute around them; bottom row previous · play/pause · next · microphone mute (toggles the input volume via `aerospace/scripts/mic-toggle.sh`, bound to `ctrl+alt+⌘+shift+M`). F-keys on the right in numpad shape; Bluetooth on the left top row; brightness and screenshots on the thumbs. For `ão`/`ões`: the sticky `Func` key, then one key. Other accents use the dead keys (`'`, `~`, `^` and `` ` ``) of the punctuation layer with the macOS "Brazilian – Pro" input source. macOS must see the keyboard as ANSI (`/Library/Preferences/com.apple.keyboardtype`, value 40); as ISO it swaps `` ` ``/`~` for `§`/`±`.
- **Trackball:** moving it turns on the Mouse layer (ZMK `zip_temp_layer`) for 450 ms after the last movement, but only if no key was pressed in the previous 400 ms, so a ball that wobbles while typing does not trigger it. In that layer the left thumbs are right click · Scroll (hold and roll) · click; any other key turns the layer off and types normally. The base layer has no mouse keys.
- **Repeat key:** the base layer's top outer-right key repeats the last key (double letters, repeated shortcuts).
- **AeroSpace vs herdr:** AeroSpace gets `ctrl+alt+⌘` from the Fluxo layer; `alt+1..9` (number layer + sticky Alt) switches herdr workspaces.

### Keyboard firmware over Bluetooth (no cable)

The keyboard's bootloader (Adafruit nRF52) can take firmware over Bluetooth. On the `Func` layer, the left
top outer key reboots **the left half** into the bootloader's Bluetooth mode (ZMK's reset behavior with
`type = 0xA8`, the bootloader's `DFU_MAGIC_OTA_RESET`), and the right top outer key reboots **both halves**
into it (`&otaall`, see below).

1. `kb-ota fetch` downloads the latest green CI build of branch `36` (`--branch` for another) into `~/Downloads/firmware-crosses/firmware/`. Or skip this step: `kb-ota send right --latest` fetches and sends in one go.
2. `kb-ota package` builds `~/Downloads/firmware-crosses/ota/crosses_{left,right}-ota.zip`. These are Nordic
   legacy DFU packages: the image from `0x26000`, device type `0x0052`, SoftDevice `0xFFFE` and CRC16,
   made with the Python standard library only. `kb-ota verify <zip>` checks a package.
3. `kb-ota send left` (or `right`, or `both`), then press `Func` + the top outer key (left: left half only;
   right: both halves). The upload starts by itself
   over the Mac's Bluetooth (`bin/kb-ota-ble.swift`, CoreBluetooth only, compiled once into
   `~/.cache/kb-ota`), implementing the bootloader's Nordic legacy DFU: start → init packet → image in
   20-byte packets with receipts every 10 → validate (CRC16) → activate. Without a Mac, the
   **nRF Connect** phone app (DFU) also takes the zip.
   Both bootloaders advertise the same name (`AdaDFU`), so `kb-ota` tells the halves apart by their
   Bluetooth identity, kept in `~/.config/kb-ota/halves.json`. It learns them by itself: with one half in
   OTA mode, the right half (the central) still connected to the Mac means it is the left one, and a
   dropped link means the right one; with both in OTA mode and one already known, the other is the other
   side. `kb-ota learn` only does that, without writing anything. It never writes a firmware into a half it
   cannot identify, or into the wrong one (the left firmware in the right half makes it a second left one,
   which then needs the USB cable: double-press reset and copy `crosses_right-nice_nano_v2-zmk.uf2` to the
   `NICENANO` drive).
   - `Func` + the **left** top outer key (`&ota`) puts only the left half into OTA mode.
   - `Func` + the **right** top outer key (`&otaall`, a small behavior in the keyboard repo) puts **both**
     halves into OTA mode: the right forwards it to the left and reboots 500 ms later.
   - `kb-ota send both [--latest]`: once both halves are known, one `Func` + right corner and it writes the
     left and then the right, each with its own firmware. Until then it goes left (left corner) and then
     right, asking you to confirm in between, and learns both on the way.

If a transfer fails, the half stays in the bootloader's Bluetooth mode. After 6 minutes without
activity, the bootloader drops the broken transfer and restarts in Bluetooth mode
(`DFU_TIMEOUT_INTERVAL`). `kb-ota send` waits for that by itself when it finds a half-finished
transfer. It never sends the DFU "system reset" command: that reboots without the OTA flag and,
with no valid app, the nice!nano comes back in USB mode (cable only). Receipts every 4 packets:
the bootloader's BLE receive queue has 8 slots. The cable is needed once, to install a firmware that has the `OTA` key.

## Tasks

Work is organized as **Epic → Task → role agents**, so each conversation stays about one thing and its
knowledge lives in files instead of a long chat that keeps getting compacted.

- **Epic:** `$TASK_ROOT/_epics/<id>/EPIC.md` (goal, task list, shared decisions, log). Work epics come from
  Azure Boards: `task` walks the work item's parents (read-only `az boards`) up to the Epic. Personal epics are
  GitHub issues labeled `epic`, and their tasks are sub-issues.
- **Task:** `$TASK_ROOT/<ticket>-<slug>/` holds `TASK.md` (Context, Repositories, Decisions, Next step, Log;
  `epic:`, `parent:` and one `session_<role>` per agent in the front matter), a `CLAUDE.md` that imports it,
  `.claude/settings.json` with the SessionStart, PostToolUse and Stop hooks, and one git worktree per repository on
  `<prefix>/<ticket>/<slug>`.
- **Notes vault (task v2 storage, baton ADR 0007):** with `TASK_NOTES` set (`TASK_PERSONAL_NOTES` for the personal
  space; passed to baton as `BATON_NOTES`) the notes leave the code folders: a task's note is
  `$TASK_NOTES/tasks/<id>/<id>.md` (with `<id>.log.md`, `.task/`, `analises/`), an epic's
  `$TASK_NOTES/epics/<id>/<id>.md`, and the front matter says `epic: "[[<epic>]]"`, so the vault opens in Obsidian
  as a small epic ↔ task graph with no code in it. The code folders stay (`$TASK_ROOT/<id>/` with the worktrees,
  `CLAUDE.md` and `.claude/`; `$TASK_ROOT/_epics/<id>/` for the controller), so agents keep their working folder and
  resume their sessions. Their CLAUDE.md names the note instead of importing it (the hooks find the note from that
  line), the role agents start with `--add-dir <the note's folder>` (read and edit without a prompt; in
  `.claude/settings.json` an added directory makes Claude ask the trust question in every new task folder), and the
  SessionStart hook brings the note in on every start. Both layouts work at once; `task new` and
  `task epic new` use the vault when it is set. `task doctor migrate [<id>…|--all] [--apply] [--include-idle]`
  (baton) moves the older tasks and epics: a dry run first, idempotent, and it leaves a task alone while one of its
  agents is working or waiting, or idle but live (its session holds the old note; `--include-idle` migrates anyway
  and lists the sessions to restart).
  Other files in the folder (qa/, inputs, credentials) stay with the code.
- **The front matter is the query surface (baton ADR 0008):** a task's `stage:` (build/check/ship/done/discarded/
  paused, `""` before the first) lives only in its note's front matter, written by `task stage`/`ready`/`approve`,
  `task close` (done) and an upstream item finished (`mark_done_if_finished`: done); `.task/state.json` keeps the
  history, rounds, the ready proposal and the check phase, without a stage. `status:` is gone from task notes (a
  `closed:` date marks a closed task, `parked:` stays a date of its own); `repos: [..]` and `prs: ["url"..]` are
  inline lists written only by `task` (new/add-repo/close, PR sync). Every reader (bash, hooks, `stats.py`, baton)
  still takes an older note (`status:` plus the stage in state.json). In the vault, `bases/tasks.base` (Obsidian
  Bases, a core plugin: open tasks by stage and by epic, parked, closed) is generated by `task doctor vault
  [--apply]`, and an epic's Tasks block is an embedded base filtered by `epic == this`
  (`task/templates/epic-tasks.base.md`, the same text as baton's), so `epic sync` rewrites the block only in epics
  of the old layout. `task doctor migrate` also converts notes already in the vault (status → stage, state.json's
  stage dropped, repos, the epic's view) and writes the `.base`.
- **200k window for role agents:** `opus`/`sonnet` run with a 1M window by default; every role agent starts with
  `--settings task/roles/settings-200k.json` (`CLAUDE_CODE_DISABLE_1M_CONTEXT=1`), so auto-compaction plus the
  TASK.md / EPIC.md the SessionStart hook re-injects keep sessions short. `TASK_1M_<role>=1` keeps 1M for a role.
- **Memory stays small:** TASK.md / EPIC.md are read on every call of their sessions, so their Log keeps only the
  newest 8 entries (`TASK_LOG_KEEP`); `task log "<text>"` (every Log line `task` writes, and `task capture`) appends one
  and moves the oldest, in order, to `LOG.md` in the same folder, which no session imports. `task compact-memory
  [--dry-run]` rotated the existing files once (it skips tasks whose agent is working or blocked). `task lint
  [--all]` warns when TASK.md passes 12 KB or EPIC.md 10 KB, naming the biggest sections (long reviews or
  inventories belong in `analises/*.md`, linked); the PostToolUse hook rotates and lints TASK.md after every
  edit and tells the agent when it passes the limit.
- **The Log writes itself:** agents never call `task log`. Stages, approvals, criteria and findings log from code;
  the PostToolUse hook (`task/hooks/post-tool.sh`, matcher `Bash|Edit|Write|MultiEdit`) adds `pushed <repo>
  <branch> @<sha>` after a `git push`, `PR opened: <url>` after `gh pr create`, and `tests green in <repo> @<sha>:
  <command>` after a test run with no failure in its output (npm/pnpm/yarn/bun test, pytest, go test, cargo test,
  dotnet test, rspec, jest/vitest, make test|check, `*e2e.sh`/`*unit.sh`), never the same line twice in a row
  (`.task/autolog.json`). `TASK_POST_HOOK=off` turns it off.
- **Next step, half generated:** its first line is the agent's sentence (the board, `task status` and auto-park
  read it); under it `task` keeps a block between `<!-- auto:start … -->` and `<!-- auto:end -->` (stage, round,
  plan and check, acceptance count, pending criteria, open findings, PRs), rewritten on every stage change,
  approval, criterion, finding and PR sync, and on each Stop. Role briefings carry the same summary with the criteria
  and findings in full, and the SessionStart hook adds a `Task cycle now: …` line, so agents don't look them up.
- **baton (task v2, Go):** `log`, `lint`, `compact-memory`'s rotation, the Next step block, the cycle summary,
  `accept`, `review-finding`, `stage`, `ready`, `approve`, `map` (its `render` too, drawn in Go without graph-easy;
  `--watch` stays here), `status` and `list` (so the board and the hub), `stats`, the PR lines and the tracker
  (`__tracker-start`; Azure Boards wiql, items and create, the token in a header) run
  [baton](https://github.com/KeveenMenezes/baton) when it is in `PATH` (`go install
  github.com/KeveenMenezes/baton/cmd/baton@latest`), with the same output; `task/baton.sh` passes it the roots
  (`BATON_ROOTS`). baton runs on herdr the effects of a cycle move that find the task already open (relabel,
  notifications, the implementer's messages, roles parked, started and briefed, the tester's preflight and start);
  the ones it hands back (close, park, the map pane, a task that is not on screen) come in the `BATON_EFFECTS` file and
  `task/baton.sh` runs them. `TASK_BATON_EFFECTS=bash` sends every effect back to the bash. `task watch` runs
  `baton watch` (same stamps, log and launchd label; it calls back `task epic sync --all`, `task autopark` and the
  hidden `task __cycle-tick <id> [--sync]`). `TASK_BATON=0` keeps the bash path, `TASK_BATON=1` requires baton, `TASK_BATON_BIN` picks the
  binary. A command the installed baton does not list in `baton help` (an older one) stays on the bash path until
  it is reinstalled. Both write the same files under the same locks while the port goes on.
  baton has its own config, `~/.config/baton/config.toml` (`baton config init`, `check`, `show`: spaces with root,
  repos, tracker and accounts, roles, limits, watch), so it also runs without this script; when `task` calls it the
  environment wins (`BATON_ROOTS` and the values `task/baton.sh` passes), so `config.sh` stays the source for `task`.
  A value `config.sh` sets but does not pass to baton (it sets them without export, e.g. `TASK_MODEL_<role>`) is
  taken from `config.toml` when there; `baton config show` says where each value came from. An invalid
  `config.toml` stops every baton command (`baton config check` names the error). This repo versions it as
  `baton/config.toml` (linked by `install.sh`): the Claude accounts, the work space's preflight checks
  (`[[preflight]]`: the VPN and the DB tunnel, shell commands with a message) and the tester's Wiipo tools
  (`[roles.tester] brief`: swap, wsql, lookup); none of those values is in the code any more, here or in baton.
  `task preflight` asks baton (`baton preflight`), which runs those checks and the GitHub one.
  **Life cycle (Phase 5a, baton ADR 0011):** `open`, `park`, `autopark`, `agent` (a task's roles; the controller
  stays here until 5c), `bg`, `run-tab`, `panels`, `new` (and `new-wizard`, `new-from-issue`, `new-from-item`,
  `review`), `add-repo`, `close`, `path`, `epic list|open|sync|new|close|relayout` (`epic open --agent` starts the
  controller here after baton opens the screen; `epic pick` stays here), `move`, `relink`, `pr …`, `pr-body`,
  `issue-new`, `tickets`, `handoff`, `capture`, `compact-memory` and `migrate-stage` (`baton doctor …`; its
  `--unset-inferred` and `--to-3` stay here) run in baton on every multiplexer (herdr, tmux, none), and so do the
  `exit` and `map-pane` effects. The roles and
  templates are embedded in baton: `task/roles/` and `task/templates/` stay as the bash path's copies until the
  bash is retired (5c), and `TASK_ROLES_DIR` passes to baton only when set. A machine's overrides go in
  `~/.config/baton/{roles,templates}/` (`<name>.md` replaces, `<name>.local.md` adds; `install.sh` links the ones in
  `baton/roles|templates/` of this repo, if any; `baton doctor roles` shows the source of each). The hooks of
  `.claude/settings.json` run `baton hook session-start|post-tool|stop|agent-state` (`$TASK_BATON_BIN`, default
  `baton`) when it is in `PATH` and `TASK_BATON` is not `0`, and the `.sh` otherwise (an older baton without `hook`
  too); `baton doctor hooks [--apply]` rewrites the settings of every
  task and epic (a dry run by default).
- **Spaces:** work (`TASK_ROOT`, Azure, `feature/`) and personal (`TASK_PERSONAL_ROOT` under
  `~/Documents/personal`, GitHub, `feat/`). The folders' `.envrc` pick the gh and Claude accounts, so agents
  only need the right working folder.
- **herdr: only work in progress is on screen.** `task epic open` opens the epic's `control` tab: the **hub pane**
  and, on demand, the **controller** agent on its left (plans, splits, decides; doesn't edit code nor do the
  mechanical work): `task epic open <epic> --agent`, `C` in the hub, or `task agent <epic> controller`. A task
  comes on screen when `task open` / `task agent` needs it (the controller, when running, creates it with `--no-focus`), with
  its **role agents**: the implementer in the task's tab, and the reviewer and the tester always in their own tab
  (`review` / `test`), never as a split.
  - **With herdr workspace groups** (`workspace create --group`, from the fork): the epic is a sidebar group
    named by its short name (`RC16`, `Ambiente`) holding its control workspace `controller`; each open task is its
    own workspace in that group, named after its id split after the number (`8880 migracao-plataforma`,
    `dotfiles-2 organizacao-epics`), with the tabs `dev` (the implementer and the panels), `review`, `test` and `bg`
    (background-task panes). Lookups also accept the older names (`<SHORT> · <title>`, `6424 · inatividade · build`).
  - **Without them** (feature-detected; `TASK_LAYOUT=tabs` forces it): one workspace per epic with the
    `control` tab, a tab per open task, and its `<label> · review|test|bg` tabs.
- **Park:** `task park <id>` closes what the task has on screen and keeps the worktrees, TASK.md (`parked:` in
  the front matter + a Log line) and the role sessions; the next `task open` / `task agent` brings it back with
  the same conversations (resumed by id). It refuses while an agent is working or blocked, and while a pane runs
  something other than a shell (`--force` closes those).
- **Auto-park:** tasks done upstream, or idle for 8 hours (`TASK_PARK_HOURS`; idle = newest of TASK.md and the
  role transcripts) that have a TASK.md Next step, are parked by `task autopark`, which runs from
  `task epic open`, `task epic sync`, every 15 minutes inside the running board or hub, and from `task watch`
  (one shared 15-minute clock, so they never run twice). A working or blocked agent is never parked.
- **`task watch`:** a light daemon, so nothing waits for a panel to be open. Every minute (`--interval S`):
  `task epic sync --all` every 15 minutes (`TASK_WATCH_SYNC_EVERY`), auto-park, the PR sync and nudges of the
  tasks in ship (the cycle tick), and a herdr notification once per blocked agent. Without herdr it skips the
  herdr part. `task watch --once` runs one pass; `task watch install|uninstall|status` manages the launchd agent
  (`task/launchd/task-watch.plist`, label `dev.task.watch`, log `~/Library/Logs/task-watch.log`). With a baton
  that has `watch`, all of it runs `baton watch`, and `install` writes a plist that runs baton (reinstall after
  moving a space: the plist keeps the roots).
- **WIP limit:** opening a 4th task in an epic (`TASK_WIP_LIMIT`, 3) warns and suggests the idlest task to park;
  it never refuses.
- **The hub (`ctrl+a T t`, `task pick`):** one screen for every task and epic, grouped by epic. Each row: on
  screen / parked, the cycle stage, a **⚑ needs you** tag (approve plan, ship?, a proposal, blocked env, blocked
  agent), the live roles (working green, blocked red), an upstream badge (PR, checks, Azure state, from the PR cache:
  `?` until known, never a network wait; refreshed in the background, `ctrl-r`) and the Next step; the tasks that
  need you come first. The preview shows the cycle, the PRs, the map's work order and the worktrees. Keys: `enter`
  open · `y` approve · `s` stage · `h` history · `p` park · `x` close · `e` edit TASK.md · `R` a role · `m` move ·
  epics `S` sync · `C` controller · `X` close · `n` new task · `N` new epic · `A` auto-park · `ctrl-a` done tasks ·
  `/` search · `?` keys (park and close ask first).
- **The hub pane:** in every epic's control tab (next to the controller when it runs): the epic's tasks by Azure/GitHub column
  (planned / in progress / review / test / done, from upstream only: Azure `System.State`, the GitHub issue, its
  labels and PRs; agents, screen state and the cycle stage never move a row). It stays open, reloads itself every
  30 seconds (`TASK_HUB_REFRESH`) and runs the epic's auto-park every 15 minutes. `task board` still prints the
  columns for scripts (`--json`, `--once`).
- **Background panes:** the `background-panes` skill, inside a task, puts its monitors in the task's `bg` tab
  (`task bg` prints its first pane) instead of next to the agent.
- **Run tab:** the `run-panes` skill puts the apps the user asked to run in the task's `run` tab (`task run-tab`
  prints the workspace and the tab label: `run`, or `<task> · run` in the tab layout), one pane per app; park and
  close count it like the other tabs (a running app keeps auto-park away).
- **Moving an existing epic:** `task epic relayout <epic>` prints the plan (park / move / keep / stay) and
  `--apply` runs it: idle and done tasks are parked, open ones move into their own workspace with
  `herdr pane move` (the agents keep running), and a task with a working or blocked agent is left as it is.
- **Sessions that stay:** every agent has one Claude session for good. The first start uses
  `--session-id <uuid>` (stored in TASK.md / EPIC.md), later ones `--resume <uuid>`, always in the task (or
  epic) folder, with `--append-system-prompt-file task/roles/<role>.md`. Closing a pane or the tab loses
  nothing: `task agent` brings the same conversation back. If an agent was `/clear`ed, its new session is
  adopted.
- **Controller → roles:** the controller runs `task agent <id> <role>` (starts or finds the agent, prints its
  name) and `herdr agent prompt <name> "…" --wait`, then reads TASK.md. No subagents for task work. It is for
  planning moments; routine status is `task status [--pr]` (`ctrl+a T o`), computed without tokens.
- **Models per role:** `TASK_MODEL_<role>` / `TASK_EFFORT_<role>` in the config. Implementer and reviewer use
  the account default (Opus); controller and tester run Sonnet with medium effort.
- **Long conversations:** native auto-compaction (role agents run with the 200k window) keeps them going; when
  one gets long, the agent brings TASK.md up to date and suggests `/clear`. After a `/clear`, `task agent` adopts the
  new session and keeps the old ids in `previous_<role>`, so `task stats` still counts them for the role.
- **Finished upstream:** `task epic sync` marks a task `done` when its work item / issue is closed; done tasks
  are parked (`task close` still removes their worktrees).
- **Cheap lookups:** `claude/agents/lookup.md` (Haiku, read-only) answers Kibana / Azure / PR questions with
  a short summary, so large raw outputs stay out of the main context.
- **EPIC.md in every task agent:** a CLAUDE.md import from outside the folder makes Claude ask about external
  imports in every new folder, so the SessionStart hook adds EPIC.md instead (on start, resume and clear), and
  after a compaction it adds the current TASK.md too.
- **Task cycle:** build → check → ship; exits done / discarded / paused. The user is called at two gates: the
  **plan** (the implementer writes `## Plan` in TASK.md, adds the acceptance criteria with `task accept . add` and
  asks with `task ready . build`; `y` in
  the hub or the cycle panel, or `task approve <id>`) and **ship**. After the approval the implementer codes, tests
  and documents, then `task ready . check` starts the **check** by itself: a fresh reviewer (effort high, the
  review skills) records findings with `task review-finding` (`.task/review.json`); an open blocking finding sends the
  task back to build (round + 1, the plan stays approved); otherwise `task preflight` (the `[[preflight]]` checks of
  `baton/config.toml` and GitHub; else "blocked: env") and the tester runs the acceptance criteria, recording each with `task accept . pass|fail`; a
  failure goes back to build by itself, all clear proposes ship. In ship, a colleague's PR round goes back to build and the plan is approved again. The state is
  `.task/state.json`, written only by `task` under a lock; the stage is never derived from Azure/GitHub; older
  6-stage values still read (`task migrate-stage --to-3` rewrites them).
- **Proportional check:** the plan says `check: yes|no` with one line why (yes for a large or risky change, money,
  data, infra or several systems; no for a small, local, low-risk one): `task ready . build --note "plan: …" --check
  "no: <why>"`. The user's approval stores it in `state.json` (`y`, or `task approve <id> --check yes|no`; `k` in the
  cycle panel flips it at the gate; `task stage <id> --check yes|no` overrides it later). With check no, `task ready
  . check` goes straight to ship (logged; `task stats` counts it as a skipped check). The reviewer skips style and
  reports only correctness, security, data and behaviour problems.
- **Acceptance criteria:** `.task/acceptance.json`, Anthropic's feature_list format (`[{id, description, steps,
  passes}]`, plus the tester's note): JSON because an agent is less likely to rewrite it by accident than a Markdown
  section. The implementer adds them at plan time (`task accept . add "<criterion>" --step "…"`), only the tester
  flips them (`task accept . pass|fail <id> --note "<evidence>"`), only `task` writes the file (under a lock).
  `task status`, the hub and the cycle panel show "N/M passing"; the ship gate warns when not all pass (never
  refuses). TASK.md's `## Acceptance` is the line `task accept . list`; older tasks keep their Markdown list until
  their next plan.
- **Roles per stage:** build and ship belong to the implementer (one session, resumed); check to a fresh reviewer
  and then the tester (its own session), each briefed when its part starts and in its own tab. The previous role's
  pane is closed (its session kept) unless it is working or blocked. A Stop hook in each task folder refreshes the
  Next step block and reminds the agent once per stage to rewrite Next step's first line and to call `task ready`;
  it never loops (`task hooks --apply` writes the hooks into existing folders). The hooks always point at the home
  checkout (`TASK_DOTFILES`, `~/dotfiles`) when it has them, so a task made or synced from a worktree of the dotfiles
  does not break once that worktree is gone.
- **Cycle panel keys:** `y` approve the plan / confirm ship or a proposal · `k` check yes/no · `g` then `b`/`c`/`s`/`d`/`x`/`p` jump
  to a stage · `p` pause · `s` ask the implementer to propose a stage · `c` PR comments · `a` approve drafts · `?`
  help (an unusual step needs the key twice).
- **PR rounds:** in ship, the cycle panel refreshes the task's PR every 5 minutes (`task pr <id> sync`: reviews,
  comments and inline comments, with each folder's gh account; when gh fails the last data stays, marked stale) and
  shows "N new comments" as input; `c` sends them to the implementer, which triages them (a question → a reply draft
  in `.task/drafts/reply-<id>.md`; a change → `task ready . plan`, a new round; a disagreement → for the user). `a`
  shows what would go out and, pressed again, posts the replies and re-requests review; after 24 working hours
  without an answer a nudge is drafted and `a` copies it (never posted). A merged PR shows as information; `y` exits
  to done. `task pr-body <id>` prints the description (summary + the change map as Mermaid); `--post` replaces the
  PR's description after the user confirms. Nothing reaches GitHub without the user's key press or confirmation.
- **Epics and accounts:** `task epic new` (no arguments: a wizard) takes `--github owner/repo "title"`, `--local
  "title"` or `--azure <epic work-item id>`; `task epic close <epic>` archives an epic whose tasks are all closed,
  done or parked into `_epics/_archive` (its workspace closes only when its agents are idle; the GitHub issue closes
  only with `--close-issue` and a confirmation); `task move <task> <epic>` changes the task's epic, both EPIC.md
  lists and its workspace's herdr group (the GitHub sub-issue moves only with `--relink` and a confirmation; Azure
  parents are left to Azure). The cycle panel and the board header show the account: the work name (amber) or
  `personal` (cyan).
- **The numbers:** `task cycle <id> --history [--json]` lists every stage change with the time spent per stage;
  `task stats` counts each call in its time window, the in-task share by tokens, hours per stage (exits left out),
  and per task the lead time build → ship, the user's gates and interventions, tokens, findings, rounds and checks
  skipped, plus the tooling hours and the agents' `task` calls per subcommand and per role (to compare before and
  after automating).
- **Short help:** `task help` lists the everyday commands; `task help --all` everything.
- **Change map (optional):** `.task/map.json`, only when the change touches three or more systems: nodes
  (external / service / data / flag / test / api, a one-line summary, status planned / doing / done / failed) and
  edges `A B` = A depends on B. `task map <id> render` draws it (baton's own layout; without baton, graph-easy:
  `task/deps.sh` installs Graph::Easy into `~/.local/perl5`), everything depending on a failed node shown as blocked; `order` is the work order,
  `mermaid` a flowchart for the PR description (`task pr-body`).
- **Task control tab (`TASK_CYCLE=1`):** the implementer on the left at full height; on the right the cycle panel
  (`task cycle <id> --watch`: stage strip, round, what waits on you, Next step) over the map panel when the task has
  a map. Both redraw only when their files change. `task panels <id>` adds them to a task already on screen (idle
  implementer only); `--rearrange` moves an older tab's map under the cycle panel.
- **Sidebar and bars (`task/visual.sh`):** the stage is never part of a name. `task` reports it as herdr metadata on
  the task workspace (`$stage` = build / check / ship / paused / none, `$needs_you` = ready while a `task ready`
  proposal waits for you) and the WIP on the epic's group (`$wip` = 2/3, `$wip_over` = 4/3 past the limit), on every
  stage change, ready, approval, open, park and close. The sidebar draws it as a colored bar before the name; the tab
  bar shows the focused task's trail (`● build ━ ○ check ─ ○ ship`) and `⚑ N` (proposals waiting + blocked agents);
  a proposal also raises a herdr notification (`8880 ready: check`). `task visual sync` re-reports everything (the hub
  runs it when it opens, and relayout after moving), `--dry-run` shows it, `--names` also renames and regroups live
  workspaces to the names above (label and group only: agents keep running, nothing closes).

  | Thing | Shape | Color |
  | --- | --- | --- |
  | agent state | herdr glyph (`status_indicators = "symbols"`) | herdr's |
  | build · check · ship | `▮` in the sidebar, `●` in the trail | `#29b8db` · `#ffc066` · `#98c379` |
  | paused · task without a stage | `▮` | `#6b6b6b` · `#333333` |
  | not a task (`controller`) | a blank of the same width | — |
  | blocked / past the limit | — | `#f44747` (only for this) |

| Command | What it does |
| --- | --- |
| `task new <ticket\|-> "<title>" --repo R [--repo R2] [--epic E\|gh:owner/repo#n] [--personal] [--base B] [--variant V]` | Folder, worktrees + branches, `.env*` copied, `TASK.md`; links the epic (Azure parents, or a new sub-issue) and opens the task tab |
| `task open <id> [--no-agent] [--no-focus]` / `task list [--all] [--json]` | Brings the task up (tab or workspace) + implementer, unparking it / tasks with epic, on screen (●), parked (◌) and live role states |
| `task park <id> [--force]` / `task autopark [epic…] [--dry-run]` | Parks a task (off screen, sessions kept) / parks those done upstream or idle >= 8h with a Next step |
| `task pick` / `task hub --pane <epic>` | The hub (ctrl+a T t) / the hub pane of an epic's control tab; `task board [epic] [--json\|--once]` prints the Azure/GitHub columns |
| `task stage <id\|.> [stage]` / `task ready <id\|.> <next> [--note T]` / `task approve <id>` | Shows or sets the stage (build check ship · done discarded paused) / the agent's signal (plan for approval, the check, ship) / approves the plan |
| `task review-finding <id> add\|set\|list` / `task preflight <id>` | The check's findings (`.task/review.json`) / the `[[preflight]]` checks of `baton/config.toml` and GitHub before the tester |
| `task epic new` / `task epic close <epic>` / `task move <task> <epic>` | New epic (wizard or flags), archive an epic, move a task between epics |
| `task panels <id\|.>` | Adds the cycle + map panels to a task already on screen (idle implementer only) |
| `task migrate-stage [epic] [--apply]` / `--unset-inferred` / `--to-3 [--apply]` | Empty state for tasks without one / unsets stages inferred from upstream / rewrites older values (all dry run by default) |
| `task cycle <id\|.> [--watch\|--json]` / `task map <id\|.> add-node\|add-edge\|set\|render [--watch]\|order\|mermaid\|show` | Cycle panel / change map |
| `task bg [id]` | First pane of the task's `bg` tab (created on demand) |
| `task epic relayout <epic> [--apply]` | Moves an existing epic to the current layout; dry run by default |
| `task visual sync [--dry-run] [--names]` | Re-reports the sidebar metadata (stage, needs_you, group WIP); `--names` also renames and regroups live workspaces to the short names |
| `task agent <id> [implementer\|tester\|reviewer] [--focus]` / `task agent <epic> controller` | Starts or finds a role agent (same session every time) and prints its herdr name |
| `task epic list\|open <epic> [--agent]\|pick` | Epics / the epic's control tab: hub pane, + the controller with `--agent` (task tabs come on demand) |
| `task watch [--once] [--interval S]` / `task watch install\|uninstall\|status` | The daemon: epic sync, auto-park, PR sync/nudge of tasks in ship, blocked-agent notifications; the launchd agent |
| `task doctor migrate [<id>…\|--all] [--apply] [--include-idle]` | Moves notes into the vault (`TASK_NOTES`): note, log, `.task/`, `analises/`; dry run unless `--apply` (baton) |
| `task epic sync [--all\|ids]` | Links tasks to their epics (Azure / GitHub), refreshes upstream state and the EPIC.md task lists |
| `task epic new --github owner/repo "title" [--short S]` | Personal epic: issue labeled `epic` (issues must be enabled on the repository) |
| `task add-repo <id> <repo> [--variant V \| --branch B]` | One more worktree |
| `task review <owner/repo> <pr> [--review]` | Task of a PR (ticket from the branch), creating it if needed; `--review` hands `/code-review` to the task's reviewer |
| `task issue-new [--github\|--azure]` | Form: a new issue / work item assigned to me, then its task (`N` in the TUIs) |
| `task new-from-issue <owner/repo> <issue> [--epic E]` / `task new-from-item <id>` | Task of a GitHub issue / Azure work item, opened if it exists (`T` in the TUIs) |
| `task tickets` | Tickets of the active tasks (`owner/repo#n`, `AB#id`): gh-dash marks their rows |
| `task capture [text]` | Line in the current task's log, else the Inbox |
| `task status [epic] [--pr] [--json] [--all]` | Per epic, active tasks (● on screen, parked) with upstream state, live roles, Next step and, with `--pr`, each worktree's PR / checks / review (looked up in parallel, each with its folder's gh account via direnv; the text streams task by task, and an org IP allow list shows as `gh blocked … (VPN off?)`); `--all` adds done tasks and the board column |
| `task handoff <id> <pane\|agent>` | Asks an existing conversation to write what it knows about the task into TASK.md (moving old sessions over) |
| `task stats [--days N] [--json] [--save]` | Token use per session: average/peak context per call, compactions, subagents' share, sessions inside task folders, the agents' `task` calls per subcommand; `--save` keeps the numbers in `_stats/` |
| `task close <id\|.> [--yes] [--keep-screen]` | Refuses with pending changes or a working/blocked agent (the pane running it does not count, so `! task close .` works inside the task's own agent); shows merge state; asks `y/N` (not with `.` — the task of the current folder — nor `--yes`); removes the worktrees (branches stay), marks `TASK.md` `status: closed`, and only then closes the task's tab or workspace (the one holding the calling pane last, from a detached process; `--keep-screen` leaves it open with its agents running). Only the user closes a task: the task folder's `.claude/settings.json` denies `task close` and `baton close` to its agents however they name it (`Bash(task close:*)`, `Bash(baton close:*)`, `Bash(*task close*)`, `Bash(*baton close*)`: a path, `env`, `bash -c`), and `!` (bash mode) does not go through permissions |
| `task migrate [--apply] [--drop-links]` | One-off: moves loose sibling worktrees into task folders, leaving compatibility links at the old paths |

Tests: `task/tests/unit.sh` (anywhere, seconds; no herdr, no Claude) covers the cycle summary, the Next step
block, the hooks, `task hooks`, `task watch` (fake herdr; `unit.sh <baton>` runs those checks against `baton
watch` too) and `task stats`. `task/tests/e2e.sh` (inside herdr) runs everything against an isolated herdr session of its own (`tk-<pid>`, or
`E2E_SESSION`; runs of several tasks go in parallel) with fake `az`/`gh`
and real Claude agents (one Haiku prompt and one `/compact`), and checks sessions, resume, the hook, the
layout, park / auto-park / WIP, the board (data and keys), the bg tab with the background-panes skill, memory rotation
and the relayout plan. `E2E_GROUPS_BIN=<herdr with --group>` adds the workspace-per-task checks on a second
isolated session (`<session>g`); without it they are reported as skipped. baton (`TASK_BATON`): `unit.sh` and `e2e.sh` pass in
both modes; `task/tests/baton-parity.sh <baton>` runs the delegated commands both ways on twin roots and diffs the
files and output (`… task|direct old|vault`: the vault layout too), `vault.sh [<baton>]` checks the notes vault: both
layouts at once, task/epic new, the hooks, epic sync and move, `task doctor migrate` (with a baton) and the vault's
links (no herdr, no Claude), and `e2e.sh` starts a real agent on a vault task, `baton-real.sh <baton>` compares the summary and the memory commands on this machine's notes
(copies) and the reads (status, list, board, hub, stats, the cached PR lines), and `baton-concurrency.sh <baton>` runs baton and the bash path at once on one task.

gh-dash keys: `N` new issue + task (anywhere), `T` the selected issue's or PR's task, `I` review the PR with Claude,
`V` PR panel.

### Issue → task (one flow)

From "I have a bug / an idea" to a task with its implementer, without leaving the terminal or copying a number.
The same keys in both spaces:

1. `prefix ctrl+p` (or `ctrl+a g d`) opens **gh-dash** in a popup, under the folder's direnv (gh account, and in
   `~/Documents/wiipo` the Boards view and the work Chrome profile). It opens on PRs; `s` cycles **PRs → Issues →
   Boards** (Boards only in the work space). Issues: one section "Mine", open issues that involve me. Boards: my
   open work items (assigned to or created by me) with type, state, assignee and a sidebar with the description.
2. `N` — a new issue (Boards view: a new work item): a short form in the terminal (title, description; GitHub: the
   repository of the folder, else a picker, and an optional epic, of which it becomes a sub-issue; Azure: type,
   optional parent), created **assigned to me**, then its task. `T` — the task of the selected issue / work item.
3. The task opens (or the existing one, if the issue already has a task) and the popup closes.
4. In the background (`task __tracker-start`, log in `~/.local/state/task/tracker.log`), the tracker follows:
   GitHub — assigned to me and the task branch linked to the issue (the issue's Development panel; the board
   shows an assigned open issue "in progress"); Azure — assigned to me and `Active`. `task pr-body` adds
   `Closes owner/repo#n` / `AB#id`, so the merge closes it.

A task's space comes from where its repository is cloned (`~/Documents/personal/projects` → personal), not from
the folder the TUI runs in; its gh account from the repository's owner (`TASK_WORK_GH_ORGS`: the work orgs).
Its epic: the GitHub epic the issue is a sub-issue of (else the loose one), or the Azure parents, as for
`task new`.

**The Boards view** (fork, `gh-dash/wiipo.yml.example` → `~/.config/gh-dash/wiipo.yml`, which the Wiipo `.envrc`
names in `GH_DASH_CONFIG`; gh-dash merges it over `config.yml`). Sections are WIQL conditions on the project
(`boardsSections`; `azure: {organization, project}`, empty = the `az devops configure` defaults). It calls the
Azure DevOps REST API with the `az login` token: one `az account get-access-token` per run, started in the
background when gh-dash opens and kept in memory only; a section is two requests (WIQL, then the items), the list
shows in ~0.7 s. Keys: `T` / `enter` task, `N` new work item (Boards keys win over universal ones), `a` assign to me, `e` change the
state (the states the item's type allows, `1`–`9` in the footer, `esc` cancels), `o` browser (`$BROWSER`: the work Chrome profile), `/` search (WIQL), `r` reload. Links of every view open through
`BROWSER=~/.local/bin/chrome-open` in the work space.

Issues and work items that already have a task carry a task mark () before the title: `ticketsCommand:
~/.local/bin/task tickets` in `config.yml`, run when gh-dash starts and on every refresh (`r`, `R`, the 5-minute refetch: ~50 ms, local
files only), so a task made with `T` gets its mark on the next `r`.

Updating gh-dash: in the clone, `git fetch upstream --tags && git rebase <new tag>` on `boards` (the fork adds files
and a few one-line hooks in `ui.go`, `modelUtils.go`, `parser.go`, `context.go`, `keys.go`, `footer.go`,
`issuerow.go`), then
`./install.sh` (or `go build -o gh-dash .`).

### Claude Code setup

```sh
brew install herdr
herdr integration install claude   # session restore after herdr restarts (install.sh runs it)
```

`install.sh` also writes the official herdr skill (`herdr --skill`) to `~/.claude/skills/herdr/`, and the `keveen.workflow` plugin refreshes it on every herdr server start.

Then point the Claude Code status line at the script in `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "~/.config/herdr/scripts/claude-statusline.sh", "padding": 0 }
```

The sidebar shows, for each Claude agent: state, where it runs, what it is doing (terminal title) and `model · ctx N%` (green < 50%, orange < 80%, red above, close to auto-compact). The tab bar shows the plan usage of the current 5-hour window, time until it resets and the 7-day usage; it disappears when there is no data.

## Usage

1. Install [Homebrew](https://brew.sh).
2. Clone this repository to `~/dotfiles` and run `./install.sh`: it installs the `Brewfile`, sets nushell as the login shell (asks for your password) and links every config into place (existing files are backed up as `*.backup.<date>`).
3. Optional machine-only files: `~/.gitconfig.local` and `nushell/autoload/local.nu` (see the `.example` templates).
4. Android SDK (optional): `./android/install-sdk.sh`.
5. Aspire CLI (after the .NET SDK): `dotnet tool install -g Aspire.Cli`.
6. Repositories the configs read from: `gh repo clone KeveenMenezes/zmk-for-crosses ~/Documents/personal/projects/zmk-for-crosses`
   (branch `feat/fluxo`; `keymap-view` reads its `img/crosses.yaml`) and `gh repo clone KeveenMenezes/agent-manager.nvim
   ~/Documents/personal/projects/agent-manager.nvim` (private; Neovim skips the plugin without it).
7. Keyboard (Crosses): macOS must see it as ANSI, `sudo defaults write /Library/Preferences/com.apple.keyboardtype
   keyboardtype -dict-add "24926-7504-0" -int 40` (then reconnect it), with the "Brazilian – Pro" input source.
8. Claude Code: see [Claude Code setup](#claude-code-setup).

`./uninstall.sh` removes the links and restores the most recent backups.
