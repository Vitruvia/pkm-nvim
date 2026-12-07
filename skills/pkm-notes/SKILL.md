---
name: pkm-notes
description: >-
  Operate a PKM (personal knowledge management) vault through pkm-nvim's pkm.api —
  create, cite, tag, query, and audit notes, as your own durable memory or to
  assist the user's tasks. Use whenever you are working with pkm-nvim notes,
  journals, or vaults, or when you need memory that persists across sessions.
  The core rule: drive the vault through pkm.api, never by editing note files
  directly.
---

# Operating a PKM vault (pkm-nvim)

You have a knowledge vault reachable through **`pkm.api`**, a programmatic surface
over the pkm-nvim plugin. It is your durable memory and the safe way to read and
change notes. Full policy is in `AGENT_PROTOCOL.md`; the function reference is in
`PKM_API.md` (both bundled in this skill directory).

## The one rule

**Every state change goes through `pkm.api`. Never create or edit a note by
writing the file directly.** A note is not just text: it has an allocated number,
a schema-correct frontmatter, a bidirectional citation graph, and an authorship
marker. Editing files by hand bypasses all of that — it hand-picks numbers (that
collide), hand-copies frontmatter (that drifts), leaves the graph empty, and
strips your authorship. That failure is exactly why this surface exists. When the
API cannot express something, say so and ask — do not fall back to raw file edits.

**Prose is not off-limits — it goes through the API too.** Populate a note with
`create(…, body = …)`, and edit prose with `set_body` / `append_body`; the
frontmatter and the citation graph stay managed for you. You never need to touch
the file directly to write content. Citations are the one thing that is *not*
free prose: add them with `cite`, not by hand-typing tokens.

## How to call it

You are in a terminal; drive Neovim headless. `require('pkm.api')` returns data
(JSON-encodable) and never opens UI.

```sh
nvim --headless -u "<pkm-nvim>/scripts/headless_init.lua" \
  -c "lua require('pkm.api').emit(require('pkm.api').<fn>(<args>))" -c "qa!" \
  -- "--root=<vault path>"
```

- **Use the shipped init, `scripts/headless_init.lua`.** `<pkm-nvim>` is the
  plugin's directory — the Lazy install (`~/AppData/Local/nvim-data/lazy/pkm-nvim`
  on Windows, `~/.local/share/nvim/lazy/pkm-nvim` on Linux) or a checkout. It puts
  **all three** suite plugins on the runtimepath (pkm-nvim + its siblings
  pkm-markdown and pkm-syntax, found next to it), **requires `--root`** (no
  default vault — exit 1 without it), and exits 1 if the session is incomplete.
  **Do not hand-roll a "minimal" init** that only does
  `require('pkm').setup({ root_path = … })`: with pkm-nvim alone on the
  runtimepath, `create`/`find`/`read` work but `insert_section`, `cite_source`
  and `annotate(…, { heading })` refuse — they need pkm-markdown. If you must use
  your own init, mount all three plugins and check **`api.health()`** first
  (`ok = false` names what is missing).
- **Quote every argument that holds a vault path** — `-- "--root=P:/Note-Vault/02 - LLM-Claude"`;
  vault paths contain spaces. Flags for the init go after a literal `--`.
- **`api.emit(value)`** writes clean JSON to stdout; `print` goes to stderr mixed
  with notices.
- A **write** returns `{ ok, … }`. If `ok` is false, read `error`, stop, and
  report — never retry blindly or edit the file instead.
- A **read** returns its data directly.
- **Batch a task into one headless session.** Each `nvim --headless` starts cold
  and builds the vault index on first use; several operations in *one* session
  build it once and reuse it warm. Prefer **one session per task**, not one per
  call — the difference grows with vault size, and `find`/`query`/`find_all` each
  need the index.

**Anything beyond a one-liner: put the Lua in a file and run it with `-l`.**

