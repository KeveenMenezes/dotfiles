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

- **bin/task** + **task/** — work organized by task (see [Tasks](#tasks)). `task/lib.sh` holds the herdr/git helpers, `task/default-layout.sh` the generic per-repo layout, `task/config.sh.example` the template for `~/.config/task/config.sh`.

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
herdr's native prefix is `ctrl+b` (its default; `prefix ?` shows every key): it is what the keyboard's
Fluxo layer sends (macro `hx`) and covers what has no API (detach, settings, copy mode). In the table
below, `prefix` = `ctrl+b`.

<details>
<summary>which-key map (generated by <code>whichkey.py doc --write</code>)</summary>

<!-- whichkey:begin -->
| Teclas | Ação |
| --- | --- |
| `ctrl+a w` | **workspaces** |
| `ctrl+a w w` | trocar de workspace |
| `ctrl+a w n` | novo workspace |
| `ctrl+a w r` | renomear workspace |
| `ctrl+a w x` | fechar workspace |
| `ctrl+a w j` | próximo workspace (menu segue aberto) |
| `ctrl+a w k` | workspace anterior (menu segue aberto) |
| `ctrl+a w g` | navegador do herdr |
| `ctrl+a w p` | seletor na barra lateral |
| `ctrl+a t` | **tabs** |
| `ctrl+a t t` | trocar de tab |
| `ctrl+a t n` | nova tab |
| `ctrl+a t r` | renomear tab |
| `ctrl+a t x` | fechar tab |
| `ctrl+a t h` | mover tab para a esquerda |
| `ctrl+a t l` | mover tab para a direita |
| `ctrl+a t 1` | tab 1 |
| `ctrl+a t 2` | tab 2 |
| `ctrl+a t 3` | tab 3 |
| `ctrl+a t 4` | tab 4 |
| `ctrl+a t 5` | tab 5 |
| `ctrl+a t a` | tab anterior |
| `ctrl+a t p` | próxima tab |
| `ctrl+a T` | **tarefas** |
| `ctrl+a T t` | seletor de tarefas (ctrl-n nova) (`^b ^t`) |
| `ctrl+a T n` | nova tarefa (ticket, título, repos) |
| `ctrl+a T c` | captura no log da tarefa (`^b ^n`) |
| `ctrl+a T e` | editar o TASK.md da tarefa |
| `ctrl+a T a` | adicionar repositório à tarefa |
| `ctrl+a T i` | nova tarefa a partir de issue |
| `ctrl+a T r` | revisar PR com o Claude |
| `ctrl+a T x` | encerrar a tarefa (confere e remove worktrees) |
| `ctrl+a p` | **panes** |
| `ctrl+a p v` | split à direita |
| `ctrl+a p s` | split abaixo |
| `ctrl+a p z` | zoom |
| `ctrl+a p r` | renomear pane |
| `ctrl+a p x` | fechar pane |
| `ctrl+a p b` | trazer pane de outra tab |
| `ctrl+a p e` | modo de cópia (v seleciona, y copia) |
| `ctrl+a p o` | scrollback no editor |
| `ctrl+a p h` | levar à borda esquerda |
| `ctrl+a p j` | levar à borda de baixo |
| `ctrl+a p k` | levar à borda de cima |
| `ctrl+a p l` | levar à borda direita |
| `ctrl+a p c` | limpar a tela da pane |
| `ctrl+a p w` | **trocar de lugar com a vizinha** |
| `ctrl+a p w h` | esquerda |
| `ctrl+a p w j` | baixo |
| `ctrl+a p w k` | cima |
| `ctrl+a p w l` | direita |
| `ctrl+a p f` | **foco (h/j/k/l, fica aberto)** |
| `ctrl+a p f h` | esquerda |
| `ctrl+a p f j` | baixo |
| `ctrl+a p f k` | cima |
| `ctrl+a p f l` | direita |
| `ctrl+a p f n` | próxima pane |
| `ctrl+a p f p` | pane anterior |
| `ctrl+a p f u` | última pane usada |
| `ctrl+a p R` | **redimensionar (h/j/k/l, fica aberto)** |
| `ctrl+a p R h` | divisória ← |
| `ctrl+a p R j` | divisória ↓ |
| `ctrl+a p R k` | divisória ↑ |
| `ctrl+a p R l` | divisória → |
| `ctrl+a p R m` | modo redimensionar do herdr |
| `ctrl+a a` | **agents** |
| `ctrl+a a a` | o que precisa de você (`^b o`) |
| `ctrl+a a l` | lista / pular para agent |
| `ctrl+a a n` | novo claude ao lado |
| `ctrl+a a j` | próximo agent |
| `ctrl+a a k` | agent anterior |
| `ctrl+a a o` | ir à última notificação |
| `ctrl+a g` | **git** |
| `ctrl+a g g` | lazygit (`^b ^g`) |
| `ctrl+a g p` | PR do branch atual (`^b ^r`) |
| `ctrl+a g d` | gh dash (PRs) (`^b ^p`) |
| `ctrl+a g w` | **worktrees** |
| `ctrl+a g w n` | nova worktree |
| `ctrl+a g w o` | abrir worktree |
| `ctrl+a g w x` | remover worktree |
| `ctrl+a g w c` | criar (diálogo do herdr) |
| `ctrl+a g w a` | abrir (diálogo do herdr) |
| `ctrl+a g w r` | remover (diálogo do herdr) |
| `ctrl+a o` | **abrir** |
| `ctrl+a o y` | yazi (arquivos) (`^b ^e`) |
| `ctrl+a o d` | lazydocker (`^b ^d`) |
| `ctrl+a o s` | lazysql (`^b ^s`) |
| `ctrl+a o p` | wiipo-pulse (ctrl+q esconde) (`^b ^w`) |
| `ctrl+a o k` | mapa do teclado (`^b ^k`) |
| `ctrl+a o f` | shell flutuante (`^b f`) |
| `ctrl+a s` | **sistema** |
| `ctrl+a s r` | recarregar config |
| `ctrl+a s c` | editar config.toml |
| `ctrl+a s m` | editar este menu |
| `ctrl+a s h` | ajuda: todos os atalhos do herdr |
| `ctrl+a s s` | configurações do herdr |
| `ctrl+a s b` | mostrar/esconder a barra lateral |
| `ctrl+a s q` | desanexar (fecha a janela) |
| `ctrl+a s t` | **tema do terminal** |
| `ctrl+a s t p` | Prometheus |
| `ctrl+a s t c` | Catppuccin Mocha |
| `ctrl+a s t k` | Kanagawa Wave |
| `ctrl+a s t g` | Gruvbox Dark |
| `ctrl+a s t z` | Zenwritten Dark (cinza) |
| `ctrl+a ^a` | manda ctrl+a para a pane (início da linha) |
| `ctrl+a ?` | o que só existe no nativo (ctrl+b) |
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
| `alt+1..9` | Switch to herdr workspace N (= task N) |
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

The keyboard's bootloader (Adafruit nRF52) can take firmware over Bluetooth. The `OTA` key of the
`Func` layer (top outer corner of each side) reboots **that half** into the bootloader's Bluetooth mode:
ZMK's reset behavior with `type = 0xA8`, the bootloader's `DFU_MAGIC_OTA_RESET`.

1. `kb-ota fetch` downloads the latest green CI build of branch `36` (`--branch` for another) into `~/Downloads/firmware-crosses/firmware/`. Or skip this step: `kb-ota send right --latest` fetches and sends in one go.
2. `kb-ota package` builds `~/Downloads/firmware-crosses/ota/crosses_{left,right}-ota.zip`. These are Nordic
   legacy DFU packages: the image from `0x26000`, device type `0x0052`, SoftDevice `0xFFFE` and CRC16,
   made with the Python standard library only. `kb-ota verify <zip>` checks a package.
3. `kb-ota send right` (or `left`), then press `Func` + `OTA` on that half. The upload starts by itself
   over the Mac's Bluetooth (`bin/kb-ota-ble.swift`, CoreBluetooth only, compiled once into
   `~/.cache/kb-ota`), implementing the bootloader's Nordic legacy DFU: start → init packet → image in
   20-byte packets with receipts every 10 → validate (CRC16) → activate. Without a Mac, the
   **nRF Connect** phone app (DFU) also takes the zip.
   `kb-ota send both [--latest]` does both halves in one run: it checks both packages first, updates the left
   half, and only after you confirm the left one is back (press Enter) asks for `Func` + `OTA` on the right one.
   Left goes first because `Func` + `OTA` on either half goes through the right half (the central, which runs
   the layers), and if the left fails the right keeps working with the Mac. Both bootloaders advertise the same
   name (`AdaDFU`), so only one half is ever in OTA mode; a failure on the left stops before touching the right.

If a transfer fails, the half stays in the bootloader's Bluetooth mode. After 6 minutes without
activity, the bootloader drops the broken transfer and restarts in Bluetooth mode
(`DFU_TIMEOUT_INTERVAL`). `kb-ota send` waits for that by itself when it finds a half-finished
transfer. It never sends the DFU "system reset" command: that reboots without the OTA flag and,
with no valid app, the nice!nano comes back in USB mode (cable only). Receipts every 4 packets:
the bootloader's BLE receive queue has 8 slots. The cable is needed once, to install a firmware that has the `OTA` key.

## Tasks

A task (ticket) is the unit of navigation; a project (repository) is only a layout recipe.

- **Folder:** `$TASK_ROOT/<ticket>-<slug>/` holds `TASK.md` (an Obsidian note when `TASK_ROOT` lives in a vault, and agent context: frontmatter, Context, Repositories, Decisions, Log), a `CLAUDE.md` that imports it, and one git worktree per repository on `feature/<ticket>/<slug>` (variants such as `-develop` get their own folder). A repository whose main clone is already on the task branch is linked instead.
- **herdr workspace** `<ticket> · <slug>`: an `agente` tab at the task root (sees every repository) plus one tab per repository with its layout. The layout comes from `~/.config/task/layouts/<repo>.sh` or the default, which leaves the run command typed (not executed) so open tasks don't fight over ports.

| Command | What it does |
| --- | --- |
| `task new <ticket\|-> "<title>" --repo R [--repo R2] [--base B] [--variant V]` | Folder, worktrees + branches, `.env*` copied, `TASK.md`, workspace |
| `task open <id>` / `task list [--all]` | Focus or build the workspace / list tasks with their herdr state |
| `task add-repo <id> <repo> [--variant V \| --branch B]` | One more worktree; the tab appears at once if the workspace is open |
| `task review <owner/repo> <pr> [--review]` | Task of a PR (ticket from the branch), creating it if needed; `--review` opens Claude on `/code-review` |
| `task new-from-issue <owner/repo> <issue>` | Task from an issue (title via `gh`) |
| `task capture [text]` | Line in the current task's log, else the Inbox |
| `task close <id>` | Refuses with pending changes; shows merge state; asks for the id; removes the worktrees (branches stay) and closes the workspace; `TASK.md` stays with `status: encerrada` |
| `task migrate [--apply] [--drop-links]` | One-off: moves loose sibling worktrees into task folders, leaving compatibility links at the old paths |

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