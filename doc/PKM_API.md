# PKM.nvim — `pkm.api` reference and invocation contract

*The programmatic surface an assistant or script drives the vault through. This
is the reference for `lua/pkm/api.lua` and the contract for calling it headless.
Policy — when and why an assistant uses it — lives in `doc/AGENT_PROTOCOL.md`;
this document is the mechanism.*

`require('pkm.api')` returns **data, never UI**. Every function is callable from
`nvim --headless`, so the surface is scriptable and testable without a screen.
It **wraps the existing cores** (it is a stable naming, not a second
implementation), and every write **reports what it changed** and keeps the index
in step — confirmation belongs to the interactive commands, so nothing here
acquires a prompt.

---

## Return convention

- **A write returns a table** `{ ok = boolean, … }`. On failure `ok = false` and
  `error` holds a one-line reason. On success the other fields carry the result
  (`path`, `applied`, `removed`, …).
- **A read returns its data directly** — an entry table, an array, a string, or
  `nil`.
- **Everything returned is plain data** (no functions), so any result is
  `vim.json.encode`-able. This is why `actions()` returns `{ id, label }` rows
  with the `run` closure stripped.

---

## Invocation

### From Lua, inside a running Neovim

```lua
local api = require('pkm.api')
local res = api.create('note', { title = 'Alpha', by = 'claude', tags = { 'foo' } })
-- res = { ok = true, path = '…/0007_note_ByClaude_Alpha.md', number = 7, … }
```

### Headless, returning JSON (the external contract)

An assistant running in a terminal shells out to Neovim, prints the JSON, and
quits. It needs an init that puts the **whole suite** on the runtimepath —
pkm-nvim **and** its siblings pkm-markdown and pkm-syntax — and points it at the
vault. Use the one the plugin ships, **`scripts/headless_init.lua`** (v1.85.0):

- it prepends pkm-nvim (its own repo) and the two siblings, found next to it —
  the layout of both a checkout (`…/pkm-suite/pkm-*`) and a Lazy.nvim install
  (`<data>/lazy/pkm-*`); `--pkm-suite=<dir>` names another parent;
- it **requires `--root=<vault>`** (an existing directory) — no default, no guess;
- it never touches the user's ShaDa;
- after `setup` it runs `api.health()` and **exits 1** on an incomplete session.

Every failure is one stderr line and exit status 1. Init flags go after a literal
`--`, and a vault path must be **quoted as one argument** (it contains spaces).

*Why not a two-line init.* `require('pkm').setup({ root_path = … })` with only
pkm-nvim on the runtimepath half-works: `create`/`find`/`read` succeed, while the
section writers — `insert_section`, `cite_source`, `annotate` with a heading —
need pkm-markdown's heading scanner. Since v1.85.0 they refuse with an error
naming pkm-markdown (earlier they crashed with `ipairs` over nil). A custom init
must mount all three plugins and should check `health()` before writing.

Then any function is one command:

```sh
INIT="<pkm-nvim>/scripts/headless_init.lua"

# create a note in the assistant's own vault
nvim --headless -u "$INIT" \
  -c "lua require('pkm.api').emit(require('pkm.api').create('note', { title = 'Alpha', by = 'claude' }))" \
  -c "qa!" -- "--root=P:/Note-Vault/02 - LLM-Claude"
# → {"ok":true,"path":"…/0007_note_ByClaude_Alpha.md","number":7,"filename":"0007_note_ByClaude_Alpha.md","title":"Alpha","tags":["by-claude"],"author":"Claude"}

# audit the vault
nvim --headless -u "$INIT" \
  -c "lua require('pkm.api').emit(require('pkm.api').audit())" -c "qa!" -- "--root=P:/Note-Vault/02 - LLM-Claude"

# query
nvim --headless -u "$INIT" \
  -c "lua require('pkm.api').emit(require('pkm.api').query('tag:direito AND type:note'))" \
  -c "qa!" -- "--root=P:/Note-Vault/02 - LLM-Claude"
```

**Clean stdout.** Under `--headless`, `print` and `vim.notify` go to the message
stream on **stderr**, so JSON printed with `print(vim.json.encode(...))` arrives
mixed with notify lines ("PKMView: saved view …"). Prefer `api.emit(value)`, which
writes only the JSON to **stdout**, and read stdout alone:

```sh
nvim --headless -u "$INIT" \
  -c "lua require('pkm.api').emit(require('pkm.api').structure())" -c "qa!" \
  -- "--root=P:/Note-Vault/02 - LLM-Claude" 2>/dev/null
# → {"ok":true,"total_notes":667,"views":[…],"tags":[…]}   (stdout only, parseable)
```