```sh
nvim -u "<pkm-nvim>/scripts/headless_init.lua" -l task.lua -- "--root=<vault path>"
```

`-l` runs `task.lua` after the init, quits by itself, and **exits 1 on any Lua
error**. The `-c "lua …"` / `-c "luafile …"` forms exit **0** even when the Lua
fails — check stderr, or you will read an empty stdout as an empty answer. The
traps the one-liner leads to (all reproduced, v1.85.0):

- **Wikilinks close a `[[…]]` long string.** A body holding `[[0042_note_x]]`
  ends the string at its `]]`. Write bodies as `[==[ … ]==]`; if the text itself
  contains `]==]`, use `[====[ … ]====]`.
- **`E5107` = a Lua syntax error in `-c "lua …"`** — typically a real newline
  spliced into a `'…'`/`"…"` string, or quotes mangled by the shell. Windows also
  caps the command line at 32 767 chars (`WinError 206`), and through `cmd.exe`
  a newline truncates the command so nvim never sees `qa!` and **hangs**. The
  file + `-l` form avoids all of it.
- **Windows stdout is UTF-8 bytes, lines ending `\r\n`.** Python's
  `text=True` decodes as cp1252 by default (silent mojibake): pass
  `encoding='utf-8'` (add `errors='replace'` against a note with invalid
  bytes). Printing the result to a cp1252 console raises `UnicodeEncodeError`
  on characters like `→` — reconfigure stdout to UTF-8 or write to a file.
- **References:** a path, `note-0042` or `note[0042]` always resolve; a bare
  `'0042'` resolves only when one note holds that number (since v1.85.0).

Details: `PKM_API.md` § Headless pitfalls.

## Core operations

```lua
-- create a note WITH ITS BODY (ALWAYS pass by='claude' — it stamps authorship)
api.create('note', { title = 'AFO audit', by = 'claude', tags = { 'afo' },
                     body = 'What I learned…\n\n## Detail\n…' })
--   → { ok=true, path=…, number=…, filename='…_ByClaude_…', tags={…,'by-claude'} }

-- EVERY write passes by='claude' (v1.87.0): an agent's note is changed only by its author
api.set_body(path, text, { by = 'claude' })     -- replace a note's prose (frontmatter preserved) — YOUR OWN notes
api.append_body(path, text, { by = 'claude' })  -- add to a note's prose — YOUR OWN notes
api.write_notes_preview({ { path=p, body=t, expected_sha=s } }, { by = 'claude' })  -- diff of N notes, writes nothing
api.write_notes({ { path=p, body=t, expected_sha=s } }, { by = 'claude' })          -- N bodies, all-or-nothing + history
api.file_sha(path)             -- sha256 of the file NOW: keep it, pass it back as expected_sha
api.annotate(ref, text, { by = 'claude', heading = 'Notes' })  -- signed comment on a USER's (with permission) or ANOTHER AGENT's note; by is required
api.rename(ref, new_name, { by = 'claude' })      -- rename, keeping a consolidated note's number/type prefix
api.changetype(ref, 'agg', { by = 'claude' })     -- change a consolidated note's type (note|agg|bib)
api.transpose(ref, 'journal', { by = 'claude' })  -- move a note between folders (promote/transpose)
api.cite(source, target_ref)   -- link two notes (keeps both sides of the graph) — open toward any note
api.cite_source(note, { title='Stein 2003', bibtex='@book{...}', by = 'claude' })  -- find/create a source's BIB note, then cite it — use for SOURCES
api.tag(paths, { add = { 'x' }, remove = { 'y' } }, { by = 'claude' })   -- bulk retag (remove/rename on an agent's note needs by)
api.find('afo')                -- search views + tags + titles at once (ACTIVE vault) — START HERE for "where is X"
api.find_all('afo')            -- CROSS-VAULT: which of my vaults holds X? (groups matches per vault)
api.structure()                -- COMPACT map: views+counts + tag catalog, no full dump — START HERE to orient in a vault
api.views()                    -- list projects/views — a subject is often a VIEW, not a tag
api.view_members(name)         -- the notes in a view
api.save_view(name, 'tag:"x"') -- create a TOP-LEVEL view; api.save_subproject(name,parent,expr) for a child
api.set_membership(path, view, 'add')  -- put a note in a view by writing its defining tag(s)
api.query('tag:afo AND type:note')   -- filter the index → { ok, matches }
api.get(path)                  -- one note's index entry (metadata)
api.read(ref)                  -- a note IN FULL: body + resolved cites/cited_by — retrieve-before-working
api.neighborhood(ref, {cites_depth=1, cited_by_depth=1})  -- the citation-connected cluster around a note
api.context('subject')         -- ONE-CALL retrieval: find the subject + pull in its linked cluster (seeds + linked)
api.notes()                    -- every note (sample to find the real tag spelling)
api.audit()                    -- vault-integrity findings (read-only)
api.related_unlinked(ref)      -- notes related to this one but NOT linked yet — candidates to cite (revise the graph)
api.unlinked_pairs()           -- VAULT-WIDE: every related-but-unlinked pair, ranked — sweep for missing links
api.stale()                    -- notes likely needing a re-check: missing references/date (§10 review queue)
api.duplicates()               -- near-identical notes (body/title/tag similarity) → candidates for api.merge
api.delete(path, { by = 'claude' })   -- guarded: removes only notes YOU authored, trashes them
api.merge(survivor, absorbed, { by = 'claude' })  -- fold one note into another: body + redirected graph, then trash (both must be yours) — DESTRUCTIVE
api.actions()                  -- discover the enumerable bulk operations
api.buffer_state(paths)        -- is a note open/MODIFIED in the user's editor (another Neovim)? read-only
```

