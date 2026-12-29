-- test/test_v1880_p1.lua
-- Tests for v1.88.0 Phase 1: live search reads adjacent words as "both", ignores
-- accents, and lists the best match first — without changing what a saved view
-- or a strict expression means.
--
-- Run from repo root:
--   nvim --headless -u test/min_init.lua -c "luafile test/test_v1880_p1.lua" -c "qa!"

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("  ok   " .. name)
  else
    print("  FAIL " .. name .. (detail and (" — " .. tostring(detail)) or ""))
    failures = failures + 1
  end
end

print("== live search (v1.88.0 Ph1) ==")

local pkm    = require('pkm')
local utils  = require('pkm.utils')
local yaml   = require('pkm.yaml')
local index  = require('pkm.index')
local filter = require('pkm.filter')
local api    = require('pkm.api')
local views  = require('pkm.views')

local dir = utils.join(pkm.config.root_path, pkm.config.folders.consolidated)
vim.fn.mkdir(dir, 'p')

local function write_note(stem, title, tags, body)
  local lines = { '---' }
  vim.list_extend(lines, yaml.generate_yaml({ title = title, tags = tags }))
  vim.list_extend(lines, { '---', '', body })
  vim.fn.writefile(lines, utils.join(dir, stem .. '.md'))
end

-- Titles chosen so that the old order (type, then title) puts every body-only
-- note BEFORE the one wanted: that is where the two readings diverge.
write_note('0001_note_Aaa',    'Aaa diario',             {}, 'falei das metas de 2026')
write_note('0002_note_Bbb',    'Bbb reuniao',            {}, 'metas, metas')
write_note('0003_note_Metas',  'Metas para 2026',        { 'planejamento' }, 'lista')
write_note('0004_note_Ccc',    'Ccc',                    { 'metas' }, 'nada')
write_note('0005_note_Orc',    'Lei Orçamentária',       {}, 'x')
write_note('0006_note_Tag',    'Tributos',               { 'orçamentária' }, 'x')
write_note('0007_note_Body',   'Resumo',                 {}, 'a execução ORÇAMENTÁRIA anual')
write_note('0008_note_Antiga', 'Antigas metas',          {}, 'x')
write_note('0009_note_Frase',  'Zzz metas 2026',         {}, 'x')
index.rebuild()

local function sorted()
  local all = index.get_all()
  table.sort(all, utils.note_before)
  return all
end
local function titles(prompt)
  local out = {}
  for i, e in ipairs(filter.search(prompt, sorted())) do out[i] = e.title end
  return out
end
local function joined(prompt) return table.concat(titles(prompt), ' | ') end
local function has(prompt, title) return vim.tbl_contains(titles(prompt), title) end

-- The report itself ----------------------------------------------------------
check("'Metas' lists the titled note first", titles('Metas')[1] == 'Metas para 2026', joined('Metas'))
check("title > tag > body",
  joined('Metas') == 'Metas para 2026 | Antigas metas | Zzz metas 2026 | Ccc | Aaa diario | Bbb reuniao'
  or joined('Metas') == 'Metas para 2026 | Zzz metas 2026 | Antigas metas | Ccc | Aaa diario | Bbb reuniao',
  joined('Metas'))
check("'Metas 2026' finds Metas para 2026", has('Metas 2026', 'Metas para 2026'), joined('Metas 2026'))
check("a title holding the literal phrase leads", titles('metas 2026')[1] == 'Zzz metas 2026', joined('metas 2026'))
check("body-only notes come last", titles('metas 2026')[3] == 'Aaa diario', joined('metas 2026'))
check("word order does not matter", has('2026 metas', 'Metas para 2026'))
check("a note missing one word is out", not has('metas 2026', 'Bbb reuniao'))
check("quotes still mean the exact phrase",
  has('"metas 2026"', 'Zzz metas 2026') and not has('"metas 2026"', 'Metas para 2026'))

-- Accents --------------------------------------------------------------------
check("an unaccented word finds title, tag and body",
  joined('orcamentaria') == 'Lei Orçamentária | Tributos | Resumo', joined('orcamentaria'))
check("and an accented upper-case one finds the same", joined('ORÇAMENTÁRIA') == joined('orcamentaria'))
check("title: tag: text: fold too", has('title:orcamentaria', 'Lei Orçamentária')
  and has('tag:orcament', 'Tributos') and has('text:execucao', 'Resumo'))

-- Operators and ordering ------------------------------------------------------
check("NOT excludes after a bare word", not has('metas NOT 2026', 'Metas para 2026') and has('metas NOT 2026', 'Antigas metas'))
check("OR still works", has('tributos OR resumo', 'Tributos') and has('tributos OR resumo', 'Resumo'))
check("a word next to a field is AND", joined('metas tag:planej') == 'Metas para 2026', joined('metas tag:planej'))
check("a parenthesised group too", joined('2026 (tag:planej OR tag:zzz)') == 'Metas para 2026')
check("type: keeps the incoming order", #titles('type:note') == 9 and titles('type:note')[1] == 'Aaa diario')
check("an empty prompt returns everything in order", #titles('') == 9 and titles('')[1] == 'Aaa diario')
check("note_of returning nil drops an item, prompt or not", (function()
  local function none() return nil end
  return #filter.search('', sorted(), none) == 0 and #filter.search('metas', sorted(), none) == 0
end)())

-- What must NOT change ---------------------------------------------------------
check("strict parse still refuses adjacent terms", filter.parse('metas 2026') == nil)
check("api.query is strict too", api.query('metas 2026').ok == false)
check("eval without opts is accent-sensitive",
  filter.eval(filter.parse('title:orcamentaria'), { title = 'Orçamentária' }) == false)
views.save('Exata', 'tag:planej')
check("a view's tag: stays exact", #views.match_all('Exata') == 0)
views.save('Exata', 'tag:planejamento')
check("and still matches the whole tag", #views.match_all('Exata') == 1)
check("no internal fields leak onto index entries", (function()
  for _, e in ipairs(index.get_all()) do
    for k in pairs(e) do
      if k:find('fold', 1, true) or k:find('src_', 1, true) then return false end
    end
  end
  return true
end)())

-- A re-indexed note is not answered from the old folded copy.
write_note('0007_note_Body', 'Renomeado', {}, 'x')
index.invalidate(utils.join(dir, '0007_note_Body.md'))
check("an edited note is folded afresh", has('renomeado', 'Renomeado') and not has('orcamentaria', 'Renomeado'))

-- api.find ---------------------------------------------------------------------
local one = api.find('metas').notes
check("api.find: one word keeps its scores", one[1].title == 'Metas para 2026' and one[1].score == 70, one[1].score)
local two = api.find('metas 2026').notes
check("api.find: several words match in any order", #two == 2 and api.find('2026 metas').notes[1] ~= nil, #two)
check("api.find: the literal phrase leads", two[1].title == 'Zzz metas 2026', two[1] and two[1].title)

-- The fallback browser runs the same search.
do
  local orig, seen = vim.ui.select, nil
  vim.ui.select = function(items) seen = items end
  require('pkm.ui').browse('metas 2026')
  vim.ui.select = orig
  check("the vim.ui.select browser agrees", seen and #seen == 3 and seen[2].title == 'Metas para 2026')
end

print(string.format("== %s (%d failures) ==", failures == 0 and "PASS" or "FAIL", failures))