### A task in a file: `-l` (recommended)

Anything beyond a one-liner — several calls, a note body, wikilinks, a value
built by a program — belongs in a Lua **file** run with `-l`:

```sh
nvim -u "$INIT" -l task.lua -- "--root=P:/Note-Vault/02 - LLM-Claude"
```

`-l` runs the script after the init and quits by itself (no `-c "qa!"`), implies
`--headless`, and **exits 1 on any Lua error** — a syntax error or a raised error
in `task.lua` — with the message on stderr. The `-c "lua …"` and
`-c "luafile …"` forms do **not**: a Lua error there still ends with exit status
0, so a caller that trusts the exit code reads an empty stdout as an empty answer.
Arguments after the script reach it in `_G.arg`; the init's `--root` is read from
them as usual. (`print` and `vim.notify` still go to stderr under `-l`; use
`emit` for the result.) Verified on Neovim 0.11.3, Windows (v1.85.0 P2).

### Headless pitfalls

The first three were hit by a consumer (ferramentas-concursos); every one was
reproduced here before being written down (v1.85.0 P2, Neovim 0.11.3 on
Windows 10; `test/test_v1850_p2.lua` pins the ones a test can).

- **A wikilink closes a `[[…]]` long string.** A note body with `[[0042_note_x]]`
  inside a Lua long string written `[[ … ]]` ends at the wikilink's `]]`; the
  rest is parsed as code and the chunk fails (`'=' expected near …`). Use a
  level-2 long bracket, `[==[ … ]==]`; if the body itself contains `]==]`, go up a
  level — `[====[ … ]====]`. The level is free: pick one whose closer does not
  occur in the text.
- **`E5107` is a Lua syntax error in a `-c "lua …"` command.** What causes it in
  practice is the layer between the caller and Lua: a body with a real newline
  spliced into a quoted Lua string (`'…'` / `"…"` cannot span lines), or quotes
  and backslashes reshaped by the caller's shell. On Windows the whole command
  line is also capped at 32 767 characters — past it the process does not start
  at all (`WinError 206`, "the filename or extension is too long"). A task in a
  file run with `-l` (above) has none of these: no shell layer, no length cap.
  Through `cmd.exe` (`shell=True` in Python) a newline even truncates the
  command, so `qa!` never arrives and the headless nvim **waits forever** — never
  pass multi-line Lua through a shell.
- **Windows: read stdout as UTF-8 bytes.** `emit` writes raw UTF-8 (lines end in
  `\r\n`). Python's `subprocess.run(…, text=True)` decodes with the locale code
  page (cp1252) by default, which turns `—` into `â€”` **silently**; pass
  `encoding='utf-8'`. A note whose file holds invalid UTF-8 passes those bytes
  through `emit` verbatim, so a strict decode can then fail; `errors='replace'`
  is the defensive choice. Surrogates come from decoding with
  `errors='surrogateescape'`, and re-printing such a string — or any character
  outside cp1252, like `→` — to a cp1252 console raises `UnicodeEncodeError`:
  reconfigure the caller's stdout to UTF-8
  (`sys.stdout.reconfigure(encoding='utf-8')`) or write the result to a file.
- **The `-c` form opens `--root=…` as a buffer.** Arguments after `--` are file
  names to Neovim, so the session holds an empty buffer named after the flag. It
  is harmless (nothing writes it, and the shipped init disables swap files so it
  leaves no `.swp`); `-l` does not do this.
- **A bare number resolves only when one note holds it.** `resolve('0056')` (or
  `'56'`) finds the consolidated note numbered 56 — numbers are unique across
  note/agg/bib. Before v1.85.0 every bare number answered "no note matches". The
  unambiguous forms — a path, `note-0056`, `note[0056]` — always work, and are
  what to store.

**Vault selection.** The vault is whatever the init's `root_path` names, or the
registry default, or `$PKM_VAULT` — nothing outside the registry names a vault.
An assistant defaults to writing in its own vault; writing in another is an
explicit choice of `root_path` (see `doc/AGENT_PROTOCOL.md` § 5).

**Batch a task into one session.** Every headless launch starts cold and builds
the index on first use, so several operations belong in *one* invocation — chain
`-c "lua …"` calls or run one `lua` block — rather than one process per call. The
index then builds once and stays warm for the whole task; the saving grows with
vault size and applies to every `find`/`query`/`find_all`. (This is why a
persistent on-disk index is not needed yet — `doc/ROADMAP.md` Area 1.)