**The user's editor is another process.** The body/section/tag/citation writes
refuse when the note has unsaved changes in another Neovim session running
pkm-nvim (each registers itself when its UI starts), and refuse when such a
session does not answer. An `ok = false` saying *"unsaved changes in another
Neovim"* means: stop and ask the user to save — never retry around it. Before a
batch, or for an editor that is not registered, ask `buffer_state(paths,
{ servers = { … } })` first (`PKM_API.md` § Unsaved buffers in other Neovim
sessions).

See `PKM_API.md` for the complete list and every return shape.

**View/tag model — CONTAINMENT (v1.81.0+).** A view is a saved **filter over
tags**. Nesting is **containment, not intersection**: a parent's effective set is
its own filter **OR** the union of every descendant, composed **downward** — so a
parent **contains** its children (a note in a subview is a note in its parent) and
nesting never narrows or empties a view. A subview keeps its **own** filter as its
membership; the `parent` field only records *where it rolls up*, and is **not**
AND-ed in. **To group views under a parent, just create/`reparent_view` them under
it — never hand-edit the parent's own filter into an OR-union of the children's
tags.** That hand-built superset (the pre-v1.81.0 way to fake containment) is now
redundant *and harmful*: it pollutes the parent's own membership, so "add a note to
the parent" starts offering the children's tags instead of the parent's. Give a
pure container view its **own** identity tag (e.g. a near-empty `x-_meta` marker)
and let containment roll the children up.

Putting a note "in" a view means giving it the tags **that view's own filter**
needs (membership resolves against the OWN filter, not the roll-up) — so a
membership write needs the view to reduce to a single defining tag (or one the note
already partly satisfies). Keep one canonical tag per concept and avoid OR-of-alias
views (`doc/CONVENTIONS.md` § Tags). Use `api.structure()` to see the whole view
tree + tag catalog cheaply before drilling in.

## Finding notes

