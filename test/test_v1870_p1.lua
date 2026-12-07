-- test/test_v1870_p1.lua
-- v1.87.0 — two agents in one vault. The ferramentas-concursos consumer runs
-- Claude and Gemini over the same vault; each keeps its own notes, reads and
-- cites the other's, may add a SIGNED comment to them, and never rewrites,
-- deletes, merges, renames or retypes them. The other agent's client runs no
-- hooks, so the rule lives in pkm.api:
--   1. creation stamps `by-<agent>` (not always `by-claude`), in both paths;
--      authorship tags of any agent are non-topical;
--   2. every rewrite/destroy writer on a `By<X>_` note needs `by` = X;
--   3. annotate requires `by` and signs with it; append_body refuses another
--      agent's note and points at annotate; cite passes;
--   4. cite_source needs `by` only to CREATE a bib note;
--   5. `model:` provenance on create survives a later write and the audit.
--
-- Each guard check names the wrong reading it excludes: the refused call must
-- leave the file byte-identical (sha), and the same call with the author's
-- `by` must pass — so a guard that refuses everything fails here too.
--
-- Run from repo root:
--   nvim --headless -u test/min_init.lua -c "luafile test/test_v1870_p1.lua" -c "qa!"

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("  ok   " .. name)
  else
    print("  FAIL " .. name .. (detail and (" — " .. tostring(detail)) or ""))
    failures = failures + 1
  end
end

local function has(list, x)
  for _, v in ipairs(list or {}) do if v == x then return true end end
  return false
end
local function body(path) return table.concat(vim.fn.readfile(path), '\n') end

local pkm = require('pkm')
local root = vim.fn.tempname() .. '/Note-Vault/00 - Test'
vim.fn.mkdir(root .. '/03-Consolidated', 'p')
pkm.setup({ root_path = root })

local api   = require('pkm.api')
local notes = require('pkm.notes')
local sha   = api.file_sha

-- =============================================================================
print("== 1. authorship tag per agent ==")
-- =============================================================================
local C1 = api.create('note', { title = 'Claude One', by = 'claude', body = '## Notes\n\nclaude one body',
  tags = { 'topic' } })
local C2 = api.create('note', { title = 'Claude Two', by = 'claude', body = 'claude two body' })
local G1 = api.create('note', { title = 'Gemini One', by = 'gemini', body = 'gemini one body',
  model = 'gemini-2.5-pro' })
local G2 = api.create('note', { title = 'Gemini Two', by = 'gemini', body = 'gemini two body' })
local U  = api.create('note', { title = 'User Note', body = 'what the user wrote' })
check("setup", C1.ok and C2.ok and G1.ok and G2.ok and U.ok)

check("a gemini note carries by-gemini and NOT by-claude",
  has(G1.tags, 'by-gemini') and not has(G1.tags, 'by-claude'), vim.inspect(G1.tags))
check("…and the ByGemini_ marker + author Gemini",
  G1.filename:find('_ByGemini_', 1, true) ~= nil and G1.author == 'Gemini', G1.filename)
check("a claude note still carries by-claude", has(C1.tags, 'by-claude'), vim.inspect(C1.tags))
check("authored_by reads the agent", api.authored_by(G1.path) == 'Gemini'
  and api.authored_by(C1.path) == 'Claude' and api.authored_by(U.path) == nil)

