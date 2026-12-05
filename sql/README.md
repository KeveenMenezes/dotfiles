# wsql / wsql-write — the DEV SQL Server for agents and scripts

Non-interactive siblings of `bin/lazysql-kc`. One source for the connection: the lazysql config
(`~/Library/Application Support/lazysql/config.toml`, the only `Provider = 'sqlserver'` entry, or `--conn NAME`).
The password comes from the Keychain (service `lazysql`, account = the `${env:NAME}` placeholder in the URL, stored
with `lazysql-kc set NAME`) and reaches `sqlcmd` only through `SQLCMDPASSWORD` in sqlcmd's environment: never argv,
never printed, never written to a file.

| Command | What it does |
| --- | --- |
| `wsql "SQL"` / `wsql -f file.sql` `[--conn NAME] [--max-rows N]` | Read-only query: trimmed output, `\|` between columns, at most N rows (200) |
| `wsql-write "SQL"` / `wsql-write -f file.sql` | A write: prints the target, runs all-or-nothing and commits, prints the rows affected |

- **wsql is read-only twice over.** (a) Write, DDL, transaction and procedure keywords outside comments and strings
  are refused (INSERT, UPDATE, DELETE, MERGE, TRUNCATE, CREATE, ALTER, DROP, EXEC, GRANT, REVOKE, DENY, SELECT … INTO,
  BULK / OPENROWSET, COMMIT / ROLLBACK / BEGIN TRAN, `sp_*` / `xp_*`…): use `wsql-write`. (b) The batch runs inside
  `SET XACT_ABORT ON; BEGIN TRAN … ROLLBACK`, so nothing persists even if (a) misses something.
- **sqlcmd commands are refused** in both (lines starting with `!!` or `:` — `:r`, `:out`, `:setvar`…), and variable
  substitution is off (`-x`).
- **Errors that stop the caller:** `tunnel 127.0.0.1:14330 down: ask the user to start it`; `no Keychain value for
  NAME: ask the user to run lazysql-kc set NAME`. Agents stop and ask; they never look for credentials.
- **Claude Code (Wiipo account):** `Bash(wsql:*)` is allowed, `Bash(wsql-write:*)` and `Bash(sqlcmd:*)` ask every time
  (ask rules prompt in auto mode too), and reading the Keychain directly or old transcripts is denied.
- Tests: `WSQL_PORT_OVERRIDE` / `WSQL_HOST_OVERRIDE` point at another endpoint; `WSQL_CONFIG` at another config.
