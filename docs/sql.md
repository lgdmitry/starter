# Custom MS SQL layer

Two local plugins on top of vim-dadbod. The commands — deploy, object lookup,
queries, completion — are `plugins-local/mssql` (spec `lua/plugins/mssql.lua`,
modules `mssql.*`, specs in `plugins-local/mssql/tests/`; how to run them:
`CLAUDE.md`). The connection list stays in the config (`lua/config/sqldbs.lua`,
loaded from `lua/plugins/dadbod.lua`): it describes this machine, not the plugin.
`docs/sql-refactor.md` records why the layer is split this way.

The pure part — tokenizer, formatter, linter, indent, trim on save — is the
local plugin `plugins-local/sqlkit` (spec `lua/plugins/sqlkit.lua`, modules
`sqlkit.*`). It knows nothing about dadbod, `sqlcmd` or connections, and has
its own specs in `plugins-local/sqlkit/tests/` (`run.lua` there). The
dependency goes one way: `mssql` uses the tokenizer (`sqlkit.token`).

## Modules

- `plugins-local/mssql/lua/mssql/conn.lua` — transport: connections (`g:dbs` from
  `lua/config/sqldbs.lua`, plus `DB_UI_*` from a project `.env`), auth (a port
  in the URL goes as `-S host,port`),
  encodings, running `sqlcmd` asynchronously with a progress spinner;
  `:SqlCancel` (`<leader>dc`) kills a running one, background lookups (database
  lists, the registry) included.
- `plugins-local/mssql/lua/mssql/target.lua` — *where* to go for a given file: which
  connection and which databases (see "Target resolution" below).
  `:SqlCacheClear` forgets what it cached. `:SqlWhere` (`<leader>di`) shows the
  resolved target; the lualine component (from `lua/plugins/dadbod.lua`) shows
  it only once known (`b:sqltarget`), because resolving queries the server
  synchronously. Viewing commands (`url_fallback`) also look in the
  connection's own URL database — first when the connection was picked by hand
  (`gK`), last otherwise; deploy stays strict.