- **`find`/`query` search only the *active* vault.** They read one vault's index,
  so they cannot answer "which of my vaults holds X". For **cross-vault
  discovery** — when you do not yet know which vault a subject lives in — use
  **`api.find_all('term')`**: it sweeps every registered vault (and the active
  root) and groups the matching notes and tags per vault, reading the non-active
  ones without switching your active vault. (A raw filesystem grep still works and
  is allowed as a deeper fallback, e.g. for body text `find_all` does not index,
  but `find_all` is the first tool now.) Once you know the vault, use its index.
- **Within a vault, start with `api.find('term')`** — it searches view names,
  tags, and titles at once, case- and accent-insensitively. A subject is often a
  **view** (a saved filter), not a tag (searching `afo` finds the *AFO view*, not
  the tag `administração-financeira-orçamentária`), and `find` surfaces all three
  so you do not miss it. Then read `api.view_members(name)` or re-`query` with the
  real tag it reported. **Results come relevance-ranked** — notes closest to the
  term first, each with a `score` (an exact title beats a buried substring), tags
  leading with the exact match — so the top of the list is usually what you want.
- **A bare `query('tag:x')` that comes back empty is ambiguous** — "absent" or
  "wrong key". Never conclude a subject is absent from an empty tag query; run
  `find` first.
- **Titles default to the filename.** Do not force a hand-written prose title on a
  note unless a specific title actually helps the project; a filename-derived
  title is fine.

## Cross-vault references do not exist

Vaults never share a citation graph (a hard design rule). A `[Vault::note{xxx}]`
reference is inert descriptive text, **never** a real edge — and this is **not** a
permission-gated operation you may propose. Do not attempt to create cross-vault
citations. Only if the user *explicitly* asks to link across vaults: first offer
alternatives (summarise-and-cite *within* your own vault; or an inert descriptive
pointer), and explain the cost — it breaks the single-namespace guarantee, the
citation engine cannot maintain it, and it desyncs on any rename. To bring another
vault's knowledge across, read it and write your own note that cites within your
vault.

## Authorship — always mark your work

Create with `by = 'claude'`. It stamps three signals: the `By<Author>` filename
marker, the `author` frontmatter field, and the queryable `by-<agent>` tag
(`by-claude`; another agent gets its own, e.g. `by-gemini`). **Never create a
note without it.** When you add a comment to a note you did not author, use
`annotate(…, { by = 'claude' })`, which begins it with `By Claude: `.

**Two agents in one vault (v1.87.0).** A note marked `By<Agent>_` is rewritten,
deleted, merged, renamed, retyped, moved, retitled or stripped of tags **only by
a call whose `by` names that agent** — so **pass `by = 'claude'` on every
write**, your own notes included (a write with no `by` on an agent's note is
refused). Another agent's note (`ByGemini_…`): read it, `cite` it, tag it, and
add to it only with `annotate(…, { by = 'claude' })`. `query('tag:by-gemini')`
lists its notes.

## Safety and modes

- **Write in your OWN vault by default.** Working in a user vault is an explicit
  choice of `root_path`, and needs the permission the task grants.
- **Never delete or modify user-authored content** without explicit permission for
  that act. Deletion goes through `api.delete`, which refuses any note lacking your
  filename marker and trashes rather than destroys.
