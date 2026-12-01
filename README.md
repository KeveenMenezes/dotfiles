# Dotfiles Repository

This repository contains configuration files and scripts for customizing your development environment on macOS.

## Structure

- **aerospace/**
	- `default-config.toml`: Configuration for the AeroSpace window manager, including layout settings, and normalization options.
	- `macos-defaults.sh`: macOS preferences that suit it, run by `install.sh`: clicking the wallpaper no longer hides every window, macOS edge-drag tiling off, one Space set across displays, faster key repeat (log out and back in for the last two).

- **vs-code/**
	- `keybindings.json`: Custom keybindings for Visual Studio Code.
	- `settings.json`: User settings for Visual Studio Code.

- **ghostty/**
	- `config`: Ghostty terminal config. Opens straight into herdr, so reopening Ghostty reattaches to the running agents.
	- `themes/prom-wiki`: Prom-Wiki color theme for Ghostty.

- **bin/theme** + **themes/** — switches the whole terminal theme: `theme prometheus | catppuccin | kanagawa | gruvbox | zenwritten` (or `ctrl+a s t`). Prometheus is the base; every other theme is a color table `themes/<theme>/map.tsv` (Prometheus hex → theme hex, bijective, so switching back is exact). It rewrites the colors of herdr, starship, nushell, Ghostty and the Claude statusline; points Ghostty/resterm/yazi/wiipo-pulse/Neovim at the theme by name (Neovim uses the official catppuccin, kanagawa, gruvbox and zenwritten colorschemes); writes the Claude Code theme `~/.claude*/themes/tema.json` (selected as `"theme": "custom:tema"` in settings; open sessions reload it on the spot): Catppuccin, Kanagawa, Gruvbox and Zenwritten have their own Claude colors (`claude/themes/<theme>.json`, generated from `claude/themes/fonte.json` by `theme generate`, so they switch live), while Prometheus uses Claude's `dark-ansi`, which takes the terminal palette (the Ghostty theme); and swaps the `# >>> tema` blocks of lazygit, lazydocker, gh-dash, atuin, lazysql and the nushell autoload (fzf, bat/delta). `theme generate` regenerates the other themes' files (blocks, bat, atuin, resterm, Ghostty) from the prom-wiki ones, and `theme restore` copies back the backup taken before the first switch. The current theme is kept in `~/.config/tema`.