- `plugins-local/mssql/lua/mssql/win.lua` — the result windows: one vertical split for object
  code, one bottom split for query results and deploy output, and one window
  beside the bottom one for lookups made from them — message text, enum
  values, table rows, `:SqlUsages` — so `K` on a tvID in a query result never
  overwrites the result, and inside object code never replaces the code (a
  new result opens to the left of an open lookup, not as a second strip); the
  next answer of the same kind reuses its window, but the previous one is not
  wiped: it stays a hidden buffer and `<C-o>` / `<C-i>` in the window walk
  back and forth (`mssql.win.keep` = 30 answers; the same object again
  replaces its older answer). `b:sqlctx` in them keeps file/conn/db, so `K`,
  `:SqlRows`, `:SqlRun` inside a result window go where the result came from.
  A focused result window always starts in normal mode, even when `<F5>` was
  pressed in insert. The answer doesn't take the focus if you have left while
  `sqlcmd` was running — another window (a picker, lazygit), a mode other than
  normal, or a pending prompt (still in insert with nothing typed since the
  launch doesn't count): it is then opened or updated in the tab the query came
  from, in its usual place (a bottom answer goes under the query's window if
  that tab isn't the current one), and the cursor stays where it is
  (`mssql.win.origin`).
- `plugins-local/mssql/lua/mssql/deploy.lua` — `:SqlDeploy` (`<leader>dd`,
  `<F5>` in normal/insert): deploy the current `.sql` file (the keys are global,
  so on any other file it only warns — the buffer is not even saved;
  input encoding: a BOM or valid UTF-8 goes as `-f i:65001`, any other file as
  cp1251, `-f i:1251`, and UTF-16 with a BOM is left to `sqlcmd` to detect; a
  closed file is read for its headers and target through `mssql.conn.read_file`,
  which converts UTF-16 to UTF-8, and `fileencodings` starts with `ucs-bom`, so
  a buffer opens it as text too); `:SqlDeployFiles` (and `<leader>dd` on Tab-selected
  entries in a snacks picker / explorer, action in `lua/plugins/snacks.lua`)
  deploys several at once. A deploy stops at the first failed step — a file,
  database or server — and lists what was not reached. After a `_VIW` file with
  `DROP VIEW` it warns which INSTEAD OF triggers to deploy next: `<view>_TRG.sql`
  files of the same git repository with `instead` in the code, unless deployed to the
  same databases later in the run;
  `<Tab>` after `:SqlDeploy` completes a connection, then a database of its server
  — from the cache only: an unknown list is asked in the background and appears
  with the next letter;
  `:SqlDeployCommit [коммит]` (default `HEAD`, `!` to
  pick the connection) deploys the object files of a commit,
  bound to `<leader>dC` (HEAD; another commit by the command argument):
  `_FNC` (or the old `_FN`) and `_VIW` first, then `_TRG` (after the views:
  `DROP VIEW` takes its INSTEAD OF triggers with it), then `_PRC`. Suffixes are
  case-insensitive; inside `_PRC` the IP procedures `*_IP<letter>*` go first;
  among functions and views a file that mentions another one of the commit
  (outside comments and strings) goes after it. The rest of the commit is
  skipped with a warning naming the files; a merge commit is refused with a
  hint to name a commit from it. It
  refuses to deploy anything if one of those files differs from the commit on
  disk or has an unsaved buffer, because the deploy reads the disk. A file going into `icsMaster` is deployed to every
  server of the repo that has that database (dgsql: datagroup *and* billing/
  crocus) — `mssql.target.other_servers`; only when the connection came from the
  rules, not with `!` or an explicit connection name. `Alter/**` scripts are the
  exception: they go to one server only, even with `-- master` — a one-off data
  or schema change, run twice, is a second change nobody asked for. In a persistent query
  (`<leader>dt`) the connection and database come from its `b:sqlctx` (the
  `-- sqlquery:` line), not from the rules: the file is in no database folder,
  and the rules would just ask.
- `plugins-local/mssql/lua/mssql/object.lua` — `:SqlDef` (`K`), `:SqlRows` (`<leader>dr`),
  `:SqlEnum` (`<leader>de`), `:SqlUsages` (`<leader>du`), `:SqlFile` (`gf`):
  inspect an object in the database, find where a name is used, open the
  object's file in the repo. Replaces what SQLTools used to do in Sublime
  (`desc table` / `desc function` / `show records` / `show enum`). Names are
  read as `[[database.]schema.]object` with `[…]` / `"…"` parts, `db..object`
  included; in a four-part name the first part is a linked server: `K` goes to
  the connection with that host (or says there is none — the same name in the
  current database is another object), `:SqlRows` selects the full name over
  the current connection, `gf` and usages take the last part.
- `plugins-local/mssql/lua/mssql/query.lua` (query files; running them is
  `sections.lua`, exporting is `export.lua`) — `:SqlQueryFile [name]`
  (`<leader>dt`; not `<leader>dp` — that is LazyVim's profiler group): a query
  buffer bound to the connection and database of the current file, a new
  persistent one every time, opened in the current
  window (from a result window — in the window the result came from, not over
  the result) — a file `conn@db.sql` (`conn@db~N.sql` when
  taken; older ones are reopened by name, `:SqlQueryFile <Tab>`) in
  `.claude/scratchpad/sqlquery/` of the current file's repo (of the working
  directory's when the buffer has no file), so that Claude working in that repo
  can read it. Only if `.claude/scratchpad` already exists — it is what the
  repo's `.gitignore` lists; otherwise, and for a file outside any repo, in
  `stdpath("data")/sqlquery/` (`mssql.query.dir`). Names and the daily cleanup
  below cover the current repo's folder, the working directory's and the common
  one, not other repos; a name found in several opens from the first. Renaming
  keeps the folder. Both linters skip query buffers (`b:sqlquery`) unless asked
  with `:SqlLint` / `:SqlLintStd`: git sees such a file as all new. Its first line
  `-- sqlquery: conn/db` holds the binding (re-read on
  `BufReadPost`/`BufWritePost`, so it survives restarts and sessions; opening
  one does not touch the server — see `mssql.complete` below);
  `:SqlConn` (`<leader>ds`) picks another connection and database for the
  current query buffer and renames an auto-named file; in an ordinary `.sql`
  file it writes (or replaces) a `-- sqlquery: conn/db` first line instead —
  the file's pinned target, see "Target resolution".
  `q` in a query buffer saves it, closes it and goes back to the previous
  buffer. An empty query (only the `-- sqlquery:` line) is removed from
  disk, and an auto-named one gets a label from the query (`mssql.query.slug`:
  a leading `--` comment, else the first object after
  `from`/`join`/`exec`/`update`/`into`) — `conn@db~Orders.sql`, so it can be
  told apart in `:SqlQueryFile <Tab>`; `:SqlConn` keeps the label. A new name that differs only in case is the same
  file and is not renamed.
  Auto-named persistent files (`conn@db`, `conn@db~N`, `conn@db~label[~N]`,
  where `conn` is an existing connection — `otchet@buh` is a hand-given name)
  last only for the day: after startup (`VimEnter`, so that the session is
  restored first) those not modified since the start of today are removed.
  Open ones are kept: loaded or merely listed in this nvim (as a session's
  `badd` leaves them), named in a `badd` line of any saved persistence session
  (`mssql.query.session_dir`, compared by file name), or open in another
  running nvim (a swap file in `&directory` whose process is alive; swaps of
  dead processes don't count). Sessions and swaps are read once per pass, and
  only if some file got that far. Files named by hand stay until removed.
  A query buffer carries `b:sqlctx`, so a query opened from it inherits its
  connection instead of the rules.
  `:SqlRun` (`<leader>dx`, or `<F5>` in any mode, insert included — it
  overrides the deploy `<F5>` in query buffers) runs it, or the visual
  selection in any sql buffer. The visual keys (`<leader>dx`, `<F5>`,
  `<leader>do`, `<leader>dO`) send exactly what is selected (`getregion`:
  charwise, block — ragged `$` included — or whole lines), except that a
  section header cut by the selection still counts as the whole line; a typed
  range (`:'<,'>SqlRun`, `:5,10SqlExport`) is always whole lines.
  A `-- sqlquery: conn/db` line *below* the
  first one starts a section that runs on its own connection
  (`mssql.sections.sections`): the same query against dev and test in one file,
  answers in one window, each under its section's header. A line continuing
  something opened above — a block comment (nested too), a string literal, a
  `[…]` or `"…"` name — is not a header (`mssql.sections.headers`), so a
  commented-out section doesn't run on its own connection; anything left
  unterminated hides every header below it (the server rejects such a batch
  anyway). The file is tokenized only when a header-like line exists below the
  first one, and only up to the last such line. Sections run one
  after another (`<leader>dc` stops the rest); a selection starting mid-section
  takes the header above it; BOMs before a header don't hide it on any line
  (concatenated files carry them mid-file); an unknown connection in any header
  runs nothing;
  `!` ignores the headers and sends everything to the picked connection.
  `:SqlExport` and the batch export from a picker run sections the same way
  and write one file — a single section's answer as is, several under their
  header lines; an error or `<leader>dc` writes nothing. `:SqlDeploy` does not
  run sections: a file with a header below the first line is refused unless
  the connection is picked (`!`) or named, and in `:SqlDeployFiles` /
  `:SqlDeployCommit` it stops the whole batch (unless picked). `K`, completion
  and the status line still go by the first line.
- `plugins-local/sqlkit/lua/sqlkit/format.lua` — `:SqlFormat` (`<leader>df`, operator in normal
  mode, selection in visual; sql buffers only): format T-SQL by the dgsql/esql
  standard (skill `mssql-repo-skills:sql-standards`, `tsql-style.md`). Only the
  range, never the whole file on save — the standard applies to new/changed
  lines. Token level strictly inside the range (case, operator/comma/bracket
  spacing, `exists (`, `UNION ALL`, full date parts); block level (leading
  commas and their indent from the introducing line, aligned `=`, type/NULL/
  comment columns) for every block the range touches. Columns come from the
  rules alone (longest element), not from how neighbouring legacy lines are
  aligned. Does not re-layout statements (clauses, `case`, `begin`/`end`).
  Line count never changes, and a second run changes nothing: the block passes
  repeat while something moves (four at most). List boundaries follow bracket
  depth, not only indents: inside brackets without `select` everything between
  them is one list, an element starting on the bracket's line stays put, and a
  clause (`from`, `where`, …) at the list's depth ends it. After a `(select` in
  mid-line the column comes from that `select` (fields already 3 right of it),
  else from its `from`, else fields don't move; in a CTE list only the comma
  moves. A line with a lone `\r` inside is left as is (rebuilding it would glue
  words). `GO 5` and `GO -- …` end a batch like `GO`. `sqlfluff` from the
  `lang.sql` extra is removed entirely (mason, nvim-lint, conform —
  `lua/plugins/dadbod.lua`): as a format-on-save formatter it rewrote whole
  legacy files.
- `plugins-local/sqlkit/lua/sqlkit/lint.lua` — `:SqlLint`: `vim.diagnostic` (source `sqllint`,
  message starts with the rule anchor `S20: …`) by the same standard, only on
  lines changed vs git — gitsigns hunks, re-run on `User GitSignsUpdate`; a
  file not yet added to git counts as new entirely (gitsigns doesn't attach
  to untracked files, so `git ls-files` is asked once per buffer). With no
  changed lines the file is not parsed at all. It runs by itself only in a buffer
  that has been edited since it was read (`b:sqllint_edited`): a file opened just to
  read, or restored by a session, gets no diagnostics and costs no `git` at startup;
  `:SqlLint` asks for them explicitly. `:SqlLint!`
  switches the buffer to the whole file, `:SqlLint` back. Token rules are
  WARN, structural ones are HINT — heuristics over a pre-pass (`annotate`:
  paren depth, GO batches, the procedure and its END, begin/try/case stack),
  since T-SQL without semicolons only parses roughly from tokens. The current
  rule list is in `lint.lua` itself. Rules that need the schema (FK,
  DEFAULT, column types) are out of scope.
  Hygiene rules port `hygiene.awk` from skill `mssql-repo-skills:task-blockers`
  (anchors are its sections): `A2` — a declared variable that is never used or
  only written, `A6` — read but never assigned, or read before the first write
  (the finding sits on the read), `B1` — an alias nobody references (an outer
  join referenced only in its own ON, too; an inner join used as a filter is
  fine, and single-source queries are skipped). They work on tokens: exec
  out-arguments, `@ret =`, the callee's parameter names, `fetch … into` over
  several lines, `insert`/`update`/`delete` of a table variable, comments and
  strings are all told apart, which the awk regexps get wrong. A finding on
  `declare` can be caused by an edit elsewhere (the last read removed), so
  these carry the batch's line `span` and are shown when *any* line of the
  batch (procedure) changed, not only on changed lines. What `:SqlFormat` fixes by itself
  (case, spacing, alignment) has no rules of its own: the changed lines are run
  through the formatter dry (`sqlkit.format.format_lines`), and a line it would
  rewrite gets a WARN `SqlFormat: … → <how it should look>` — so the two can't
  diverge. A rewrite that only changes the *amount* of whitespace (indent,
  column alignment, doubled spaces) is not reported — it was more noise than
  help; a missing space (`@a=1`) still is. The tokenizer and word lists are shared with the formatter in
  `plugins-local/sqlkit/lua/sqlkit/token.lua`.
- `plugins-local/sqlkit/lua/sqlkit/std.lua` — `:SqlLintStd`: the external `tools/lint_sql.py`
  of the `mssql-repo-skills:sql-standards` skill as an addition to `sqlkit.lint`, not a
  replacement: it reads the file from disk and git (not the buffer) and prints only
  `file:line: anchor text`, but it has ~85 rules, file-level ones included (BOM/CRLF,
  GRANT, OptionsDB, the Desc header, `_TAB`/`_FK`/Alter). It runs asynchronously on
  `BufWritePost` (lines changed vs HEAD, a new file — all of it); `:SqlLintStd!` checks the
  whole file. That the script is there is also checked asynchronously (`fs_stat`): without
  the network the check hangs, so at most one is in flight, and saves made meanwhile wait
  for its answer (per buffer — the last one). Diagnostics have their own namespace, source
  `lint_sql`. Findings with anchors that `sqlkit.lint` already has or that `:SqlFormat`
  fixes (`std.COVERED`; the hygiene ones there, `H1-H4`, = our `A2`/`A6`/`B1`) are dropped —
  otherwise a line is underlined twice. If the buffer was edited while the script ran, the
  result is thrown away (the line numbers are already wrong); exit code 2 leaves the
  previous diagnostics alone. The path to the script is `vim.g.sqlkit_lint_sql` (by default
  the skills repository on `X:`), the interpreter is `vim.g.sqlkit_python`; without the
  script or python nothing happens, silently. A new rule in `lint_sql.py` is kept from
  being duplicated only if its anchor is in `COVERED`; when a rule gets implemented here,
  add its anchor there.
- `plugins-local/sqlkit/lua/sqlkit/trim.lua` — trailing spaces and tabs on save
  of `.sql` in the dgsql/esql mirrors (`BufWritePre` in
  `lua/config/autocmds.lua`). Only in lines changed against the file on disk (a
  new file: all of them), and never in a line that ends inside a string literal
  — trimming the whole file rewrote thousands of legacy lines and changed
  literal values. The disk, not git: it is synchronous and does not depend on
  gitsigns, whose data can lag behind at write time.
- Highlighting is Vim's own syntax, not treesitter: the sql grammar puts a third to
  nearly all lines of a dgsql procedure into `ERROR` nodes, and preparing its queries cost
  ~130 ms at startup. `lua/plugins/treesitter.lua` maps the filetype to a language that
  doesn't exist, so every plugin skips it; the dialect is `g:sql_type_default` in
  `lua/config/options.lua` (`sqlanywhere` knows `GO`, `RAISERROR`, `ISNULL`; the default
  Oracle one doesn't). Folds go by indent; `session.lua` drops the treesitter
  `foldexpr` that older sessions carry.
- `plugins-local/sqlkit/lua/sqlkit/indent.lua` — `indentexpr` for sql buffers, set from
  `plugins-local/sqlkit/indent/sql.lua` (plugin dir is ahead of `$VIMRUNTIME` in rtp, and
  `LazyVim.set_default` doesn't override an option set outside `$VIMRUNTIME`).
  Treesitter's sql `indents.scm` gives 0 for almost every T-SQL line and the
  runtime `indent/sql.vim` is for another dialect. Keeps the previous line's
  indent; +2 after `begin`/`(`; +3 after a lone `select`/`declare` and a
  procedure header; `end`/`)`/`AS`/`from`/`where`/leading comma snap to their
  pair when typed (`indentkeys`; a comma there is `0\,`, `0<,>` doesn't work).
- `plugins-local/mssql/lua/mssql/complete.lua` — sets `b:db` in ordinary `.sql` files (on the
  first change in insert mode — `TextChangedI`, not `InsertEnter`: insert mode
  is often entered by accident, and that alone shouldn't hit the server — by
  the `mssql.target` rules, never prompting), so that
  vim-dadbod-completion completes tables and columns by alias there too —
  without `b:db` it completes nothing from the database. The server is asked
  asynchronously (`mssql.conn.async`: `query` yields inside it), so typing
  doesn't wait — what is left is the plugin's own first table query, once per
  buffer. `b:db` is set only once the server has answered; a silent one is
  retried no sooner than a minute later, without a notification. Persistent
  queries get `b:db` here as well (from their `-- sqlquery:` line), not on `BufReadPost`:
  with `b:db` set, vim-dadbod-completion queries the server on `FileType`, and
  a query restored from the session would hit it at startup — before
  `config.sqldbs` has read the passwords, so `sqlcmd` asked for one. Saving a
  query drops `b:db` only when the connection or database in its first line
  changed; `:SqlConn` drops it at once.

Every command takes `!` (and has an uppercase-key twin: `<leader>dD`,
`<leader>dT`, `<leader>dO`, `<leader>dU`, `gK`) to pick the connection by hand
instead of by the rules.

## Target resolution

A server that doesn't answer is not «no such database»: the command says
`<connection> не ответил: <error>` (the first meaningful line of `sqlcmd`
output) instead of falling back to another rule. If a dev connection is silent
while the server is being chosen among them, you are asked; if the repo's other
server is silent, an `icsMaster` file is not deployed (`!` or a named
connection skips that server). Errors are not cached, only remembered for about
5 s so that one command doesn't wait for a timeout at every rule.

A `-- sqlquery: conn/db` first line (the persistent query's header; any number
of BOMs before it is fine) beats every rule below, in any `.sql` file: `<leader>dd`,
`K`, completion and the status line go to that connection and database without
asking, and an `icsMaster` file is *not* copied to the repo's other servers.
This is for one-off scripts kept outside a repo (a scratch folder), where the
rules have nothing to go on and every deploy used to ask for the connection.
Set it with `<leader>ds` or type it; the line is read from the open buffer, so
an unsaved edit already counts. An unknown connection name asks rather than
falling back to the rules; a database missing on the server refuses; picking
another connection by hand (`!`) ignores the line's database.

Target server and databases are resolved by `mssql.target` from the repo's
`.claude/repo-conventions.json` (the same rules the `deploy-commit` skill
uses): server by the top folder's environment, else by the environment of the
matching path rule (`ServiceControle/**` and `DataGroupWebService/Crocus/**` go
to crocus, their top folders are not in `topFolderMasks`; `ics_ua97/idf/**`,
`ics_ua97/BillingInBuh/**` and `ics_ua97/SAP/**` are datagroup, not ics_ua97),
address from
`.mcp.environments.json`; databases from the file's own `usBases ... OptionsDB`
guard if present (hex or decimal mask, the `dbName` and `OptionsDB` conditions
in either order; a guard before a `DROP` whose mask can't be read adds
«сторож не разобран» to the reason shown) (the mask is resolved against the `icsMaster.dbo.usBases`
of the *target* server — each server has its own registry, and `Crocus` is
only in crocus's; default's registry is used only when the target has no
`icsMaster`), otherwise by path rules; files under `Alter/**` take them only
from their first line (`-- ua` / `master` / `buh` / `crocus` / `dev` / `DUP_Old_Data`,
comma-separated; on a connection other than the one of a `-- sqlquery:` first
line that line is skipped and the next one counts),
an unknown name refuses rather than falling back. Without `repo-conventions.json`
there are fallback rules (dev connection by name/host, database from the first
path folder or the URL). Login/password always come from the connection with
the same host: `g:dbs` in `lua/config/sqldbs.lua` — one connection per server
(several per host, differing only in the database, made the host lookup pick
the alphabetically first one) with `${VAR}` expanded from the environment
(`SQLCMDUSER` etc.; the host comes from `MSSQL_SERVER_<DB>`, the instance —
`\snickers` for dev, `\test` for test — is set in the file itself); a project
`.env` (`DB_UI_*`, `tpope/vim-dotenv`) is still read, but `g:dbs` wins on a
name clash.

Passwords are not in the environment but in Windows Credential Manager, as
generic credentials `mssql:dev` and `mssql:test` (`dgsql_test` deliberately uses
`mssql:dev`; EXPRESS dev uses domain auth, `-E`; the other servers are outside
the domain). Add one with
`cmdkey /generic:mssql:dev /user:<login> /pass` (it prompts for the password).
Environment variables are inherited by every process and leak into logs and
agent transcripts; the credential store is DPAPI-encrypted and only hands out a
password on an explicit request. `sqldbs.lua` builds `g:dbs` at startup without
the stored passwords, then reads them asynchronously (one `powershell.exe`
`CredRead` call, ~1 s) and rebuilds `g:dbs` — a `:DBUI` opened during that
second caches the list without passwords; reopen it. Transitional fallback:
while a credential is missing, `SQLCMDPASSWORD` / `MSSQL_TESTPASSWORD` from the
environment are used; if both are missing a notification shows the `cmdkey`
command. Passwords are percent-encoded in the URL (dadbod decodes them) and
reach `sqlcmd` only through the child's environment, never `-P`. A URL with a
login and no password (right after startup, or no credential at all) doesn't
start `sqlcmd`, the command says «нет пароля»: it would take another account's
`SQLCMDPASSWORD` from the environment or try an empty one, and several failed
logins lock the account.

### Changing a password

1. Overwrite the stored credential — `cmdkey /generic` replaces an existing
   entry with the same target, no delete needed:
   `cmdkey /generic:mssql:dev /user:<login> /pass` (or `mssql:test`).
   Check with `cmdkey /list:mssql:dev`.
2. Restart nvim: `g:dbs` is built at startup, and `:DBUI` keeps the list it
   read first.

## Gotchas

`multicursor.nvim` replays keys on every cursor; the SQL commands themselves
bail out with a warning when there are extra cursors
(`mssql.conn.many_cursors`) — a replay can't be told from the keypress, so none
of the calls runs — rather than the multicursor layer overriding the keys:
overriding `K` there deleted the buffer-local `K` for good on exit.

No Cyrillic in SQL query text passed to `sqlcmd` via `-Q`: the command line
arrives as ANSI and the text gets mangled. Cyrillic in the returned result is
fine.

dadbod itself (completion, `:DBUI`) passes the query as a temp file, and in nvim 0.13
`tempname()` has forward slashes, which `sqlcmd` cuts at the colon (`file C: Access is
denied`): `lua/plugins/dadbod.lua` replaces the adapter's `input` function with one that
turns them back.

Do not route queries through dadbod's own `:DB` / `<leader>S`: its sqlserver
adapter calls `sqlcmd` with no `-f` at all, so both the query file it writes
and the output it reads back are ANSI — Cyrillic breaks in the *result*, not
just in the query. `sqlcmd`'s own output codepage is not worth relying on
either (`-f i:65001` vs `-f 65001` vs a BOM all behave differently, and it
seems to mirror whatever encoding it detected in the input file); detect the
bytes instead, which is what `mssql.conn.output_to_utf8` does. It decides for
the whole text first — damaged UTF-8 (mostly valid sequences) or cp1251 — so one
broken byte costs one U+FFFD and not all the Cyrillic; only inside damaged UTF-8
does a line go as cp1251 (stderr may use another code page).

The answer window (`:SqlRun`, `<leader>dx`) truncates columns at 255 chars
(`mssql.sections.column_width`, `sqlcmd -y/-Y`).

In the answer window (`:SqlRun`, `<leader>dx`) `<leader>dO` is `:SqlSave`: it
writes the shown text to a file. The window is `nofile`, so `:w` does not work.
The path is asked like the export's (default `<name>.txt` next to the source
file, relative answers from its folder).

`:SqlExport` (`<leader>do`; `<leader>dO` / `!` picks the connection and
database) writes the result as a plain table to a file, columns truncated at
8000 chars. Without an explicit path it asks for one like "Save As" does: the
prompt suggests `<name>.txt` next to the file (`<name>.export.txt` when that is
the source itself), a relative answer is taken from the file's folder (`~/…` is
the home directory), Esc or an empty answer cancels. There is no overwrite
confirmation on purpose: re-exporting into the same file is the usual case. An
explicit path (`:SqlExport out.txt`) is used as is, without the prompt. If the
file can't be written, the answer is shown in the result window, and a batch
goes on to the next file. The written file is opened in the current window, no split — the
export is wide and read on its own; `<C-o>` goes back (or it is reloaded and
focused where it is already shown; a buffer of that file without unsaved edits
is always re-read). If you have left while `sqlcmd` was running (the same test
as for the answer windows), nothing is moved: the file is only added to the
buffer list. In a snacks picker / explorer `<leader>do`
(`<leader>dO` — one connection for the whole batch) exports Tab-selected `.sql`
files one by one via `mssql.export.export_files`, without opening anything. For
each file a prompt suggests the output path (default `<name>.txt` next to the
source, as above); a relative answer is taken from the source's folder, and an
empty answer or Esc skips that file. The connection is picked by the file's own
rules, or once for the batch with `<leader>dO`. nvim strips only the first BOM
of a file, so the second one some files carry stays in the first buffer line as
text, and once `SET NOCOUNT ON;` is prepended the server sees it as `Incorrect syntax
near '?'` — so leading BOMs are stripped. The same goes for choosing a connection
(`bind`, which inserts the `-- sqlquery:` header above the first line): without
the strip the BOM ends up in line 2 of the file, and the server reports `Line 2 ...
near '?'`. Note that the dgsql
dev server reports itself as `EXPRESS-DEV\SNICKERS` (`@@servername`) — that
is not the esql box (`tank22`).