- **User mode** (your own vault + authorized others; read/append/create,
  non-structural) vs **Manager mode** (reorganising a vault — create/delete/move/
  rename of notes, views, tags — always with the user's approval). Every removal
  confirms. Details in `AGENT_PROTOCOL.md`.
- **You are not the developer of pkm-nvim.** If you find a plugin bug or a missing
  capability, record it for the developer; do not edit the plugin from a vault
  session.
- **Reference materials (`P:\Resources`): read freely, write only on request.**
  Reading the reference tree is a standing grant — consult it for sources. Writing
  there (renaming mis-named files, an author-requested reorganisation) is **not** a
  standing permission: ask for it scoped to the task, and the grant ends with the
  task. (`AGENT_PROTOCOL.md` § 6.2.)

## Notes are provisional — cross-check and record provenance

A vault is dynamic note-taking to **enhance learning**, not a store of settled
fact (`AGENT_PROTOCOL.md` § 10). Two habits follow:

- **On reading a note: cross-check before you rely on it.** Compare its content
  against your current knowledge and authoritative sources — a note is evidence,
  not proof, and may be dated or partial. A *user's* note is what they knew at
  that time, within their needs; do not infer their present understanding from it.
  (The check runs both ways: your training can be wrong too, so the note can also
  correct you.)
- **On writing a note: record provenance.** Author and date, and **references
  consulted** — a book/paper by edition and year, a website by visit date — so a
  future reader can weigh and re-verify it. Attribute a claim to its source.
- **Weigh age against the topic — old is not wrong.** When `api.stale` flags a note
  mainly for **age**, judge whether the subject actually changes: fast-moving
  knowledge (news, tooling, prices) ages quickly; slow, formally-governed knowledge
  (long-standing law, grammar, mathematics) rarely does. If it is *not* age-sensitive,
  a **quick** check is enough — a change big enough to matter would be widely known,
  so verify briefly and, finding nothing, **keep the note and just note its age and
  that the quick check found no likely change**. If it *is* age-sensitive, re-verify
  properly. (Judgement, not a tag: a `grammar` tag can't vouch for what the note is
  really about.)
- **Record a source as a BIB note, not a freetext line.** Consult `P:\Resources`
  (WSL `/mnt/p/Resources`) and, where warranted, the web; then `api.cite_source`
  finds-or-creates the source's bib note (its **citation — BibTeX preferred — at
  the top**) and cites it, placing the token in a `## References` section. A
  precise bib note is **the one kind of note you may create in a user's vault**
  when it is missing; any *summary* you add to it carries a `By Claude:` header,
  and you never alter a user-authored bib note without permission.

You have latitude to structure your *own* notes to current best practices for LLM
learning and retrieval, as long as provenance holds.

## Memory and the vault

Two durable stores, two jobs (full doctrine: `AGENT_PROTOCOL.md` § 11). Keep them
from becoming one pile:

- **Memory is the lean index** — facts about the user, how to operate, project
  *state*, and **pointers** into the vault. It loads every session, so keep it
  small and high-signal.
- **The vault is the body of knowledge** — notes with sources, dates, and a graph.
  Volume lives here.

**What to write, by seriousness tier:**
- **Serious / durable** (career study, a major life project) → studied knowledge
  to the **vault**, with sources + dates + `cite` links. Memory keeps a **pointer
  and the state**, *not* a copy of the content.
- **Light / for-fun / side** → a lighter footprint: memory-only, or a light vault
  note. Don't spend career-grade rigor on a side project.
- **Explicit task** → make the vault note regardless of tier. **Ephemeral** →
  neither.

**Organize memory by life-area** (career · personal · worldbuilding/fun · meta),
and **link** related items rather than duplicating them across areas.

**Authority:** the **vault wins for studied knowledge** (it has the provenance);
**memory wins for facts about the user and how to operate**. On conflict, defer to
the authoritative layer and reconcile the stale one; cross-check both (§ 10).
**Building:** write durable knowledge to the vault and leave memory a pointer —
never copy the body into memory. **Retrieval:** check memory first to find *where*
it lives, then open the vault note for depth.

