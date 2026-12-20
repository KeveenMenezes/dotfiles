#!/usr/bin/env bash
# Tests for nvim/lua/config/rider.lua (:Rider / <leader>or) in a headless nvim with fixture folders.
# vim.system, vim.notify and vim.ui.select are stubbed: Rider is never started.
#   bash nvim/tests/rider.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/rider-test.XXXXXX")" && pwd -P) # real path: macOS /var is a link
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/one/src/App" "$tmp/two/sub" "$tmp/none"
touch "$tmp/one/One.sln" "$tmp/two/a.sln" "$tmp/two/b.sln"
printf 'line1\nline2\n    line3\n' >"$tmp/one/src/App/Program.cs"
mkdir "$tmp/one/src/Folder.sln" # a folder named *.sln is not a solution

cat >"$tmp/test.lua" <<EOF
vim.opt.rtp:prepend("$here/..")
vim.g.mapleader = " "
local T = "$tmp"
local r = require("config.rider")
local launched, notes, offered
vim.system = function(cmd) table.insert(launched, cmd); return {} end
vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
vim.ui.select = function(items, _, cb) offered = items; cb(items[2]) end
local function reset() launched, notes, offered = {}, {}, nil end
local fails = 0
local function out(line) io.stdout:write(line .. "\n") end
local function check(name, cond, got)
  if cond then out("ok   " .. name) else fails = fails + 1; out("FAIL " .. name .. " — " .. vim.inspect(got)) end
end

r.setup()
check("defines :Rider", vim.fn.exists(":Rider") == 2)
check("maps <leader>or", vim.fn.maparg(" or", "n") ~= "")

-- one .sln above a file buffer: launcher with the file, its line and 0-based column
reset()
vim.cmd("edit " .. T .. "/one/src/App/Program.cs")
vim.api.nvim_win_set_cursor(0, { 3, 4 })
vim.cmd("Rider")
local want = { r.launcher, T .. "/one/One.sln", "--line", "3", "--column", "4", T .. "/one/src/App/Program.cs" }
check("file buffer: sln + file + line + column", vim.deep_equal(launched[1], want), launched)

-- no file buffer: the cwd is the start, only the solution opens
reset()
vim.cmd("enew")
vim.cmd("cd " .. T .. "/one/src")
vim.cmd("Rider")
check("scratch buffer: sln only, from cwd", #launched == 1 and #launched[1] == 2 and launched[1][2]:match("/one/One%.sln$"), launched)

-- two .sln in the nearest folder: vim.ui.select offers both, the choice opens
reset()
vim.cmd("cd " .. T .. "/two/sub")
vim.cmd("Rider")
check("two slns: both offered, sorted", offered and #offered == 2 and offered[1]:match("/a%.sln$") and offered[2]:match("/b%.sln$"), offered)
check("two slns: the chosen one opens", launched[1] and launched[1][2]:match("/b%.sln$"), launched)

-- no .sln: a warning, nothing opens
reset()
vim.cmd("cd " .. T .. "/none")
vim.cmd("Rider")
check("no sln: nothing opens", #launched == 0, launched)
check("no sln: warns", notes[1] and notes[1].level == vim.log.levels.WARN and notes[1].msg:match("No %.sln"), notes)

-- launcher missing: falls back to open -a Rider <sln>
reset()
r.launcher = T .. "/missing/rider"
vim.cmd("cd " .. T .. "/one")
vim.cmd("Rider")
check("no launcher: open -a Rider", launched[1] and launched[1][1] == "open" and launched[1][3] == "Rider", launched)

out(fails == 0 and "all passed" or (fails .. " failed"))
vim.cmd(fails == 0 and "qa!" or "cq!")
EOF

nvim --clean --headless -u NONE -S "$tmp/test.lua" 2>&1
