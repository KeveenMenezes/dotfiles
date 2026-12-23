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
	- `shaders/cursor_warp.glsl`: cursor trail (Neovide-like), from [sahaj-b/ghostty-cursor-shaders](https://github.com/sahaj-b/ghostty-cursor-shaders) (MIT). Ghostty has no native trail; the tunables (duration, trail size, color, easing) are at the top of the file.

- **bin/theme** + **themes/** — switches the whole terminal theme: `theme prometheus | catppuccin | kanagawa | gruvbox | zenwritten` (or `ctrl+a s t`). Prometheus is the base; every other theme is a color table `themes/<theme>/map.tsv` (Prometheus hex → theme hex, bijective, so switching back is exact). It rewrites the colors of herdr, starship, nushell, Ghostty and the Claude statusline; points Ghostty/resterm/yazi/wiipo-pulse/Neovim at the theme by name (Ghostty keeps each built-in palette but gets a darker, tinted `background` from the table's `#101010` row, since the built-in ones look like a gray veil on the glass; Neovim uses the official catppuccin, kanagawa, gruvbox and zenwritten colorschemes); writes the Claude Code theme `~/.claude*/themes/tema.json` (selected as `"theme": "custom:tema"` in settings; open sessions reload it on the spot): Catppuccin, Kanagawa, Gruvbox and Zenwritten have their own Claude colors (`claude/themes/<theme>.json`, generated from `claude/themes/fonte.json` by `theme generate`, so they switch live), while Prometheus uses Claude's `dark-ansi`, which takes the terminal palette (the Ghostty theme); and swaps the `# >>> tema` blocks of lazygit, lazydocker, gh-dash, atuin, lazysql and the nushell autoload (fzf, bat/delta). `theme generate` regenerates the other themes' files (blocks, bat, atuin, resterm, Ghostty) from the prom-wiki ones, and `theme restore` copies back the backup taken before the first switch. Before changing a table, run `theme prometheus` with the old one: the way back only knows the colors in the current table. Tests: `bash bin/tests/theme.test.sh`. The current theme is kept in `~/.config/tema`.

- **herdr/** — [herdr](https://herdr.dev), terminal multiplexer built for AI coding agents
	- `config.toml`: Prometheus theme (promo-wiki palette over the Ghostty ANSI colors, transparent panels), nushell panes, one-line workspace rows with the task's stage bar (`▮`, colors in the Tasks section), group headers with the epic's WIP and the tasks indented under the epic's controller, state icons (`● ✕ ✓ ○ ◌`, glyphs the font has), idle rows dimmed after 4h, quiet groups collapsed after 8h, a compact rail, a focus mode (`prefix+shift+f` / `ctrl+a w f`: only what needs you), two-line Claude agent rows with a context bar (`▰▰▰▱▱`, the title shrinks so it never leaves the sidebar), the task cycle trail and Claude plan quota in the tab bar, the window title `herdr · <group> · <workspace> · <stage>`, popups. The stage bar (`glyph`/`hide_empty` on a token), the right-aligned context bar (`fill`), the focus mode (`toggle_sidebar_focus`), workspace groups (`[ui.sidebar.groups]`, with `member_indent`), per-state icons (`[ui.status_icons]`), idle dimming (`dim_idle_after`) and the `{group}`/`{$stage}` window title come from the fork's `keveen/main` (see the herdr section below).
	- `scripts/task-trail.sh`: tab bar segment with the focused task's cycle trail and `⚑ N` (`task visual trail`).
	- `scripts/claude-statusline.sh`: Claude Code `statusLine`. Reports model, context and the context bar to the herdr sidebar, caches the plan quota (`rate_limits` 5h/7d) and prints a compact line inside Claude Code.
	- `scripts/claude-quota.sh`: tab bar segment that shows the cached quota (`5h 23% ↻ 1h14m · 7d 41%`).
	- `plugins/workflow/`: local herdr plugin `keveen.workflow` (linked by `install.sh`):
		- Ctrl+click on a GitHub PR/issue link opens a popup with `gh pr view` / checks / diff (delta) instead of the browser; `prefix ctrl+r` does the same for the PR of the focused pane's branch. Falls back to the other logged-in `gh` account when the active one can't see the repo.
		- on `worktree.created`, copies the git-ignored local files (`.env*`, `.envrc`, `*.local*`, `settings.local.json`, `.lazysql.toml`) from the main worktree into the new one and runs `direnv allow`. Never overwrites.
		- on server startup (including after `herdr update`), keeps `~/.claude/skills/herdr/SKILL.md` equal to `herdr --skill`.

- **claude/hooks/** — `auto-panes.sh`, a Claude Code `PostToolUse` hook: inside herdr, a background Bash, a Monitor or a subagent that outlives 10 s gets a live pane beside Claude (at most 3, then a dashboard), which closes by itself; the model does nothing and sees nothing. `apply.sh` puts it in the `settings.json` of both accounts without touching the other hooks (`install.sh` runs it; `--remove` takes it out). Tests: `bash claude/hooks/test.sh`.
- **claude/skills/** — Claude Code skills linked into `~/.claude/skills`: `background-panes` (the pane pool the auto-panes hook uses), `run-panes` (apps the user asked to run by hand: each in its own pane of a `run` tab, `run-pool.sh up|wait|focus|status|read|restart|stop`; they keep running after the agent), `multi-agent-panes` (parallel subagent tracks, and the monitor their panes show) and `stacked-branches` (the checks before rebasing a branch whose base PR was merged; moved out of the global CLAUDE.md, which keeps one line). The official `herdr` skill is generated from the installed binary, not versioned.

- **claude-hints** — our Claude Code mod, [KeveenMenezes/claude-hints](https://github.com/KeveenMenezes/claude-hints) (plugin `reply-hints`): `ctrl+x j` or `/hints` labels the code, blocks and URLs of the last reply; a letter copies, a capital opens, `.` + letter inserts in the prompt. `install.sh` installs it in both accounts from `~/Documents/personal/projects/claude-hints` (or `HINTS_SRC`; else from GitHub) with this machine's options: files and PRs through `bin/hint-open` (nvim or `pr-view` in a new herdr pane) and, in the work account, URLs through `chrome-open` and `AB#123` on Azure Boards. Tests: `bash bin/tests/hint-open.test.sh`.

- **task (baton)** — work organized as Epic → Task → role agents, run by [baton](https://github.com/KeveenMenezes/baton) (`task` is a link to it; see [Tasks](#tasks)). `baton/config.toml` is its config on this machine (spaces, accounts, preflight checks).

- **bin/pr-view** — PR panel for the terminal (fzf + delta): header with state, review, CI and size; Description, Checks, Comments and one entry per file with its diff in the preview; actions to open the task, review with Claude or open the browser. Used by Ctrl+click, `prefix ctrl+r` and gh-dash `V`.

- **gh-dash** — our fork, [KeveenMenezes/gh-dash](https://github.com/KeveenMenezes/gh-dash) (branch `boards` on the upstream tag), cloned in `~/Documents/personal/projects/gh-dash` (by `install.sh` if missing); `install.sh` builds it and installs it as the `gh dash` extension. It adds a third view, **Boards** (Azure Boards), present only where the config has `boardsSections` (the work space). `prefix ctrl+p` opens it. See [Issue → task](#issue--task-one-flow).
- **bin/chrome-open** — opens URLs in the work Chrome profile (`TASK_WORK_CHROME_PROFILE_DIR`, the profile's folder from `chrome://version`; the display name in `TASK_WORK_CHROME_PROFILE` only works where macOS lets it read Chrome's Local State); the Wiipo `.envrc` exports `BROWSER` to it.

- **bin/kb-ota** — builds Bluetooth (OTA) firmware packages for the keyboard from the CI `.uf2` (see [Keyboard firmware over Bluetooth](#keyboard-firmware-over-bluetooth-no-cable)).

- **menubar/** — the menu bar app (`menubar/install.sh` builds `~/Applications/Menubar.app` and starts it at login): the CROSSES item (battery of each keyboard half), RAM, GPU and CPU, and the **keymap window** — the Crosses layers drawn on the keyboard's physical layout, in black: dark glass: the system's blur at twice its usual radius, pinned to its active state and darkened, with a specular rim and a soft sheen along the top drawn on it (always dark and the same focused or not — the system's Liquid Glass goes frosted when the window loses focus); keys a step lighter than the case, each half's plate as a hairline outline, matte engraved keys, the tap in white and one accent, amber, for holds (small caps) and for the key holding the layer (a thin amber ring). A transparent key shows, faint, the Base key it falls through to; switching layer ripples the labels out from the key holding the new layer (a plain crossfade with Reduce Motion on); the layer tabs are small caps with an amber underline that slides, and a click picks one. `⌃⌥K` anywhere (the Base layer's key left of `Y`), herdr's `prefix ctrl+k` (it runs `menubar --toggle-keymap`, which tells the running app) or "Mapa de teclas…" in the CROSSES menu open it; the first two also close it; ←/→ or h/l switch layer, 1–9 jump to one, esc closes. It reads the keymap-drawer YAML of the keyboard repo (`img/crosses.yaml`; for another file, `launchctl setenv KEYMAP_YAML <file>` and restart the app) on every opening and while open when the file changes. When the keyboard repo has firmware commits past the one the keyboard runs (the SHA `kb-ota send` records, see [Keyboard firmware over Bluetooth](#keyboard-firmware-over-bluetooth-no-cable)), the window says so at the right end of its hint line, small and amber: "firmware atrás: N commits" — the map then shows keys the keyboard does not have yet. Only commits that change the firmware count (the paths of the repo's CI build: `config`, `boards`, `src`, `dts`, `include`, `zephyr`, `CMakeLists.txt`, `Kconfig`, `build.yaml`; keymap-drawer's `img/` renders and docs do not), for the half furthest behind; no record, an unknown commit or an up-to-date keyboard show nothing. The CROSSES menu shows the same line. `menubar --firmware-lag` prints the count (or `none`). `menubar/test-keymap.sh` tests the YAML reader against PyYAML and the count against a scratch git repo; `menubar --render-keymap DIR` draws every layer to `keymap-<layer>.png` as the window shows it, the background in its solid dark tone.

- **nvim/** — LazyVim config (linked to `~/.config/nvim`). The dashboard images are third-party art and stay out of the repo (`nvim/.gitignore`).
- **rider/** — JetBrains Rider: `ideavimrc` (IdeaVim, linked to `~/.ideavimrc`: leader space and the LazyVim keys on Rider actions — find/search `<leader><leader>`/`ff`/`/`/`ss`, LSP `gd`/`gr`/`gI`/`K`, code `<leader>ca`/`cr`/`cf`, buffers `S-h`/`S-l`, git `<leader>gb`/`gl`, debug `<leader>db`/`dc` (start)/`dr` (continue)/`di`/`dO`/`do`/`dt`, tests `<leader>tr`/`tT`, and `<leader>or` back to nvim), `tools/Dotfiles.xml` (External Tool *Dotfiles → nvim*), `keymaps/Dotfiles.xml` (the Visual Studio OSX keymap plus `⌃⇧⌘N` → that tool), and the two option files `install.sh` writes only with Rider closed: `keymap.xml` (keymap *Dotfiles* active, into `options/mac/` while none or Visual Studio OSX is active) and `mcpServer.xml` (Rider's MCP Server on: copied when absent, switched on — and its port set back to 64482, Rider's default — when it differs). `install.sh` also links `bin/rider` into `~/.local/bin` (a script that `exec`s Rider's launcher by its own path, so Rider keeps its bundle identity: a link to the launcher shows up as a separate "bin" app), installs the IdeaVIM and Claude Code plugins (with Rider closed) and registers the MCP Server in the work Claude (`claude mcp add -s user --transport http rider http://127.0.0.1:64482/stream`, `CLAUDE_CONFIG_DIR=~/.claude-wiipo`); the Claude Code plugin gives `/ide`.
- **bin/rider-bridge** — Rider ⇄ the herdr panes, over herdr's socket. `rider-bridge here` (`ctrl+alt+⌘+O`, the Fluxo "Rider" key): if the focused pane runs nvim, `:Rider` in it (Rider at the buffer's file:line); otherwise the .sln above the pane's cwd, else the ones up to two levels below (several → a macOS list to choose). `rider-bridge nvim FILE LINE COL` (Rider's `⌃⇧⌘N` / IdeaVim `<leader>or`): the file at that line in the nvim of the file's worktree (the pane whose cwd is the closest, reusing that nvim through its `--server` socket — its own, its child's (`nvim --embed`), or after `:restart` the server whose unix connection is the TUI's peer, found with `lsof`), else a new herdr tab with `nvim +LINE FILE` there; then focuses the pane and Ghostty. `rider-bridge nvim --reuse FILE...` (yazi's `Enter`, through `nvim-tab.sh`): only that reuse, without moving the cursor; no nvim in the worktree → exit 3 and the caller opens its own tab. Tests: `python3 bin/tests/rider-bridge.test.py` (fake herdr socket, nvim and Rider).

- **bin/resterm-pick** — asks which resterm collection to open (fzf), then runs `resterm -R` in its folder; `resterm-pick swap` skips the menu. Collections live in `~/.config/resterm/collections.tsv` (local, `name<TAB>folder<TAB>description`; template `resterm/collections.tsv.example`). In herdr: `prefix+ctrl+u` or `ctrl+a o r`.
- **bin/wsql, bin/wsql-write** — the DEV SQL Server for agents and scripts: `wsql` reads (read-only twice over), `wsql-write` writes and asks the user every time (a separate name for a permission rule). Connection from the lazysql config, password from the Keychain only through sqlcmd's environment; details in `sql/README.md`.
- **wiipo-pulse/** — Rust status panel for the Wiipo DEV access chain: VPN (FortiClient, asked through SystemConfiguration; `scutil --nc list` only finds the service, every 10 min) → AWS SSO (the token in `~/.aws/sso/cache`; `aws sts get-caller-identity` only when it runs out, which also refreshes it) → SSM tunnels (the `wiipo-tunnel` config, one TCP probe per local port) → SQL Server and Postgres (`SELECT 1` over a connection kept open, with the lazysql config and the Keychain password, in ms), plus GitHub (`gh api user`, every 10 min while ok). Checks every 15 s (`r` now) and sleeps in one kqueue between rounds (no polling: ~0.01 % CPU idle); quits when its terminal or dtach goes away, writes `$TMPDIR/wiipo-pulse.XXXXXX/state` for herdr's bar (`herdr/scripts/pulse-status.sh`), follows the theme in `~/.cache/wiipo-pulse/theme`, says what to do at the first broken link (`l` runs `aws sso login`, `t` opens the tunnels) and reopens a tunnel that dropped once VPN and SSO are back (at most once a minute). Opened by herdr in a dtach popup (`ctrl+a o p`); `wiipo-pulse --once` runs one round and prints the state. `install.sh` builds it with `cargo install --path wiipo-pulse --root ~/.local`.
- **bin/wiipo-tunnel** — DEV databases on localhost through AWS SSM port forwarding: `wiipo-tunnel [up] [NAME|all]`, `fg`, `status`, `down`, `log`; reconnects on its own and keeps the session alive (the keepalive dies with its tunnel, even when the AWS login expires or the tunnel is SIGKILLed; `bash bin/tests/wiipo-tunnel.test.sh` checks that offline). The instance, hosts and ports are not versioned: `~/.config/wiipo-tunnel/config` (`PROFILE`, `REGION`, `TARGET`, one `tunnel.NAME=HOST REMOTE_PORT LOCAL_PORT` per tunnel; template `bin/wiipo-tunnel.config.example`, copied by `install.sh` when missing).
- **bin/orphan-check** — finds processes nobody will ever stop: of this user, adopted by launchd (ppid 1), and of a known kind only: a `wiipo-tunnel __run` that is not the tunnel in its pid file (a keepalive an older wiipo-tunnel left when the login expired), or a process of a Claude Code session that is over, older than 6 h: its args, cwd or stdout point into the session temp dir (`/tmp/claude-UID/…`) or tool shell (`shell-snapshots/`), its session is known (the UUID in `/tmp/claude-UID/<project>/<UUID>/`, or `CLAUDE_CODE_SESSION_ID` in its environment) and no live `claude` holds it: none has that session in the registry (`~/.claude*/sessions/<pid>.json`), none is its `CLAUDE_PID`, none of the same project started before it (a `/clear` or a resume gives a running `claude` a new session id). A job a live session put in the background (also ppid 1) and one whose session cannot be told are never touched; if a running `claude` is missing from the registry (an update moved or reshaped it), the claude kind is skipped and logged (fail closed). `orphan-check` lists them; `--kill` stops them with their children (STOP the tree, TERM, KILL after 5 s); `--notify` sends a macOS notification. `launchd/local.orphan-check.plist` (a template, written to `~/Library/LaunchAgents` by `install.sh`) runs `orphan-check --kill --notify` every hour, log in `~/Library/Logs/orphan-check.log`. Tests with real orphans: `bash bin/tests/orphan-check.test.sh`.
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

- **yazi/** — terminal file manager that replaces Finder (files linked one by one into `~/.config/yazi`, since `ya pkg` writes plugins there). Open with `y` in nushell or full-tab (zoomed temporary pane) with `ctrl+a o y` / `prefix ctrl+e` (in the active pane's folder).
	- `yazi.toml`: natural sort, folders first, modified date beside the name, hidden files shown; `Enter` swaps yazi for nvim (in herdr: a file goes to the nvim already open in the same git worktree, its pane focused; else, and for a folder, a new tab named after the folder — `herdr/plugins/workflow/yazi.sh` → `nvim-tab.sh`), `O` offers the default macOS app or Reveal in Finder.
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
the focused space), `ui.sidebar_reveal_on_picker` (the sidebar picker opens a collapsed sidebar while it runs, with
the full list instead of the rail, and collapses it again when the picker closes), and workspace groups (`workspace create --group`, `workspace set-group`, `group
report-metadata`; `[ui.sidebar.groups]` draws a header per group with `gap` and `auto_collapse_after`), `dim_idle_after`
on space rows and `{group}`/`{$name}` in `window_title`. It replaces the Homebrew binary, so `brew upgrade herdr` or
`brew reinstall herdr` brings back the official build, where those options and leaves stop working until the
commits are rebased and rebuilt; the original 0.9.5 binary is kept in `~/.local/share/herdr-local/`. To switch
a running server: `herdr-swap build|official|<binary>` (`bin/herdr-swap`, `ctrl+a s u`; `build` is the newest
`~/.local/share/herdr/builds/herdr-keveen-*`, `official` the kept 0.9.5) backs up the installed binary, installs the
new one as below, runs `herdr server live-handoff --import-exe <it>` and `herdr config check`, and removes its backup
when all went well (a failed swap or handoff puts the old binary back; a failed config check keeps the backup and
prints `herdr-swap <backup>` to go back; `--dry-run` only prints the steps; tests: `bash bin/tests/herdr-swap.test.sh`);
by hand, `herdr server live-handoff --import-exe <binary>`. Then reopen Ghostty (the tab bar and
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
| `ctrl+a w p` | sidebar picker (opens a collapsed sidebar) |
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
| `ctrl+a e` | **tasks** |
| `ctrl+a e t` | task hub: all tasks and epics (`^b ^t`) |
| `ctrl+a e n` | new task (ticket, title, repos) |
| `ctrl+a e c` | capture to the task log (`^b ^n`) |
| `ctrl+a e a` | add a repository to the task |
| `ctrl+a e i` | new task from an issue |
| `ctrl+a e r` | review a PR (task's reviewer agent) |
| `ctrl+a e s` | **stage of this task** |
| `ctrl+a e s b` | build |
| `ctrl+a e s c` | check (starts the reviewer) |
| `ctrl+a e s s` | ship |
| `ctrl+a e s d` | done |
| `ctrl+a e s p` | paused (parks its agents) |
| `ctrl+a e s x` | discarded |
| `ctrl+a e y` | approve this task's plan (gate 1) |
| `ctrl+a e x` | close this task (baton asks y/N) |
| `ctrl+a e X` | sweep: close done tasks (size on disk) |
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
| `ctrl+a s u` | swap herdr binary (build/official) |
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

AeroSpace keeps only `alt-h/j/k/l` (window focus); everything else uses `ctrl+alt+⌘` (sent by the keyboard's Fluxo layer), which leaves `alt+1..9` to herdr. Workspaces: 1 code, 2 infra, 3 rider (Rider windows go there; `:Rider` / `<leader>or` in nvim opens the current project's .sln; tests: `bash nvim/tests/rider.test.sh`), 4 personal, 5 client, 6 work, 7 observability, 8 obsidian, 9 scratch. 4/5/6 are Chrome profiles (`aerospace/scripts/chrome-profile.sh <workspace> <profile name>`: goes to the workspace and opens a window of that profile if it has none; new windows are routed by the profile at the end of the title). `ctrl+alt+⌘+shift+I` enters the infra mode: then `w` opens the Wiipo infra workspace (resterm · lazysql · lazydocker · gh dash, with Boards) and `p` the personal one, `infra-personal` (gh dash · lazydocker). `aerospace/scripts/infra.sh` opens each tool in its own Ghostty window (no herdr) with the direnv environment of `~/Documents/wiipo` or `~/Documents/personal`, so gh, AWS, databases and Kibana are the right accounts, all in an accordion ("carousel", `alt-h/l` between them); pressing it again only focuses the workspace. Any workspace: `ctrl+alt+⌘+W` then `a` for accordion, `b`/`v` back to tiles. Also `ctrl+alt+⌘` + `F` fullscreen, `O` open in Rider what the focused herdr pane is on (`rider-bridge here`: nvim → that file:line, otherwise the .sln above its cwd, or a choice among the ones below it), `B` previous workspace (no keyboard key), `T` float/tile, `E` equal window sizes (`balance-sizes`), and the `S`/`W`/`R`/`M` modes (service, windows, resize, move). `ctrl+alt+⌘+V` is Vorssaint's clipboard history (set in Vorssaint → Settings → Clipboard history).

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
| `prefix ctrl+e` | yazi file manager, full-tab, in the pane's folder (`c c` copies the path) |
| `prefix ctrl+k` | Keyboard map: toggles the menu bar app's keymap window (same as `⌃⌥K`) |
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
- **Ctrl:** hold the left outer thumb (tapping it still gives sticky punctuation).
- **Fluxo layer:** hold Space (the left inner thumb; only after 150 ms without typing, so fast rolls and the LazyVim leader stay Space).
	- **Left hand, herdr:**
		- top row: goto · show/hide sidebar · PR of current branch · previous tab · next tab · split right
		- home row: quick capture · yazi · lazygit · pane ← · pane → · split down
		- bottom row: copy mode (`prefix [`) · lazydocker · gh dash · pane ↓ · pane ↑ · floating shell
		- tabs ◀ ▶ sit above panes ← → (`E`, `A`), panes ↓ ↑ below them (`J`, `K`): the shape of the number layer's arrows; the inner index column makes room (split right, split down, floating shell)
	- **Right thumbs:** sidebar picker (opens a collapsed sidebar until you leave it) · task hub · notified agent.
	- **Right hand, AeroSpace** (sent as `ctrl+alt+⌘`): workspaces on the same keys as the digits of the number layer (code 1 … scratch 9; 4/5/6 = Chrome profiles personal/client/work), the service/windows/resize/move modes and, in the outer two columns, fullscreen · Rider (`ctrl+alt+⌘+O`) · resize · equal sizes (`balance-sizes`) · infra screen · float/tile.
- **Herdr layer:** hold the right outer thumb (⌘; tapping it is still sticky ⌘). The group letters of the herdr menu open it already in that group, one chord instead of `ctrl+a` + letter (they send `ctrl+alt+shift+<letter>`, tasks `ctrl+alt+shift+x`, bound in herdr's `config.toml`): `W` workspaces · `T` tabs · `P` panes · `A` agents · `G` git · `O` open · `S` system · `E` tasks (also on the `ctrl+a` key, `ctrl+alt+shift+x`); let go and press the action (`⌘`+`O`, then `y` = yazi). Every other key sends ⌘+key, as a held ⌘ did (Space = ⌘Space); for ⌘ with one of those eight letters, tap ⌘ first.
- **Func layer** (sticky): left home row `ão` (index) and `ões` (middle), volume −/+ and mute around them; bottom row previous · play/pause · next · microphone mute (toggles the input volume via `aerospace/scripts/mic-toggle.sh`, bound to `ctrl+alt+⌘+shift+M`). F-keys on the right in numpad shape; Bluetooth on the left top row; brightness and screenshots on the thumbs. For `ão`/`ões`: the sticky `Func` key, then one key. Other accents use the dead keys (`'`, `~`, `^` and `` ` ``) of the punctuation layer with the macOS "Brazilian – Pro" input source. macOS must see the keyboard as ANSI (`/Library/Preferences/com.apple.keyboardtype`, value 40); as ISO it swaps `` ` ``/`~` for `§`/`±`.
- **Trackball:** moving it turns on the Mouse layer (ZMK `zip_temp_layer`) for 450 ms after the last movement, but only if no key was pressed in the previous 400 ms, so a ball that wobbles while typing does not trigger it. In that layer the left home row is Snipe (`H`, hold) · right click · Scroll (`E`, hold and roll) · click · middle click, and the thumbs are plain Ctrl (outer) · Shift · Alt · Cmd; any other key turns the layer off and types normally. The base layer has no mouse keys.
- **Base extras:** the top outer-right key opens Vorssaint's clipboard history (`ctrl+alt+⌘+V`) and the one below it is a plain Caps Lock (no repeat key, no caps word). The key left of `Y` (once `ctrl+a`) opens the keymap window (`⌃⌥K`); on the Herdr layer it is the task hub.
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

**What each half runs.** `kb-ota fetch` writes `firmware/build.json` next to the `.uf2` files: the commit (`sha`)
whose CI built them, the branch, the run and its date. Every `kb-ota send` the half finished records that commit for
the half in `~/.cache/kb-ota/flashed.json` (`KB_OTA_FLASHED` names another file) — `{"right": {"sha", "flashed_at",
"built_at", "source"}}`. A package given with `--zip`, or a `.uf2` newer than `build.json` (replaced by hand), is
recorded with `sha: null`: unknown, never an older commit. `kb-ota flashed` shows the record; `kb-ota flashed --set
[SHA] [left|right|both]` records by hand (a firmware written with nRF Connect or the cable; without SHA, the
downloaded build's). The menu bar's keymap window reads it to warn when the map is ahead of the keyboard.
`bin/tests/kb-ota.test.sh` tests the record offline (temporary HOME, fake sender and `gh`).

## Tasks

Work is organized as **Epic → Task → role agents** (build → check → ship, the user at two gates: the plan and the
ship), so each conversation stays about one thing and its knowledge lives in files. The tool is
[baton](https://github.com/KeveenMenezes/baton) (Go): its README and `docs/` are the manual (`baton help`, `baton
help --all`). `task` is a link to baton (`~/.local/bin/task → baton`, made by `install.sh`): the agents, the hooks
and older habits that say `task …` run baton, which then names itself `task` in its messages. The bash `task`
(`bin/task`, `task/*.sh`) was retired in task v2 Fase 5c (baton ADR 0012).

What this repo adds for this machine:

- **`baton/config.toml`** (linked to `~/.config/baton/config.toml`): the two spaces (work: `~/Documents/wiipo/tasks`,
  Azure Boards, `feature/`, the `wiipobr` org; personal: `~/Documents/personal/tasks`, GitHub, `feat/`), their clones
  and Inboxes, the Claude accounts, the screen (WIP 3, auto-park after 8 h), the worktree bootstrap
  (`herdr/plugins/workflow/worktree-bootstrap.sh`), the controller and tester on Sonnet with medium effort, the
  tester's Wiipo tools and the work preflight checks (VPN, DB tunnel). `baton config show` says where each value
  comes from; `baton config check` validates the file. The folders' `.envrc` pick the gh and Claude accounts, so the
  agents only need the right working folder.
- **`baton/roles|templates/`** (optional): this machine's overrides of baton's embedded roles and templates
  (`<name>.md` replaces, `<name>.local.md` adds; `install.sh` links them; `baton doctor roles` shows the source).
- **`install.sh`** installs baton (`go install` of `BATON_SRC=<a baton checkout>`, else of `BATON_REF` (default
  `main`) with `GOPROXY=direct`, so a fresh merge is not missed by the module proxy; without go, `brew install
  KeveenMenezes/tap/baton`), links `task`, and when that baton is recent enough (it has `config spaces`) runs
  `baton watch install` (the launchd agent `dev.task.watch`, log `~/Library/Logs/task-watch.log`) and `baton doctor
  hooks --apply` (every task and epic folder's `.claude/settings.json` to `baton hook …`). `uninstall.sh` stops the
  daemon and removes the links.
- **herdr:** `ctrl+a e t` is the hub (`baton pick`, a popup), `ctrl+a e c` captures to the task's Log (`baton
  capture`); the which-key `e` menu (`herdr/plugins/workflow/whichkey.toml`) has new task, add repository (the
  space's clones from `baton config spaces --json`), task of an issue and review a PR; `task-current.sh` finds the
  focused pane's task or epic with `baton list --json`. For the focused task, `task-keys.sh` (tests:
  `bash herdr/plugins/workflow/tests/task-keys.test.sh`): `e s` + b/c/s/d/p/x sets the stage (`baton stage
  --yes`), `e y` approves the plan (`baton approve`; with another proposal waiting it changes nothing and says which
  `e s` key confirms it), both without a popup: an error stays in the menu footer, a success is a notification.
  No popup waits for enter after a success, esc or "n", only after an error. `e x` closes it (baton lists the
  worktrees and asks y/N); `e X` sweeps the `done` tasks not closed yet (any epic, each folder's size on disk, biggest first, `tab` marks several), asks once
  for the batch and closes them one by one with `--yes`, ending with how many closed and which failed (a dirty
  worktree or a working agent keeps a task open). A task opened from the gh-dash popup closes the popup
  (`TASK_IN_POPUP=1`, herdr's `popup.close` over its socket).
- **Sidebar and bars:** the stage is never part of a name. baton reports it as herdr metadata on the task workspace
  (`$stage` = build / check / ship / paused / none, `$needs_you` = ready while a `task ready` proposal waits) and the
  WIP on the epic's group (`$wip` = 2/3, `$wip_over` past the limit); `herdr/config.toml` draws it as a colored bar
  before the name and the tab bar shows the focused task's trail (`herdr/scripts/task-trail.sh` → `baton visual
  trail`). `baton visual sync [--dry-run] [--names]` re-reports everything; `--names` also renames and regroups live
  workspaces (label and group only: agents keep running).

  | Thing | Shape | Color |
  | --- | --- | --- |
  | agent state | herdr glyph (`status_indicators = "symbols"`) | herdr's |
  | build · check · ship | `▮` in the sidebar, `●` in the trail | `#29b8db` · `#ffc066` · `#98c379` |
  | paused · task without a stage | `▮` | `#6b6b6b` · `#333333` |
  | not a task (`controller`) | a blank of the same width | — |
  | blocked / past the limit | — | `#f44747` (only for this) |

- **Background panes / run tab:** the auto-panes hook puts its monitors in the task's `bg` tab (`baton
  bg`), the `run-panes` skill the apps in its `run` tab (`baton run-tab`).
- **Cheap lookups:** `claude/agents/lookup.md` (Haiku, read-only) answers Kibana / Azure / PR questions with a short
  summary, so large raw outputs stay out of the main context.
- **Only the user closes a task:** every task folder's `.claude/settings.json` denies `task close` and `baton close`
  to its agents however they name it; `! task close .` (bash mode) does not go through permissions.

gh-dash keys: `N` new issue + task (anywhere), `T` the selected issue's or PR's task, `I` review the PR with Claude,
`V` PR panel (`bin/pr-view`: `ctrl-t` the PR's task, `ctrl-r` review with Claude, both `baton review`).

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
4. In the background (baton's tracker start, log in `~/.local/state/task/tracker.log`), the tracker follows:
   GitHub — assigned to me and the task branch linked to the issue (the issue's Development panel; the board
   shows an assigned open issue "in progress"); Azure — assigned to me and `Active`. `task pr-body` adds
   `Closes owner/repo#n` / `AB#id`, so the merge closes it.

A task's space comes from where its repository is cloned (`~/Documents/personal/projects` → personal), not from
the folder the TUI runs in; its gh account from the repository's owner (the work space's `gh_orgs` in `baton/config.toml`).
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
~/.local/bin/baton tickets` in `config.yml`, run when gh-dash starts and on every refresh (`r`, `R`, the 5-minute refetch: ~50 ms, local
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
   (branch `feat/fluxo`; the menu bar's keymap window reads its `img/crosses.yaml`) and `gh repo clone KeveenMenezes/agent-manager.nvim
   ~/Documents/personal/projects/agent-manager.nvim` (private; Neovim skips the plugin without it).
7. Keyboard (Crosses): macOS must see it as ANSI, `sudo defaults write /Library/Preferences/com.apple.keyboardtype
   keyboardtype -dict-add "24926-7504-0" -int 40` (then reconnect it), with the "Brazilian – Pro" input source.
8. Claude Code: see [Claude Code setup](#claude-code-setup).

`./uninstall.sh` removes the links and restores the most recent backups.