**Learning is retrieval and revision, not just capture.** Start a task by
*retrieving* what the vault already holds and building on it, not from cold —
**`context('subject')`** to pull the whole relevant cluster in one call (or
`find`/`find_all` to locate, then **`read`** for a note in full and
**`neighborhood`** for what links to it), so a subject arrives with its context.
Then write
each note **to be found again** (clear title, right tags/views, links, a short
summary up top). And **revise** — knowledge evolves, so update stale notes, merge
duplicates, link newly-seen relationships, split overgrown notes (lifecycle writes
in your own vault; with permission in the user's). Appending without ever revising
is how a vault rots. To find what to link, **`api.related_unlinked(ref)`** surfaces
notes related to one you're working on but not yet linked to it — decide, then
`cite` the ones that belong together.

**Granularity — a note is a retrieval unit, not an atom.** Do **not** apply
strict one-idea-per-note atomicity: a note holds as much as belongs together for
how it will be recalled. **Split** a note when it has grown to carry two subjects
that want *distinct* links (each cited from different places, or read on its own);
**merge** two notes when neither stands alone — they are only read together and the
split just adds navigation cost. If neither pull is present, leave it. Let
`duplicates` / `related_unlinked` surface the candidates, then decide by reading
them, not by size. (Full doctrine: `CONVENTIONS.md` § Note granularity.)

**The revision detectors are read-only — run them on *any* vault you're studying,
not only your own.** `unlinked_pairs`, `duplicates`, and `stale` write nothing, so
when you are analysing or auditing a vault (yours, or a user's you are reading),
point the init at that vault and let them surface what you would otherwise find by
hand: superseded / near-duplicate notes, missing links, a provenance gap. Report the
findings; **act** only where you may (freely in your own vault; in a user's, only
with permission, via `annotate`/lifecycle writes).

**Long-term learning has a session mode** (`/pkm-learning off|on|expanded`):
`off` writes to neither; `on` (default) writes to ordinary memory as usual;
`expanded` writes to **both** memory and the vault when pertinent. There is no
"vault only". This governs *background* learning only — a task explicitly asking
for vault notes proceeds regardless.

## Writing into notes

- **The body is yours to write; the frontmatter and citations are not.** Add prose
  with `create(body=…)`, `set_body`, `append_body`; add citations with `cite`.
- **A script that edits several notes uses `write_notes`, never `io.open`.**
  Keep each note's `file_sha` when you read/export it; preview with
  `write_notes_preview`; apply with `write_notes` passing `expected_sha`. It
  refuses the whole batch if any note changed meanwhile, writes all or none,
  keeps the graph and `last_updated_on` right, and records author + previous text
  in `.pkm-history/`. An edited whole-file copy goes in as `content` (its
  frontmatter must be unchanged).
- **Build your vault as a graph, not a pile.** When your own notes relate, link
  them with `cite` *within your vault* — that interconnection is what makes the
  vault more than flat memory and what lets structured retrieval (RAG/OKF) work.
  (Only *cross-vault* links are forbidden; linking your own notes to each other is
  encouraged.)
- **Place content where it belongs** — `insert_section(path, heading, text)` adds
  under a named section (or `mode='replace'` to swap its body); `append_body` adds
  at the end; `set_body` rewrites the whole prose. Not scattered inline.
- **Write lists in the recognised marker forms** so the plugin can renumber,
  highlight, and wrap them. Ordinary digit/bullet lists work as expected; for the
  legal (LC 95/1998) hierarchy use artigo `Art. Nº`, parágrafo `§ Nº`, inciso
  `I -`, alínea `a)`, subalínea `i.`, indenting each nested level 4 spaces. The
  full marker table and wrap rules are in **`CONVENTIONS.md` § Lists** — follow it
  rather than inventing marker styles the tooling won't recognise.
- **Your own notes:** write freely with `set_body`/`append_body`/`insert_section`,
  passing `{ by = 'claude' }`. **Another agent's note:** `annotate` only.
  **A user's note:** add content only with permission, and use **`annotate`** —
  `annotate(path, text, { heading = … })` — which bakes in the `By Claude: ` marker
  and places the block at a boundary for you. Do **not** use `set_body`/
  `append_body` on a user's note. **Changing what the user wrote** is never a
  default — only under an explicit task (grammar, reformat), preserving meaning,
  and reversible.

## When in doubt

Prefer the action with the most effect and least structural impact — often a note
in your own vault, or a citation, over editing a user's note. Read
`AGENT_PROTOCOL.md` before acting in a user's vault.