*A single-entry dispatcher (`pkm.api.cli(fn, json_args)`) is deliberately not
added yet; the raw form above is enough until the skill shows a concrete need.*

---

## Function reference

Grouped by domain. `path` arguments accept an absolute path; citation-taking
arguments (`target_ref`, `ref`) accept a `note[0042]` token, an identifier, or a
path.

### Notes

| Function | Returns |
|---|---|
| `create(note_type, opts)` | `{ ok, path, number, filename, title, tags, author }` — `note_type` is `"note"`/`"agg"`/`"bib"`; `opts = { title?, by?, model?, tags?, body?, source_author?, source_type? }`. `body` (string or list of lines) populates the note; `by` stamps the authorship demarcation (§ 7) — the `By<Author>_` marker, `author:`, and the `by-<agent>` tag; it must be one word of letters. `model` (v1.87.0) records the model that wrote the note in a `model:` frontmatter field. Headless: no prompt, no buffer opened. |
| `set_body(path, content, opts?)` | `{ ok }` — replace a note's body (the prose after the frontmatter); the frontmatter is preserved and the citation graph is reconciled to the new body. Refuses behind an unsaved buffer — in this session **or in another Neovim session** (v1.85.0; see *Unsaved buffers in other Neovim sessions* below). **With `opts`** (v1.85.0) it is the *checked* write, a one-note `write_notes`: `opts = { expected_sha?, dry_run?, by?, history?, timeout? }` → `{ ok, dry_run, by, changed, diff, sha_before, sha_after?, history?, error? }`; `last_updated_on` is stamped; `history` defaults to **false** here. On an **agent's note**, `by` is required and must name its author (§ *Two agents in one vault*); the opts-less form is refused there. |
| `write_notes(entries, opts?)` | `{ ok, dry_run, by, written, unchanged, notes = [{ path, changed, diff, sha_before, sha_after?, error? }], history?, rolled_back?, error? }` — write the bodies of **several notes as one checked batch** (v1.85.0). `entries = [{ path, body? \| content?, expected_sha? }]`: `body` is the prose after the frontmatter; `content` is the **whole file** as edited from an exported copy — its frontmatter must equal the note's, line for line, or the entry is refused (the frontmatter is the API's). `expected_sha` is the sha256 of the file's bytes when it was read (`file_sha`) — a compare-and-swap. `opts = { dry_run?, by? ('claude' in the history of a human note), history? (true), timeout? }`; an agent's note in the batch needs `by` naming its author, or the whole batch is refused. See *Checked batch writes* below. |
| `write_notes_preview(entries, opts?)` | the `write_notes` result with `dry_run = true` (pass the same `opts.by` the write will carry; v1.87.0) — every check, the per-note unified `diff` (of the body), `changed`, `sha_before`; writes nothing. The `tag_preview` twin. |
| `file_sha(path)` | the sha256 (hex) of the note file's bytes exactly as on disk — what to keep at export and pass back as `expected_sha`; `nil` if unreadable. Same value as `vim.fn.sha256(io.open(path, 'rb'):read('*a'))`. |
| `append_body(path, content, opts?)` | `{ ok }` — add to a note's body, same rules. `opts = { by? }`; on an agent's note only its author appends — another agent uses `annotate`. |
| `insert_section(path, heading, content, opts)` | `{ ok }` — write into a *named section* (found by heading text); `opts.mode` is `'append'` (default) or `'replace'`; `opts.by` names the caller (required on an agent's note, in either mode). Frontmatter preserved, graph reconciled. |
| `annotate(ref, content, opts)` | `{ ok }` — add a **marked comment** to a note that is **not** your own — a user's, or another agent's (the only way to add to one). The `By <Author>: ` marker is applied for you (not optional) and the block lands at a boundary — the end of `opts.heading`'s section, or the note's end — never inline. `opts = { by, heading? }` — **`by` is required** and signs the block (v1.87.0; no default). It writes only your block; the user's text is untouched. Authorisation is the caller's (see §§ 5.3, 7 in `doc/AGENT_PROTOCOL.md`); this supplies mechanism + marker, not permission. |
| `rename(ref, new_name, opts?)` | `{ ok, path, filename, title }` — rename a note. A consolidated note keeps its number and type prefix; `new_name` is the *human* part only, sanitised for you. Propagates through every citation. Headless twin of `:PKMNote rename`. |
| `changetype(ref, new_type, opts?)` | `{ ok, path, filename, type, title }` — change a consolidated note's type (`"note"`/`"agg"`/`"bib"`); renames the file to the new prefix and propagates through citations. Twin of `:PKMNote changetype`. |
| `transpose(ref, target, opts)` | `{ ok, path, filename, type, title, original_deleted }` — move a note to another PKM type (`target` = `"note"`/`"journal"`/`"scratchpad"`). This is both **promote** and **transpose**: the original is deleted unless `opts.keep_original`. For `target="note"`, `opts.subtype` picks note/agg/bib and `opts.title` names it. Twin of `:PKMNote promote`/`transpose`. |
| `delete(path, opts?)` | `{ ok, author, trashed }` — through the guard: refuses any note with no `By<Author>` marker, refuses another agent's note (`opts.by` must name the author, v1.87.0), and trashes rather than hard-deletes. |
| `merge(survivor_ref, absorbed_ref, opts?)` | `{ ok, survivor, redirected, absorbed_title }` — fold `absorbed` into `survivor`: append its body (under `opts.heading` if given), **redirect** its citation graph onto the survivor (inbound citers re-pointed, the survivor gains the absorbed note's outbound cites), union its topical tags, then trash it. The graph is redirected *before* the trash, so nothing dangles. **Both notes must be authored by the agent named in `opts.by`** (v1.87.0). Destructive — the act on `duplicates`/`unlinked_pairs` findings. |
| `authored_by(path)` | the agent author read from the filename, or `nil` for a human note. |

**Checked batch writes (v1.85.0).** For a script that edits a *set* of notes —
export, change the copies, apply them back — `write_notes` gives what a loop of
`set_body` (or writing the files itself) does not:

1. **Plan, all reads.** Every entry is checked before anything is written: the
   note exists and has a frontmatter; `expected_sha` still matches (else
   `"the note changed since it was read (sha mismatch)"`); a `content` copy kept
   the frontmatter; no note appears twice. Each note gets its body `diff`
   (unified, 3 lines of context). `dry_run` stops here.
2. **Guard.** No note to be written may have unsaved changes in this session or
   in another registered Neovim session (§ *Unsaved buffers in other Neovim
   sessions*); an unanswering session fails closed.
3. **Write, all or nothing.** Each changed note: body written (frontmatter kept),
   citation graph reconciled, `last_updated_on` stamped, index invalidated, open
   buffers reloaded. If one fails, the ones already written are **restored** —
   graph first (the edges their new bodies created on other notes are removed),
   then the exact previous bytes — and the result says `rolled_back = true`.
   Unchanged entries are skipped (`unchanged` counts them).
4. **History.** One JSON file per applied batch in `<root>/.pkm-history/`:
   `{ version, at, by, notes = [{ path, sha_before, sha_after, before }] }` —
   `path` relative to the root, `before` the full previous file text (enough to
   undo by hand). The newest 100 are kept. `history = false` skips it.

Any failure in 1–2 writes nothing (`written = 0`). Between the check and the
write there is a short window an outside edit could slip into; the sha is
checked once, at planning.

*Mechanism, not permission.* On a **user's** note this rewrites what the user
wrote, which `doc/AGENT_PROTOCOL.md` § 7 allows only under an explicit task
authorisation; `write_notes` supplies the safety (preview, precondition,
atomicity, history, author), not the right.

### Citations

| Function | Returns |
|---|---|
| `cite(source, target_ref)` | `{ ok }` — appends the citation and syncs both sides of the graph. Idempotent. |
| `uncite(source, target_ref, opts?)` | `{ ok, removed }` — removes every citation to the target; `removed` counts the tokens taken out. The tokens leave `source`'s text, so on an agent's note `opts.by` must name its author. |
| `cite_source(citing_ref, source, opts?)` | `{ ok, bib = { path, number, title, created }, cited, heading, token }` — record a **source**: find its bib note (by `source.title`, exact then substring, among indexed `bib` notes) or **create** one (`source.bibtex` at the top, optional `source.notes`; creating one **requires `source.by`** — v1.87.0, no default; `''` = an unmarked bib note; finding one needs no `by`), then cite it. Places the token under `opts.heading` (default `References`, created if absent) or, with `opts.heading = false`, at the body's end. Idempotent (`cited = false` if already present). Single-vault, like every citation. |
| `resolve(ref)` | `{ ok, identifier, type, short_id, path, title }` — resolve a reference to the note it names: a path, an identifier (`note-0042`), a token (`note[0042]`), or a **bare number** (`0042`/`42`, v1.85.0) when exactly one note holds it — several holders are refused, naming them. Every `ref`-taking function resolves the same way. |

### Tags

| Function | Returns |
|---|---|
| `tag(paths, ops, opts?)` | `{ ok, applied, errors }` — apply `{ add?, remove?, rename? }` across notes, writing to disk. Adding is open; a `remove`/`rename` touching an agent's note needs `opts.by` naming its author, else the whole batch is refused. |
| `tag_preview(paths, ops)` | `{ path, before, after }[]` — what `tag` would change, touching nothing. |
| `tag_note(path, ops, opts?)` | `{ ok }` — one named note; refuses to run behind an unsaved buffer. Same `by` rule as `tag`. |
| `rename_tag(from, to)` | `{ ok, applied, errors }` — rename a tag across the whole vault. Renaming onto a tag that already exists **merges** the two (deduplicated); this is the vault-wide "merge tags" operation. `applied` counts the notes changed. |

### Query (read-only)

| Function | Returns |
|---|---|
| `find(term)` | `{ ok, term, views, tags, notes }` — case- and accent-insensitive search across view names, tags, and titles at once, in the **active** vault. The first call for "where are the notes about X", since a subject is often a *view*, not a tag. `notes` are **relevance-ranked** (each with a `score`, best first: exact title > prefix > word-boundary > substring > filename, a matching tag boosting, recency breaking ties); `tags` lead with the exact match. Several words match in any order (v1.88.0); a title holding the literal phrase outranks one holding the words apart. |
| `find_all(term)` | `{ ok, term, vaults }` — the **cross-vault** twin of `find`: sweeps every registered vault (and the active root), grouping matches per vault (`{ vault, number, root, active, notes, tags }`), each vault's `notes` **relevance-ranked** with a `score` exactly as `find`. Answers "which of my vaults holds X". Reads non-active vaults from disk without switching the active root (`index.scan_root`); matches titles/filenames/tags, not views. |
| `get(path)` | the index entry, or `nil`. |
| `read(ref)` | `{ ok, path, title, note_type, tags, author, body, cites, cited_by }` — one note **in full**: its body plus its **resolved** citation edges (`cites`/`cited_by`, each `{ ref, title, path, note_type }`). The retrieval atom for "retrieve before working" (§ 11.6); accepts a path or a citation reference. |
| `neighborhood(ref, opts?)` | `{ ok, seed, notes }` — the citation-connected **neighbourhood** of a note as readable entries (`{ path, title, note_type }`), walking the graph to `opts.cites_depth` / `opts.cited_by_depth` (default 1 each). The seed is returned separately and excluded from `notes`. Built on `export.collect_deep`; single-vault. |
| `context(term, opts?)` | `{ ok, query, seeds, notes }` — the one-call **RAG assembly** for a subject: `find`s the top `opts.seeds` (default 3, relevance-ranked) and expands each by its `neighborhood`, then merges/de-dupes/annotates — `notes` carry `relation` (`'seed'` \| `'linked'`) with seeds first by score, then linked by title. "Retrieve the relevant cluster before working" in one call. Composes `find` + `neighborhood`; single-vault. |
| `notes()` | every index entry, as an array. |
| `query(expr)` | `{ ok, matches }` — entries matching the filter DSL (as `:PKMBrowse`). |

### Views

| Function | Returns |
|---|---|
| `views()` | the view registry. |
| `view_members(name)` | the note paths matching a named view's full filter chain. |
| `set_membership(path, view_name, kind, opts?)` | `{ ok }` — add/remove a note from a view by writing the tags that define it. `kind` is `"add"`/`"remove"`; `remove` on an agent's note needs `opts.by` naming its author. Resolves the view's tag condition **against the note's present tags**, so a subview under an OR parent the note already satisfies is written unambiguously; returns an error (never a prompt) only when the change is genuinely ambiguous (distinct cheapest tag-sets) or the view is not a tag condition. |
| `save_view(name, expr)` | `{ ok }` — save a **top-level** view defined by a filter expression (the parentless twin of `save_subproject`). Replaces an existing view of the same name. Fails when the name is blank or the filter does not parse. |
| `save_subproject(name, parent, filter_expr)` | `{ ok }` — save a sub-view under an existing parent, defined by a filter expression. Fails if the parent is missing or the filter does not parse. Under the **containment** model the subview keeps its own filter as its membership and the parent rolls it up, so nesting never narrows or empties the child. To *move* an existing subview, use `reparent_view`, not a re-save. |
| `rename_view(old_name, new_name)` | `{ ok }` — rename a view in place, **re-pointing every child's `parent`** so a non-leaf renames without orphaning its subtree (unlike delete-old + save-new). Fails if the new name is taken; a config-defined view can't be renamed here. |
| `reparent_view(name, new_parent)` | `{ ok }` — move a subproject under a new parent (the explicit "change parent"). Guards against a cycle (a view under its own descendant), a missing parent, itself, and a config-only view. A pure hierarchy move: the view keeps its members and the new parent rolls it up, so a reparent never empties it. |
| `delete_view(name)` | `{ ok }` — delete a view from `views.json`. Promptless (the caller owns the confirmation). Deleting a view with children **orphans** them (they re-level to roots) — `reparent_view` them first, or `rename_view`. A config-defined view can't be deleted here. |

**The view/tag model (containment).** A view is a saved **filter over tags** (the
same DSL as `query`). Nesting is **containment**: a subview matches its **own**
filter, and a parent matches its own filter **OR** the union of all its
descendants — so a parent always **contains** its children (a note in a subview
is a note in its parent), and nesting a view under another never narrows or
empties it. (Before v1.81.0 a subview was its parent's filter **AND**-ed with its
own — the reverse containment — which emptied a child whose notes did not also
satisfy the parent; that model, and its empty-composition warning, are gone.)
Putting a note "in" a leaf view means giving it the tags that view filters on,
which is why membership writes want a view that reduces to a **single defining
tag** (or a set the note already partly satisfies) — an OR of alias tags is
ambiguous to write (prefer one canonical tag; see `doc/CONVENTIONS.md` § Tags).
Read the whole shape cheaply with `structure()`.

### Structure (compact projection)

| Function | Returns |
|---|---|
| `structure()` | `{ ok, total_notes, views = [{ name, count, depth, parent, has_children }], tags = [{ tag, count }] }` — the view **tree** (roots first, children under each parent; each row carries its `depth`, its `parent`, and `has_children`) with per-view **match counts** (already reflecting each view's full parent AND-chain), the **tag catalog** with per-tag counts, and the note total — *without* dumping every full record the way `notes()` does. The cheap "what is in here / how is it organised" read to make **before** drilling in with `query`/`view_members`. |
| `tag_catalog()` | `{ ok, tags = [{ tag, count }] }` — the tag half of `structure()`, most-used first, for a caller that only needs the vocabulary. |

### Output (headless contract)

| Function | Returns |
|---|---|
| `emit(value)` | writes `value` as **one line of JSON to real stdout** (fd 1) and returns the encoded string. Use this instead of `print(vim.json.encode(...))` in headless invocations: under `--headless`, `print`/`vim.notify` land on the **message stream (stderr)**, so JSON printed that way is interleaved with notify noise. `emit` keeps stdout clean JSON — capture stdout alone (`2>/dev/null`) and it parses. |
| `health()` | `{ ok, root, markdown, syntax, errors, warnings }` — the **preflight**: can this session run the whole API? `ok = false` when a write would fail for an environmental reason — `root_path` not an existing directory, or **pkm-markdown not loaded** (the section writers need it). pkm-syntax missing is only a warning (no API function needs it). `scripts/headless_init.lua` calls it and exits 1 when it is not ok. |

### Unsaved buffers in other Neovim sessions (v1.85.0)

| Function | Returns |
|---|---|
| `buffer_state(paths, opts?)` | `{ ok, notes = [{ path, open, modified, where = [{ pid, modified, self? }] }], open, modified, instances = [{ pid?, server, status, error? }], complete }` — where each note is **loaded**, and whether **modified**, in this session and in every other registered Neovim session. `open`/`modified` list the paths; `instances` says how each session answered (`status` = `answered` \| `timeout` \| `unreachable` \| `error`); `complete = false` when a session could not be asked. `opts = { servers?, timeout? }`: `servers` adds RPC addresses to ask (e.g. an editor started with `--listen \\.\pipe\nvim-pkm`), `timeout` is the ms each gets (default 2000). Read-only. |

**Why it exists.** The unsaved-buffer guard of the writers used to look only at
the session it runs in (`bufsync.buffer_for`). A headless call is another
process, so it could not see the user's editor holding the note with unsaved
edits — the very case the guard is for. **How it works.** Every pkm-nvim
session **with a UI** registers itself on `UIEnter` in
`stdpath('state')/pkm/instances/<pid>.json` (`{ pid, server, root }`) and
removes the entry on `VimLeavePre` (`$PKM_INSTANCES_DIR` overrides the
directory). The check reads that directory, drops entries whose process is gone,
and asks each live session over its RPC server — through a short
`nvim --server … --remote-expr` with a timeout, so a stuck editor cannot hang the
caller — which buffers it has loaded and whether they are modified. Headless
sessions never register.

**The writers use it.** `set_body`, `append_body`, `insert_section`, `annotate`,
`tag_note`, `cite`/`uncite` (source **and** target, which gets the backlink) and
`cite_source` (the citing note) refuse with `ok = false` when the note is
modified in another session (`"the note has unsaved changes in another Neovim
(pid N) — save it there first"`), and **fail closed** when a registered session
does not answer (`"… did not answer — cannot confirm …"`). A note open but
**unmodified** elsewhere does not block: that session notices the file changed.

**Limits — what it cannot see.**

- A session that is **not registered**: one running a pkm-nvim older than
  v1.85.0 (until `:Lazy sync` + restart), one without pkm loaded, Vim, or another
  editor. Pass such an editor's address in `opts.servers` to `buffer_state` (the
  writers ask only the registry).
- Writes outside the list above — `rename`, `changetype`, `transpose`, `merge`,
  the batch `tag`/`rename_tag`, `set_membership`, `delete`, and the bib note a
  `cite_source` creates or links — check this session only. Call `buffer_state`
  first when that matters.
- The check and the write are two steps: an edit made in between is not seen
  (the window is the write's own duration).
- Swap files are deliberately **not** used: they exist only where `swapfile` is
  on, in a `directory` the reader would have to guess — and the author's config
  sets `noswapfile`, which makes a swap scan blind where it matters.

### UI state (read)

| Function | Returns |
|---|---|
| `ui_state()` | `{ current = { buf, name, title?, type? }, sidebar = { open, cursor?, highlighted?, highlighted_view?, lines? }, bufpanel = { open } }` — a plain-data snapshot of the interactive UI. The *inspect* half of agent-assisted smoke testing: drive the real mappings with `feedkeys` in a headless Neovim, then read this to assert the path behaved. Opens nothing. |

### Audit

| Function | Returns |
|---|---|
| `audit()` | `{ kind, severity, path, message }[]` — vault-integrity findings, errors before warnings. Read-only. |

### Revision (surfacing what to revise)

| Function | Returns |
|---|---|
| `related_unlinked(ref, opts?)` | `{ ok, note, candidates }` — notes **related to** `ref` but **not linked to it**, ranked, so you can decide whether to `cite`. Three signals: shared tag (2), shared title term (1), and **co-citation** (2 each — a source both notes cite, so notes leaning on the same references surface without a shared tag). Each candidate: `{ path, title, note_type, score, shared_tags, shared_terms, co_citations }`. Already-linked notes and non-topical tags (`by-claude`, near-ubiquitous) excluded. `opts.limit` (10), `opts.min_score` (2), `opts.graph` (true; `false` = cheap index-only, no candidate edge reads). Advisory, read-only; single-vault. |
| `unlinked_pairs(opts?)` | `{ ok, pairs }` — the **vault-wide** twin: every *pair* of notes related but unlinked, ranked — the "review the whole vault for missing links" sweep. Same signals/exclusions as `related_unlinked`, over all pairs via inverted buckets; a bucket (tag / term / shared source) with more than `opts.bucket_cap` (30) members is skipped as non-discriminating. Each pair: `{ a, b, score, shared = { tags, terms, co_citations } }`. `opts.limit` (20), `opts.min_score` (3), `opts.graph` (true). Cost: one read of every note's edges — a deliberate sweep. Advisory, read-only; single-vault. |
| `stale(opts?)` | `{ ok, notes }` — the **review queue** for § 10: substantive `note`/`agg` notes likely to need re-checking, ranked. The strong signal is a **provenance gap** — no references (no bib citation and no `## References`/`## Sources` section) [3] or no date [1]; **age** only ranks among flagged notes (+1/yr, capped), never flags alone unless `opts.min_age_days` is set (then any note older than that is included). Each: `{ path, title, note_type, score, reasons = { no_references?, no_date?, age_days? } }`. Advisory/heuristic — "look again", not "this is wrong". `opts.limit` (20), `opts.min_score` (1). Reads each candidate's frontmatter; single-vault. |
| `duplicates(opts?)` | `{ ok, pairs }` — near-**duplicate** notes: pairs whose content is substantially the same — the candidates for `merge`. Similarity is a weighted Jaccard blend of **body** words (0.5, the truest signal), **title** terms (0.3), and **tags** (0.2), over every pair of substantive `note`/`agg` notes (bodies from the index; all pairs compared, so a body copy under a different title is still caught — quadratic, a deliberate sweep). Each pair: `{ a, b, similarity, body_sim, title_sim, tag_sim }`, most-similar first, at/above `opts.threshold` (0.5). `opts.limit` (10). Advisory, read-only; single-vault. |

### Export

| Function | Returns |
|---|---|
| `collect(seed_paths, opts)` | `string[]` — the citation neighbourhood of the seeds within the depth budget (`{ cites_depth?, cited_by_depth? }`). Pure. |
| `export(paths, dest)` | `{ ok, copied, errors, dest }` — copy notes into a directory. |

### Vault

| Function | Returns |
|---|---|
| `vaults()` | every registered vault. |
| `active_vault()` / `default_vault()` | the active / default vault. |
| `vault_of(path)` | the vault a path belongs to. |

### Actions (enumerable bulk operations)

| Function | Returns |
|---|---|
| `actions()` | `{ id, label, interactive? }[]` — the bulk operations the plugin exposes, so an assistant can *discover* them. JSON-safe. |
| `run_action(id, paths, ctx)` | run one bulk operation by id over a list of notes, without the picker. An `interactive` one (`delete`) returns `false, err`: use `delete(path, { by })`. |

---

## Authorship

`create` with `by = <agent>` stamps authorship three ways
(`doc/AGENT_PROTOCOL.md` § 7): the `By<Author>` filename marker, the `author`
frontmatter field, and the queryable `by-<agent>` tag (`by-claude`, `by-gemini`;
before v1.87.0 every agent got `by-claude`). `query('tag:by-gemini')` lists one
agent's notes. `delete` honours the filename marker — the one signal that
survives a copy or a move between vaults.

### Two agents in one vault (v1.87.0)

When two agents share a vault, each keeps its own notes. A note with a
`By<Author>_` marker is changed only by a call whose `by` names that agent
(case-insensitive). Guarded: `set_body`, `append_body`, `insert_section` (both
modes), `write_notes` / `write_notes_preview`, `delete`, `merge` (both notes),
`rename`, `set_title`, `set_source_meta`, `changetype`, `transpose`, `uncite` (the
source note), `tag` / `tag_note` with `remove` or `rename`, and
`set_membership(…, 'remove')`. Another agent's `by`, **or no `by` at all**, is
refused before anything is written:

```
{ ok = false, error = "refusing to rewrite 0007_note_ByClaude_x.md: it was authored
  by agent 'claude' and this call is by 'gemini'. Only its author may rewrite it; to
  add to another agent's note, use annotate(…, { by = '<you>' }), and cite it freely" }
```

So pass `by` on **every** write, your own notes included. Toward another agent's
note: read it, `cite` it (the edge), add a tag, and add a signed block with
`annotate(…, { by = '<you>' })`. Human notes (no marker) are not this guard's
concern. `by` is declared, not authenticated: the guard stops the honest
mistake. Graph maintenance still reaches the other agent's note as an *edge* —
`cite`/`uncite`/`rename`/`set_title` update its `cites`/`cited_by` frontmatter,
and `merge` re-points the citation tokens of the notes that cited the absorbed
note. The vault-wide `rename_tag` and `run_action` are not guarded.

## Coverage

The surface above is the base layer; it grows as the protocol's operations are
wrapped. The note-lifecycle writes (`rename`, `changetype`, `transpose` — the
last covering both promote and transpose), the view-membership writes
(`set_membership`, `save_subproject`), and the vault-wide `rename_tag` (which
subsumes `tags.merge`) landed in v1.18.0. Top-level view creation (`save_view`),
the compact projection (`structure` / `tag_catalog`), and the clean-stdout helper
(`emit`) landed in v1.75.0 — with `set_membership` made present-tag-aware so
OR-composed subviews are writable. The marked-comment write into a
*user's* note (`annotate`) landed in v1.19.0. The UI snapshot (`ui_state`) landed
in v1.20.0. The find-or-create source citation (`cite_source`) landed in v1.22.0.
Cross-vault search (`find_all`) landed in v1.23.0, relevance ranking in v1.24.0,
the retrieval reads (`read`, `neighborhood`) in v1.25.0, the RAG assembly
(`context`) in v1.26.0, and the first revision aid (`related_unlinked`) in v1.27.0.
Still not exposed (use the interactive commands, or a later increment): the in-place
`convert` normaliser and the vault lifecycle (create/merge/split). Track additions
here as they land.