- **herdr/** — [herdr](https://herdr.dev), terminal multiplexer built for AI coding agents
	- `config.toml`: Prometheus theme (promo-wiki palette over the Ghostty ANSI colors, transparent panels), nushell panes, agent sidebar with model/context for Claude, Claude plan quota in the tab bar, popups.
	- `scripts/claude-statusline.sh`: Claude Code `statusLine`. Reports model and context to the herdr sidebar, caches the plan quota (`rate_limits` 5h/7d) and prints a compact line inside Claude Code.
	- `scripts/claude-quota.sh`: tab bar segment that shows the cached quota (`5h 23% ↻ 1h14m · 7d 41%`).
	- `plugins/workflow/`: local herdr plugin `keveen.workflow` (linked by `install.sh`):
		- Ctrl+click on a GitHub PR/issue link opens a popup with `gh pr view` / checks / diff (delta) instead of the browser; `prefix ctrl+r` does the same for the PR of the focused pane's branch. Falls back to the other logged-in `gh` account when the active one can't see the repo.
		- on `worktree.created`, copies the git-ignored local files (`.env*`, `.envrc`, `*.local*`, `settings.local.json`, `.lazysql.toml`) from the main worktree into the new one and runs `direnv allow`. Never overwrites.
		- on server startup (including after `herdr update`), keeps `~/.claude/skills/herdr/SKILL.md` equal to `herdr --skill`.

- **claude/skills/** — Claude Code skills linked into `~/.claude/skills`: `background-panes` (live panes for background jobs) and `multi-agent-panes` (one monitor pane per subagent). The official `herdr` skill is generated from the installed binary, not versioned.

- **bin/task** + **task/** — work organized as Epic → Task → role agents (see [Tasks](#tasks)). `task/lib.sh` holds the herdr/git helpers, `task/epic.sh` epics, spaces and role agents, `task/layout.sh` where tasks live in herdr (park, auto-park, WIP, bg tab, desks, relayout), `task/board.sh` the live board, `task/roles/` the role prompts, `task/templates/` TASK.md / EPIC.md / CLAUDE.md, `task/hooks/session-start.sh` the hook that brings EPIC.md (and TASK.md after a compaction) into the agents, `task/stats.py` the token report, `task/tests/e2e.sh` the end-to-end test, `task/config.sh.example` the template for `~/.config/task/config.sh`.

- **bin/pr-view** — PR panel for the terminal (fzf + delta): header with state, review, CI and size; Description, Checks, Comments and one entry per file with its diff in the preview; actions to open the task, review with Claude or open the browser. Used by Ctrl+click, `prefix ctrl+r` and gh-dash `V`.

- **bin/kb-ota** — builds Bluetooth (OTA) firmware packages for the keyboard from the CI `.uf2` (see [Keyboard firmware over Bluetooth](#keyboard-firmware-over-bluetooth-no-cable)).

- **bin/keymap-view** — text map of the keyboard layers, read from the keymap-drawer YAML of the keyboard repo (`prefix ctrl+k`).

- **nvim/** — LazyVim config (linked to `~/.config/nvim`). The dashboard images are third-party art and stay out of the repo (`nvim/.gitignore`).

- **bin/lazysql-kc** — opens lazysql with the `${env:NAME}` placeholders of its config filled from the macOS Keychain (service `lazysql`). `lazysql-kc set NAME` stores a secret, `lazysql-kc list` shows which are present.

- **lazysql/** — `config.toml.example`: template for `~/Library/Application Support/lazysql/config.toml`. The real file is not linked: lazysql writes saved connections into it.

- **gh-dash/** — `config.yml.example`: template for `~/.config/gh-dash/config.yml` (PR sections per org). The real file is not versioned because it has the work org and paths.

- **nushell/** — login shell (`~/Library/Application Support/nushell`)
	- `config.nu`: vi mode, Prom-Wiki colors, zoxide (`cd` = `z`), aliases.
	- `env.nu`: `PATH` and tool variables. `FZF_CTRL_R_COMMAND = ""` leaves `Ctrl+R` to atuin.
	- `autoload/direnv.nu`: runs direnv before every prompt, so `.envrc` also applies in the folder a new pane opens in.
	- `autoload/_fzf_integration.nu`: fzf key bindings for nushell (`Ctrl+T`, `Alt+C`), from [junegunn/fzf#4122](https://github.com/junegunn/fzf/issues/4122#issuecomment-2607368316).
	- `autoload/yazi.nu`: `y [dir]` opens yazi and, on `q`, leaves the shell in the folder you stopped at (`Q` quits without changing it); `cpath [file]` copies a file's full path (no argument: the current folder).
	- `autoload/local.nu.example`: template for `autoload/local.nu`, machine-only variables (hosts, users, endpoints). Not versioned.
	- `atuin.nu`, `vendor/autoload/starship.nu`, `vendor/autoload/carapace.nu` and `~/.zoxide.nu` are generated by `install.sh` (`atuin init nu --disable-up-arrow`, `starship init nu`, `carapace _carapace nushell`, `zoxide init nushell`). Carapace loads from `vendor/autoload` so the fzf completer wraps it: `**<Tab>` goes to fzf, any other `<Tab>` to carapace (gh, docker, git, brew…).

- **yazi/** — terminal file manager that replaces Finder (files linked one by one into `~/.config/yazi`, since `ya pkg` writes plugins there). Open with `y` in nushell or as a popup with `ctrl+a o y` / `prefix ctrl+e` (in the active pane's folder).
	- `yazi.toml`: natural sort, folders first, modified date beside the name, hidden files shown; `Enter` opens in nvim, `O` offers VS Code, the default macOS app or Reveal in Finder.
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

- **colima/** — `default.yaml`: template for new Colima instances (`~/.colima/_templates/default.yaml`), 4 CPUs / 8 GB, Rosetta enabled for amd64 images. Colima rewrites the instance file itself, so it is not linked.

## Secrets and machine-only settings

This repository is public. Credentials, hosts and company settings stay in files that are not versioned (`.gitignore` covers `*.local`, `local.nu`, `.envrc`, `.env`):

- nushell: `autoload/local.nu`
- git: `~/.gitconfig.local`
- per project: `.envrc` (direnv)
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
running in a dtach session: `ctrl+q` hides it, `q` quits). `/` searches every command, `⌫` goes up a
level and `esc` closes.
The tree lives in `herdr/plugins/workflow/whichkey.toml` (`ctrl+a s m` edits it); leaves with `bind`
reuse a `[[keys.command]]` of `herdr/config.toml`, so each command is defined once. `whichkey.py check`
validates it (also on herdr startup), `whichkey.py doc --write` regenerates the table below and
`herdr/plugins/workflow/tests/` has unit tests (`python3 -I -m unittest discover -s tests -t .`) and an
end-to-end run against an isolated herdr session (`tests/e2e.sh`).
herdr shows one popup at a time (a second one gets `ui_busy`), so menu actions that open another popup or
change focus run after the menu closes. With `ui.popup_follows_focus` an open popup follows the focused tab
instead of staying hidden on the tab it opened in.
The installed herdr is a local build: 0.9.5 plus four commits from the fork
[KeveenMenezes/herdr](https://github.com/KeveenMenezes/herdr), branch `keveen/main` (worktree
`~/Documents/projects/herdr-worktrees/keveen`, built with Zig 0.16.0 from `~/.local/share/zig`):
`client.action.invoke` (menu leaves with `native = "<action>"`: copy mode, help, settings, detach, sidebar,
swap panes, native dialogs…), `ui.popup_follows_focus` (an open popup follows the focused tab instead of being
left hidden on its own), popup `position` (the `ctrl+a` menu sits at the bottom right) and `pane.move_to_edge`
(`prefix shift+h/j/k/l`, `ctrl+a p h/j/k/l`). It replaces the Homebrew binary, so `brew upgrade herdr` or
`brew reinstall herdr` brings back the official build, where those options and leaves stop working until the
commits are rebased and rebuilt; the original 0.9.5 binary is kept in `~/.local/share/herdr-local/`. To switch
a running server, `herdr server live-handoff --import-exe <binary>`, then reopen Ghostty.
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
| `ctrl+a t` | **tabs** |
| `ctrl+a t t` | switch tab |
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
| `ctrl+a T t` | task picker, grouped by epic (ctrl-n new) (`^b ^t`) |
| `ctrl+a T o` | status board: tasks, roles, next step, PRs |
| `ctrl+a T b` | epic board, Azure/GitHub only (o open · p park · c cycle tags · ? help) |
| `ctrl+a T P` | park this task (closes it on screen, keeps sessions) |
| `ctrl+a T A` | auto-park: done or idle >= 8h (dry run, then confirm) |
| `ctrl+a T D` | desk of this account (triage, docs, infra) |
| `ctrl+a T p` | role agent for this task (tester, reviewer…) |
| `ctrl+a T n` | new task (ticket, title, repos) |
| `ctrl+a T c` | capture to the task log (`^b ^n`) |
| `ctrl+a T e` | edit the task's TASK.md |
| `ctrl+a T a` | add a repository to the task |
| `ctrl+a T i` | new task from an issue |
| `ctrl+a T r` | review a PR (task's reviewer agent) |
| `ctrl+a T x` | close the task (checks, removes worktrees and its tab/workspace) |
| `ctrl+a T E` | **epics: open, sync, controller, new, close, move a task** |
| `ctrl+a T E o` | open an epic (control + controller + board) |
| `ctrl+a T E s` | sync epics (Azure / GitHub) and EPIC.md task lists |
| `ctrl+a T E C` | the epic's controller |
| `ctrl+a T E n` | new epic (GitHub repo, local or Azure epic by id) |
| `ctrl+a T E x` | close an epic (its tasks closed or parked; archives it) |
| `ctrl+a T E m` | move this task to another epic |
| `ctrl+a T k` | **this task's cycle: confirm, set the stage, history** |
| `ctrl+a T k y` | confirm the stage this task's agent proposed (task ready) |
| `ctrl+a T k s` | set this task's stage (menu) |
| `ctrl+a T k h` | stage history with the time per stage |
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
| `ctrl+a g d` | gh dash (PRs) (`^b ^p`) |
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
| `ctrl+a o p` | wiipo-pulse (ctrl+q hides) (`^b ^w`) |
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

AeroSpace keeps only `alt-h/j/k/l` (window focus); its workspaces, modes and infra script use `ctrl+alt+⌘` (sent by the keyboard's Fluxo layer), which leaves `alt+1..9` to herdr.

| Keys | Action |
| --- | --- |
| `prefix c` / `prefix n` / `prefix p` | New / next / previous tab |
| `prefix v` / `prefix -` | Split right / down |
| `prefix h/j/k/l` | Move between panes |
| `prefix z` | Zoom pane |
| `prefix w` / `prefix g` | Workspace picker / goto |
| `prefix shift+n` | New workspace |
| `prefix a` / `prefix shift+a` | Next / previous agent (sidebar is sorted by attention: blocked first) |
| `alt+1..9` | Switch to herdr workspace N (epic control, open task or desk, in sidebar order) |
| `prefix shift+g` / `prefix ctrl+o` / `prefix ctrl+x` | New / open / remove git worktree (as a workspace) |
| `prefix o` | Jump to the agent from the last notification |
| `prefix b` | Toggle sidebar |
| `prefix f` | Floating shell popup |
| `prefix ctrl+g` / `prefix ctrl+d` | lazygit / lazydocker popup |
| `prefix ctrl+s` / `prefix ctrl+p` | lazysql (secrets from Keychain) / gh dash popup |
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
		- outer column: task picker · quick capture · keyboard map
		- top row: new tab · previous/next tab · split right · split down
		- panes on the same keys as the arrows of the number layer: ← → on the home row (`E`, `A`), ↓ ↑ below them (`J`, `K`)
		- home row: lazydocker · lazysql · (pane ← →) · zoom
		- bottom row: lazygit · gh dash · (pane ↓ ↑) · PR of current branch
	- **Right thumbs:** previous agent · next agent · notified agent.
	- **Right hand, AeroSpace** (sent as `ctrl+alt+⌘`): workspaces on the same keys as the digits of the number layer (code 1 … scratch 9, web 0) and the service/windows/resize/move/infra modes; outer column: floating shell · workspace picker · goto.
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
  `.claude/settings.json` with the SessionStart hook, and one git worktree per repository on
  `<prefix>/<ticket>/<slug>`.
- **Spaces:** work (`TASK_ROOT`, Azure, `feature/`) and personal (`TASK_PERSONAL_ROOT` under
  `~/Documents/projects`, GitHub, `feat/`). The folders' `.envrc` pick the gh and Claude accounts, so agents
  only need the right working folder.
- **herdr: only work in progress is on screen.** `task epic open` opens the epic's `control` tab: the
  **controller** agent (plans, hands out, follows up; doesn't edit code) and the **board** next to it. A task
  comes on screen when `task open` / `task agent` needs it (the controller creates it with `--no-focus`), with
  its **role agents**: implementer, tester (on demand), reviewer (on demand, read-only, fresh session).
  - **With herdr workspace groups** (`workspace create --group`, the local fork): the epic is a sidebar group
    named after its control workspace `<SHORT> · <title>`; each open task is its own workspace in that group with
    the tabs `dev` (implementer | tester), `review` (reviewer) and `bg` (background-task panes).
  - **Without them** (feature-detected; `TASK_LAYOUT=tabs` forces it): one workspace per epic with the
    `control` tab, a tab per open task and its `<label> · bg` tab.
- **Park:** `task park <id>` closes what the task has on screen and keeps the worktrees, TASK.md (`parked:` in
  the front matter + a Log line) and the role sessions; the next `task open` / `task agent` brings it back with
  the same conversations (resumed by id). It refuses while an agent is working or blocked, and while a pane runs
  something other than a shell (`--force` closes those).
- **Auto-park:** tasks done upstream, or idle for 8 hours (`TASK_PARK_HOURS`; idle = newest of TASK.md and the
  role transcripts) that have a TASK.md Next step, are parked by `task autopark`, which runs from
  `task epic open`, `task epic sync` and every 15 minutes inside the running board. No daemon. A working or
  blocked agent is never parked.
- **WIP limit:** opening a 4th task in an epic (`TASK_WIP_LIMIT`, 3) warns and suggests the idlest task to park;
  it never refuses.
- **Board:** `task board [epic]` — columns planned / in progress / review / test / done, from Azure / GitHub only
  (`task status --all --json --pr`, no tokens; PR state cached 5 minutes). Azure (`System.State`): New → planned,
  Active → in progress, Review or an open non-draft PR awaiting review → review, Test / QA / validat* → test,
  Closed / Done / Removed → done. GitHub (issue): open → planned, open draft PR → in progress, PR awaiting review
  → review, label `qa`/`test` → test, closed or PR merged → done. Live agents, screen state, parking and the cycle
  stage never move a card: `parked` is a dim tag, and `c` toggles a dim `cycle <stage>` tag. When `gh` fails (no
  VPN) the board keeps the last PR answer marked `stale <age>` and says so in its header. Role tokens are colored
  by state, on the board and in `task status`: working green, blocked red (needs you), done cyan, idle grey; narrow
  panes show `i● t· r!`. Keys: `h/l j/k` move, `enter` brings the task up, `u` brings it up without focus, `p`
  parks it, `c` cycle tags, `a` auto-park now, `?` help, `q` quit. It redraws without flicker
  (frame built off screen, written in one go and only when it changed). A running board keeps the code it
  started with: `task board <epic> --restart` restarts only the board pane (no auto-park on that restart).
- **Background panes:** the `background-panes` skill, inside a task, puts its monitors in the task's `bg` tab
  (`task bg` prints its first pane) instead of next to the agent.
- **Desks:** `task desk [personal|<TASK_WORK_NAME>]` opens one workspace per account (`Desk · <name>`, in a
  `Desk` group when herdr has groups) with standing **triage**, **docs** and **infra** agents (Sonnet unless
  `TASK_MODEL_<role>` says otherwise), whose memory is `$TASK_ROOT/_desk/DESK.md`.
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
- **Sessions per stage, not forever:** `task/hooks/context-guard.sh` (a global UserPromptSubmit hook in
  `~/.claude/settings.json`) tells the agent, once the context passes 150k tokens (`TASK_CTX_LIMIT`), to bring
  TASK.md up to date and suggest `/clear`. After a `/clear`, `task agent` adopts the new session and keeps the
  old ids in `previous_<role>`, so `task stats` still counts them for the role.
- **Finished upstream:** `task epic sync` marks a task `done` when its work item / issue is closed; done tasks
  are parked (`task close` still removes their worktrees).
- **Cheap lookups:** `claude/agents/lookup.md` (Haiku, read-only) answers Kibana / Azure / PR questions with
  a short summary, so large raw outputs stay out of the main context.
- **EPIC.md in every task agent:** a CLAUDE.md import from outside the folder makes Claude ask about external
  imports in every new folder, so the SessionStart hook adds EPIC.md instead (on start, resume and clear), and
  after a compaction it adds the current TASK.md too.
- **Task cycle:** plan → dev → review → test → docs → pr (a PR round with colleagues returns to plan), exits
  done / discarded / paused. The state is `.task/state.json` (stage, stage log with times, `ready`, rounds),
  written only by `task` under an exclusive lock (flock(2); perl takes it on macOS, which has no flock(1)).
  The agent says a stage is done with `task ready . <next>`; the user confirms with `task stage <id> <next>`.
  Usual steps: forward one, back to dev or plan, pr → plan (a new round), any → paused / discarded, done only from
  pr; anything else warns and asks (never refuses). Exits: done and discarded offer `task close` (the branches
  stay), paused parks the task (its name says `paused` when it comes back). `task status` shows the stage.
  Leaving plan with an empty change map warns and asks.
- **Roles per stage:** when the user confirms a stage, its role gets a short briefing (and is started if needed):
  the implementer for plan / dev / docs / pr (one session, resumed), a fresh read-only reviewer for each review,
  the tester for test (its own session). The previous role's pane is closed (its session kept) unless it is working
  or blocked; the implementer's pane stays. `TASK_CYCLE_ROLES=0` turns this off. A Stop hook in each task folder
  (`task/hooks/stop-reminder.sh`; `task hooks [--apply]` writes it into existing folders) reminds the agent once
  per stage to update Next step and the map and to call `task ready`; it never loops.
- **Panel keys:** cycle panel `y` confirm the proposed stage · `]` / `[` next / previous · `p` pause · `s` ask the
  implementer to propose a stage · `c` PR comments · `a` approve drafts · `?` help · `r` redraw · `q` quit
  (an unusual step or leaving plan with an empty map needs the key twice); map panel `?` · `r` · `q`.
- **PR rounds:** in pr, the cycle panel refreshes the task's PR every 5 minutes (`task pr <id> sync`: reviews,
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
- **The ∞ and the numbers:** the cycle panel draws the cycle as an ∞ in braille (left lobe plan → dev → review,
  right lobe test → docs → pr; the current stage's arc in its color, the round under it), and the linear strip when
  the pane is small. `task cycle <id> --history [--json]` lists every stage change with the time spent per stage;
  `task stats` adds the tasks with a stage, hours per stage and the average number of rounds.
  The stage is the development phase, never a mirror of Azure DevOps or GitHub: it changes only through `task stage`
  (the user) or `task ready` + the user's confirmation; upstream data may only show as a badge. A task without a
  stage shows "stage not set" (panel and workspace name). `task migrate-stage` only gives tasks an empty state;
  `--unset-inferred` unsets the stages an older version inferred from upstream.
  Panels are English: Portuguese values written before (descartada, pausada, planejado…) still read and are
  rewritten on the next write, or all at once with `task migrate-stage --lang-en --apply`.
- **Change map:** `.task/map.json`, built by the implementer in plan: nodes (external / service / data / flag /
  test / api, a one-line summary, status planned / doing / done / failed) and edges `A B` = A depends on B.
  `task map <id> render` draws it left to right with graph-easy (Graph::Easy in `~/.local/perl5`; south or the
  work order alone when the pane is narrow), colored by status, with everything depending on a failed node
  shown as blocked; `order` prints the work order, `mermaid` a flowchart for the PR description.
- **Task control tab (`TASK_CYCLE=1`):** the implementer on the left; on the right the cycle panel
  (`task cycle <id> --watch`: stage strip, round, time in stage, what waits on you, Next step) over the map
  panel (`task map <id> render --watch`): implementer top-left, cycle top-right, the map full width at the
  bottom (the chart needs ~86 columns; top-down or the work order alone when the pane is smaller). Both redraw only
  when their files change. `task panels <id>` adds them to a task already on screen without closing anything (only
  while its implementer is idle). Graph::Easy comes from `task/deps.sh` (CPAN into `~/.local/perl5`). In the workspaces layout
  the task's workspace is named with its stage (`6424 · inatividade · dev`, `… · pr r2`); lookups still match.

| Command | What it does |
| --- | --- |
| `task new <ticket\|-> "<title>" --repo R [--repo R2] [--epic E\|gh:owner/repo#n] [--personal] [--base B] [--variant V]` | Folder, worktrees + branches, `.env*` copied, `TASK.md`; links the epic (Azure parents, or a new sub-issue) and opens the task tab |
| `task open <id> [--no-agent] [--no-focus]` / `task list [--all] [--json]` | Brings the task up (tab or workspace) + implementer, unparking it / tasks with epic, on screen (●), parked (◌) and live role states |
| `task park <id> [--force]` / `task autopark [epic…] [--dry-run]` | Parks a task (off screen, sessions kept) / parks those done upstream or idle >= 8h with a Next step |
| `task board [epic] [--json\|--once]` / `task board <epic> --restart` | Live board of the epic (runs in the control tab) / restart it with the current code |
| `task stage <id\|.> [stage] [--json]` / `task ready <id\|.> <next> [--note T]` | Shows or sets (confirms) the cycle stage / the agent proposes the next stage |
| `task epic new` / `task epic close <epic>` / `task move <task> <epic>` | New epic (wizard or flags), archive an epic, move a task between epics |
| `task panels <id\|.>` | Adds the cycle + map panels to a task already on screen (idle implementer only) |
| `task migrate-stage [epic] [--apply]` / `--unset-inferred [--apply]` / `--lang-en [--apply]` | Empty state (stage not set) for tasks without one / unsets stages inferred from upstream / rewrites Portuguese values (all dry run by default) |
| `task cycle <id\|.> [--watch\|--json]` / `task map <id\|.> add-node\|add-edge\|set\|render [--watch]\|order\|mermaid\|show` | Cycle panel / change map |
| `task bg [id]` | First pane of the task's `bg` tab (created on demand) |
| `task desk [personal\|<work name>] [--no-agent]` | The account desk with its triage / docs / infra agents |
| `task epic relayout <epic> [--apply]` | Moves an existing epic to the current layout; dry run by default |
| `task agent <id> [implementer\|tester\|reviewer] [--focus]` / `task agent <epic> controller` | Starts or finds a role agent (same session every time) and prints its herdr name |
| `task epic list\|open <epic> [--no-board]\|pick` | Epics / the epic's control: controller + board (task tabs come on demand) |
| `task epic sync [--all\|ids]` | Links tasks to their epics (Azure / GitHub), refreshes upstream state and the EPIC.md task lists |
| `task epic new --github owner/repo "title" [--short S]` | Personal epic: issue labeled `epic` (issues must be enabled on the repository) |
| `task add-repo <id> <repo> [--variant V \| --branch B]` | One more worktree |
| `task review <owner/repo> <pr> [--review]` | Task of a PR (ticket from the branch), creating it if needed; `--review` hands `/code-review` to the task's reviewer |
| `task new-from-issue <owner/repo> <issue>` | Task from an issue (title via `gh`) |
| `task capture [text]` | Line in the current task's log, else the Inbox |
| `task status [epic] [--pr] [--json] [--all]` | Per epic, active tasks (● on screen, parked) with upstream state, live roles, Next step and, with `--pr`, each worktree's PR / checks / review (looked up in parallel, each with its folder's gh account via direnv; the text streams task by task, and an org IP allow list shows as `gh blocked … (VPN off?)`); `--all` adds done tasks and the board column |
| `task handoff <id> <pane\|agent>` | Asks an existing conversation to write what it knows about the task into TASK.md (moving old sessions over) |
| `task stats [--days N] [--json] [--save]` | Token use per session: average/peak context per call, compactions, subagents' share, sessions inside task folders; `--save` keeps the numbers in `_stats/` |
| `task close <id>` | Refuses with pending changes or a working/blocked agent; shows merge state; asks for the id; removes the worktrees (branches stay) and the task's tab or workspace; `TASK.md` stays with `status: closed` |
| `task migrate [--apply] [--drop-links]` | One-off: moves loose sibling worktrees into task folders, leaving compatibility links at the old paths |

Test: `task/tests/e2e.sh` (inside herdr) runs everything against an isolated herdr session with fake `az`/`gh`
and real Claude agents (one Haiku prompt and one `/compact`), and checks sessions, resume, the hook, the
layout, park / auto-park / WIP, the board (data and keys), the bg tab with the background-panes skill, desks
and the relayout plan. `E2E_GROUPS_BIN=<herdr with --group>` adds the workspace-per-task checks on a second
isolated session (`tkg`); without it they are reported as skipped.

gh-dash keys: `T` open the PR's task, `I` review it with Claude, `V` PR panel, `N` (issue) new task.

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

- Use the `aerospace/default-config.toml` for AeroSpace window manager customization.
- Import the VS Code settings and keybindings for a personalized editor experience.
- Install herdr (`brew install herdr`) and link `ghostty/` and `herdr/` into `~/.config/` (done by `install.sh`).
- Terminal tools: `brew install nushell starship atuin zoxide direnv fzf git-delta lazygit colima carapace gh lazysql lazydocker gitleaks`, then run `install.sh`.