local q = api.query('tag:by-gemini')
local qpaths = {}
for _, e in ipairs(q.matches or {}) do qpaths[#qpaths + 1] = vim.fs.normalize(e.path) end
check("query('tag:by-gemini') lists exactly the gemini notes",
  q.ok and #qpaths == 2 and has(qpaths, vim.fs.normalize(G1.path)) and has(qpaths, vim.fs.normalize(G2.path)),
  vim.inspect(qpaths))

-- The interactive path (create_new_note) stamps the same per-agent tag.
local ipath = notes.create_new_note('note', { title = 'Interactive Gemini', by = 'gemini' })
local ientry = ipath and api.get(ipath)
check("create_new_note(by='gemini') stamps by-gemini too",
  ientry and has(ientry.tags, 'by-gemini') and not has(ientry.tags, 'by-claude'),
  ientry and vim.inspect(ientry.tags))
if ipath then vim.cmd('silent! bwipeout! ' .. vim.fn.fnameescape(ipath)) end

-- A `by` that would make an unreadable marker (ByGemini-2_ reads as no author,
-- silently unguarding the note) is refused at creation.
local bad = api.create('note', { title = 'Bad Agent', by = 'gemini-2' })
check("by with a non-letter is refused at create", bad.ok == false
  and tostring(bad.error):find('one word of letters', 1, true) ~= nil, vim.inspect(bad))

check("is_authorship_tag: by-<letters> only",
  notes.is_authorship_tag('by-gemini') and notes.is_authorship_tag('by-claude')
  and not notes.is_authorship_tag('by') and not notes.is_authorship_tag('bypass')
  and not notes.is_authorship_tag('by-2'))

-- =============================================================================
print("\n== 5. model provenance ==")
-- =============================================================================
local function fm(path) return require('pkm.yaml').parse_frontmatter(vim.fn.readfile(path)) end
check("model: written to the frontmatter", fm(G1.path).model == 'gemini-2.5-pro', vim.inspect(fm(G1.path).model))
local gw = api.set_body(G1.path, 'gemini one, rewritten by gemini', { by = 'gemini' })
check("the author's checked write passes (frontmatter re-saved)", gw.ok, vim.inspect(gw))
check("…and model: survives the frontmatter re-save", fm(G1.path).model == 'gemini-2.5-pro',
  vim.inspect(fm(G1.path).model))
local audit = api.audit()
local g1_findings = {}
for _, f in ipairs(audit) do
  if vim.fs.normalize(f.path or '') == vim.fs.normalize(G1.path) then g1_findings[#g1_findings + 1] = f end
end
check("the audit (check) has nothing to say about a note with model:", #g1_findings == 0, vim.inspect(g1_findings))
check("no model given → no model field", fm(C1.path).model == nil)

-- =============================================================================
print("\n== 2. own author only — refusals leave the file untouched ==")
-- =============================================================================
-- `refused(res, before)`: ok=false, and the note's bytes did not move.
local function refused(res, path, before)
  return res.ok == false and sha(path) == before
end

local s = sha(C1.path)
local r = api.set_body(C1.path, 'gemini was here', { by = 'gemini' })
check("set_body by gemini on a Claude note → refused", refused(r, C1.path, s), vim.inspect(r))
check("…the error names the note's author and the caller",
  tostring(r.error):find("agent 'claude'", 1, true) ~= nil
  and tostring(r.error):find("by 'gemini'", 1, true) ~= nil, tostring(r.error))
r = api.set_body(C1.path, 'no author given')
check("set_body with no by (plain) on a Claude note → refused", refused(r, C1.path, s), vim.inspect(r))
check("…and says to pass by", tostring(r.error):find("with no by", 1, true) ~= nil, tostring(r.error))
r = api.set_body(C1.path, '## Notes\n\nclaude one, by claude', { by = 'claude' })
check("set_body by claude on its own note → ok", r.ok and body(C1.path):find('by claude', 1, true) ~= nil,
  vim.inspect(r))
r = api.set_body(C1.path, '## Notes\n\nclaude one, by CLAUDE', { by = 'CLAUDE' })
check("the by comparison ignores case", r.ok, vim.inspect(r))

s = sha(C1.path)
r = api.append_body(C1.path, 'gemini tail', { by = 'gemini' })
check("append_body by gemini on a Claude note → refused", refused(r, C1.path, s), vim.inspect(r))
check("…pointing at annotate", tostring(r.error):find('annotate', 1, true) ~= nil, tostring(r.error))
r = api.append_body(C1.path, 'anonymous tail')
check("append_body with no by → refused", refused(r, C1.path, s), vim.inspect(r))
r = api.append_body(C1.path, 'claude tail', { by = 'claude' })
check("append_body by claude → ok", r.ok, vim.inspect(r))

s = sha(C1.path)
r = api.insert_section(C1.path, 'Notes', 'gemini replace', { mode = 'replace', by = 'gemini' })
check("insert_section replace by gemini → refused", refused(r, C1.path, s), vim.inspect(r))
r = api.insert_section(C1.path, 'Notes', 'gemini append', { by = 'gemini' })
check("insert_section append by gemini → refused (unsigned add)", refused(r, C1.path, s), vim.inspect(r))
r = api.insert_section(C1.path, 'Notes', 'claude section line', { by = 'claude' })
check("insert_section by claude → ok", r.ok, vim.inspect(r))

-- write_notes: all or nothing, the human note in the batch stays untouched too.
local su, sc = sha(U.path), sha(C2.path)
r = api.write_notes({ { path = U.path, body = 'user, batch' }, { path = C2.path, body = 'c2, batch' } },
  { by = 'gemini' })
check("write_notes by gemini with a Claude note → whole batch refused",
  r.ok == false and sha(U.path) == su and sha(C2.path) == sc and r.written == 0, vim.inspect(r.error))
r = api.write_notes_preview({ { path = C2.path, body = 'c2, preview' } })
check("write_notes_preview without by reports the same refusal", r.ok == false, vim.inspect(r))
r = api.write_notes_preview({ { path = C2.path, body = 'c2, preview' } }, { by = 'claude' })
check("write_notes_preview with the author's by → ok", r.ok and r.dry_run, vim.inspect(r))
r = api.write_notes({ { path = U.path, body = 'user, batch' }, { path = C2.path, body = 'c2, batch' } },
  { by = 'claude' })
check("write_notes by claude → ok", r.ok and r.written == 2, vim.inspect(r))

-- A human note keeps today's rule: no by needed.
r = api.set_body(U.path, 'user note, plain write')
check("set_body on a human note needs no by", r.ok, vim.inspect(r))

-- Lifecycle ops.
s = sha(C1.path)
for _, case in ipairs({
  { 'rename',          function(by) return api.rename(C1.path, 'Gemini Renamed', { by = by }) end },
  { 'set_title',       function(by) return api.set_title(C1.path, 'Gemini Title', { by = by }) end },
  { 'set_source_meta', function(by) return api.set_source_meta(C1.path, { author = 'X', by = by }) end },
  { 'changetype',      function(by) return api.changetype(C1.path, 'agg', { by = by }) end },
  { 'transpose',       function(by) return api.transpose(C1.path, 'journal', { by = by }) end },
  { 'uncite (source)', function(by) return api.uncite(C1.path, C2.path, { by = by }) end },
  { 'tag remove',      function(by) return api.tag({ C1.path }, { remove = { 'topic' } }, { by = by }) end },
  { 'tag rename',      function(by) return api.tag_note(C1.path, { rename = { { from = 'topic', to = 't2' } } }, { by = by }) end },
}) do
  local rg = case[2]('gemini')
  local rn = case[2](nil)
  check(case[1] .. " by gemini / with no by on a Claude note → refused, file untouched",
    refused(rg, C1.path, s) and refused(rn, C1.path, s) and vim.fn.filereadable(C1.path) == 1,
    vim.inspect({ rg.error, rn.error }))
end

-- Tag batch: a human note in the batch is not stripped either.
local su2 = sha(U.path)
api.tag({ U.path }, { add = { 'topic' } })
su2 = sha(U.path)
r = api.tag({ U.path, C1.path }, { remove = { 'topic' } }, { by = 'gemini' })
check("tag remove batch with a Claude note → whole batch refused", r.ok == false and sha(U.path) == su2,
  vim.inspect(r))

-- Adding a tag and citing stay open to the other agent.
r = api.tag({ C1.path }, { add = { 'seen-by-gemini' } })
check("tag add on a Claude note passes (no by needed)", r.ok and has(api.get(C1.path).tags, 'seen-by-gemini'),
  vim.inspect(r))
r = api.cite(G2.path, C1.path)
check("cite from a gemini note to a Claude note passes", r.ok, vim.inspect(r))

-- View membership removal strips a tag.
api.save_view('Topic', 'tag:topic')
s = sha(C1.path)
r = api.set_membership(C1.path, 'Topic', 'remove', { by = 'gemini' })
check("set_membership remove by gemini → refused", refused(r, C1.path, s), vim.inspect(r))

-- delete / merge.
s = sha(C2.path)
r = api.delete(C2.path, { by = 'gemini' })
check("delete by gemini on a Claude note → refused, still there", refused(r, C2.path, s), vim.inspect(r))
r = api.delete(C2.path)
check("delete with no by → refused", refused(r, C2.path, s), vim.inspect(r))
local sg2 = sha(G2.path)
r = api.merge(C1.path, C2.path, { by = 'gemini' })
check("merge of two Claude notes by gemini → refused", r.ok == false and sha(C2.path) == s, vim.inspect(r))
-- Diverging input: the survivor IS gemini's own, only the absorbed one is not.
r = api.merge(G2.path, C2.path, { by = 'gemini' })
check("merge absorbing a Claude note into a gemini note → refused",
  r.ok == false and sha(C2.path) == s and sha(G2.path) == sg2, vim.inspect(r))
r = api.merge(C2.path, G2.path, { by = 'gemini' })
check("merge of a gemini note INTO a Claude note → refused",
  r.ok == false and sha(C2.path) == s and sha(G2.path) == sg2, vim.inspect(r))

-- The author's own lifecycle still works; merge drops every by-* tag in the union.
local G3 = api.create('note', { title = 'Gemini Three', by = 'gemini', body = 'gemini three body',
  tags = { 'by-gpt', 'subject' } })
r = api.merge(G2.path, G3.path, { by = 'gemini' })
local g2tags = (api.get(G2.path) or {}).tags or {}
check("merge of two gemini notes by gemini → ok", r.ok, vim.inspect(r))
check("…unions the topical tag, not the foreign authorship tag",
  has(g2tags, 'subject') and not has(g2tags, 'by-gpt'), vim.inspect(g2tags))
r = api.delete(C2.path, { by = 'claude' })
check("delete by claude on its own note → ok", r.ok and r.author == 'Claude', vim.inspect(r))
r = api.delete(U.path, { by = 'claude' })
check("a human note still refuses agent deletion", r.ok == false, vim.inspect(r))

-- =============================================================================
print("\n== 3. annotate requires by and signs with it ==")
-- =============================================================================
s = sha(C1.path)
r = api.annotate(C1.path, 'a remark with no signer')
check("annotate without by → refused, file untouched", refused(r, C1.path, s), vim.inspect(r))
check("…and the error asks for by", tostring(r.error):find('by', 1, true) ~= nil, tostring(r.error))
r = api.annotate(C1.path, 'gemini remark on a Claude note', { by = 'gemini' })
check("annotate by gemini on a Claude note → ok, signed By Gemini",
  r.ok and body(C1.path):find('By Gemini: gemini remark on a Claude note', 1, true) ~= nil, vim.inspect(r))
check("…and nothing signs it By Claude", body(C1.path):find('By Claude: gemini remark', 1, true) == nil)

-- =============================================================================
print("\n== 4. cite_source needs by only to create ==")
-- =============================================================================
local before_bibs = #(api.query('type:bib').matches or {})
r = api.cite_source(G1.path, { title = 'A Brand New Book' })
check("cite_source with no by, nothing to find → refused, no bib created",
  r.ok == false and #(api.query('type:bib').matches or {}) == before_bibs, vim.inspect(r))
r = api.cite_source(G1.path, { title = 'A Brand New Book', by = 'gemini' })
check("cite_source by gemini creates a ByGemini bib with by-gemini",
  r.ok and r.bib.created and api.authored_by(r.bib.path) == 'Gemini'
  and has((api.get(r.bib.path) or {}).tags, 'by-gemini'), vim.inspect(r))
r = api.cite_source(C1.path, { title = 'A Brand New Book' })
check("finding an existing bib needs no by", r.ok and r.bib.created == false, vim.inspect(r))

-- =============================================================================
print("\n== 1b. any by-* tag is non-topical in relatedness ==")
-- =============================================================================
-- Two gemini notes that share ONLY the by-gemini tag (no title term, no edge).
-- Before v1.87.0 only by-claude was skipped, so by-gemini alone scored 2.
local Ga = api.create('note', { title = 'Alpha Zebra', by = 'gemini', body = 'a' })
local Gb = api.create('note', { title = 'Omega Walrus', by = 'gemini', body = 'b' })
local rel = api.related_unlinked(Ga.path, { graph = false })
local listed = false
for _, c in ipairs(rel.candidates or {}) do
  if vim.fs.normalize(c.path) == vim.fs.normalize(Gb.path) then listed = true end
end
check("related_unlinked does not relate notes by by-gemini alone", rel.ok and not listed,
  vim.inspect(rel.candidates))

-- =============================================================================

print(string.format("== %s (%d failure%s) ==",
  failures == 0 and "PASS" or "FAIL", failures, failures == 1 and "" or "s"))
