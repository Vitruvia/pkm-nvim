-- test/test_v1880_p2.lua
-- Tests for v1.88.0 Phase 2: Delete in the `<C-a>` menu, and panels that cannot
-- be split.
--
-- Run from repo root:
--   nvim --headless -u test/min_init.lua -c "luafile test/test_v1880_p2.lua" -c "qa!"

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("  ok   " .. name)
  else
    print("  FAIL " .. name .. (detail and (" — " .. tostring(detail)) or ""))
    failures = failures + 1
  end
end

local pkm     = require('pkm')
local utils   = require('pkm.utils')
local yaml    = require('pkm.yaml')
local index   = require('pkm.index')
local actions = require('pkm.actions')
local trash   = require('pkm.trash')
local views   = require('pkm.views')
local ui      = require('pkm.ui')
local api     = require('pkm.api')

local dir = utils.join(pkm.config.root_path, pkm.config.folders.consolidated)
vim.fn.mkdir(dir, 'p')

local function write_note(stem, extra)
  local fm = vim.tbl_extend('force', { title = 'T ' .. stem, tags = { 'x' } }, extra or {})
  local lines = { '---' }
  vim.list_extend(lines, yaml.generate_yaml(fm))
  vim.list_extend(lines, { '---', '', 'Body of ' .. stem })
  local path = utils.join(dir, stem .. '.md')
  vim.fn.writefile(lines, path)
  index.invalidate(path)
  return path
end
local function exists(p) return vim.fn.filereadable(p) == 1 end
local function raw(p) return table.concat(vim.fn.readfile(p, 'b'), '\n') end
local function settle() vim.wait(40) end

local orig_confirm, dialog = vim.fn.confirm, nil
local function answer(n)
  dialog = nil
  vim.fn.confirm = function(msg, choices, default)
    dialog = { msg = msg, choices = choices, default = default }
    return n
  end
end

print("== delete targets (v1.88.0 Ph2) ==")
check("marked notes are the targets",
  #actions.delete_targets({ 'a', 'b' }, { marked = true, current = 'c' }) == 2)
local cur = actions.delete_targets({ 'a', 'b' }, { current = 'c' })
check("unmarked: only the one under the cursor", #cur == 1 and cur[1] == 'c')
check("neither: nothing, never the list", #actions.delete_targets({ 'a', 'b' }, {}) == 0)
check("a mark hidden by the filter is not a listed mark",
  views.has_listed_mark({ z = true }, { 'a', 'b' }) == false
  and #views.marked_in_order({ z = true }, { 'a', 'b' }) == 2)
check("a listed one is", views.has_listed_mark({ b = true }, { 'a', 'b' }))

print("== the menu ==")
do
  local a, b = write_note('0001_note_A'), write_note('0002_note_B')
  local before, back = raw(b), 0
  local orig, labels = vim.ui.select, {}
  vim.ui.select = function(rows, opts, cb)
    for i, r in ipairs(rows) do labels[i] = opts.format_item(r) end
    cb(rows[#rows], #rows)
  end
  answer(2)
  actions.run({ a, b }, { current = b, on_back = function() back = back + 1 end })
  settle()
  check("Delete is the last row, and says it goes to the trash",
    labels[#labels] == 'Delete (move to trash)', labels[#labels])
  check("the dialog names one note, not the list",
    dialog and dialog.msg:find('Move to trash 1 note?', 1, true)
    and dialog.msg:find('T 0002_note_B', 1, true) and not dialog.msg:find('0001', 1, true),
    dialog and dialog.msg)
  check("Cancel is the default", dialog and dialog.default == 2)
  check("cancelling changes nothing and goes back",
    exists(a) and exists(b) and raw(b) == before and #trash.list() == 0 and back == 1, back)

  answer(1)
  actions.run({ a, b }, { current = b, on_back = function() back = back + 1 end })
  settle()
  check("approving trashes that note only", exists(a) and not exists(b) and #trash.list() == 1)
  check("the index forgets it and the list reopens", index.get(b) == nil and back == 2)
  check("restore brings it back identical",
    trash.restore_note(trash.list()[1]) and exists(b) and raw(b) == before)

  answer(1)
  actions.run({ a, b }, { on_back = function() back = back + 1 end })
  settle()
  check("no mark and no cursor note: refused without a dialog",
    dialog == nil and exists(a) and exists(b) and back == 3)
  vim.ui.select = orig
end

print("== buffers ==")
do
  local a, b = write_note('0010_note_A'), write_note('0011_note_B')
  vim.cmd('edit ' .. vim.fn.fnameescape(a))
  local buf, wins = vim.api.nvim_get_current_buf(), #vim.api.nvim_list_wins()
  vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'unsaved' })

  answer(1)
  local orig = trash.trash_note
  trash.trash_note = function() return false end
  local n = pkm.delete_notes({ a })
  trash.trash_note = orig
  check("the dialog warns about unsaved changes",
    dialog.msg:find('[unsaved changes]', 1, true) and dialog.msg:find('LOST', 1, true))
  check("a failed trash keeps the file, the buffer and its text",
    n == 0 and exists(a) and vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified)

  check("deleting several closes the buffer, not the window",
    pkm.delete_notes({ a, b }) == 2 and not exists(a) and not exists(b)
    and not vim.bo[buf].buflisted and #vim.api.nvim_list_wins() == wins)

  local many = {}
  for i = 1, 13 do many[i] = write_note(string.format('00%d_note_M', 20 + i)) end
  answer(2)
  pkm.delete_notes(many)
  check("a long list is summarised, with its true count",
    dialog.msg:find('13 notes', 1, true) and dialog.msg:find('and 3 more', 1, true))
end

print("== permanent deletion ==")
do
  local target = write_note('0050_note_Target')
  local source = write_note('0051_note_Source')
  require('pkm.citations').cite(source, target)
  check("fixture: the target knows it is cited", raw(target):find('0051', 1, true) ~= nil)
  local count = #trash.list()
  pkm.config.trash.enabled = false
  answer(1)
  pkm.delete_notes({ source })
  check("the menu says PERMANENTLY", actions.label_of(actions.get('delete')) == 'Delete PERMANENTLY')
  pkm.config.trash.enabled = true
  check("and so does the dialog", dialog.msg:find('PERMANENTLY', 1, true) and dialog.msg:find('cannot be undone', 1, true))
  check("the file is gone, not trashed", not exists(source) and #trash.list() == count)
  check("its backlink is stripped from the note it cited", raw(target):find('0051', 1, true) == nil)
end

print("== :PKMNote delete, unchanged ==")
do
  local a = write_note('0060_note_A')
  vim.cmd('edit ' .. vim.fn.fnameescape(a))
  local orig = vim.fn.input
  vim.fn.input = function() return 'no' end
  pkm.delete_note_safely()
  check("anything but yes cancels", exists(a))
  vim.fn.input = function() return 'yes' end
  pkm.delete_note_safely()
  vim.fn.input = orig
  check("yes trashes it", not exists(a) and index.get(a) == nil)
end

print("== the API side ==")
do
  local a = write_note('0070_note_A')
  answer(1)
  local ok, err = api.run_action('delete', { a }, { marked = true })
  check("run_action refuses delete and points to api.delete",
    ok == false and err:find('api.delete', 1, true) and dialog == nil and exists(a))
  local row
  for _, r in ipairs(api.actions()) do if r.id == 'delete' then row = r end end
  check("actions() marks it interactive, label as text",
    row and row.interactive == true and type(row.label) == 'string'
    and pcall(vim.json.encode, api.actions()))
end
vim.fn.confirm = orig_confirm

print("== panels cannot be split ==")
do
  vim.o.columns, vim.o.lines = 160, 50
  local note = write_note('0080_note_Doc')
  vim.cmd('silent! only')
  vim.cmd('edit ' .. vim.fn.fnameescape(note))

  local function panel_win(ft)
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == ft then return w end
    end
  end
  local SPLITS = { 'split', 'vsplit', 'wincmd s', 'wincmd v', 'tab split', 'normal \19' }

  local function guard(label, ft)
    settle()
    local w = panel_win(ft)
    check(label .. " is open", w ~= nil)
    if not w then return end
    for _, cmd in ipairs(SPLITS) do
      vim.api.nvim_set_current_win(w)
      local wins = #vim.api.nvim_list_wins()
      local wd, ht = vim.api.nvim_win_get_width(w), vim.api.nvim_win_get_height(w)
      vim.cmd(cmd)
      settle()
      check(string.format("%s: %s is undone", label, cmd == 'normal \19' and '<C-s>' or cmd),
        #vim.api.nvim_list_wins() == wins and vim.api.nvim_get_current_win() == w
        and vim.api.nvim_win_get_width(w) == wd and vim.api.nvim_win_get_height(w) == ht
        and vim.wo[w].winfixbuf,
        string.format('wins %d→%d  %dx%d→%dx%d', wins, #vim.api.nvim_list_wins(), wd, ht,
          vim.api.nvim_win_get_width(w), vim.api.nvim_win_get_height(w)))
    end
  end

  views.open_sidebar()
  guard('views sidebar', 'pkm-sidebar')
  views.set_sidebar_provider('nav')
  guard('heading list', 'pkm-sidebar')
  ui.toggle_bufpanel()
  guard('buffer panel', 'pkm-bufpanel')

  -- What must still work: a different file in a split made from a panel, and
  -- ordinary splits of a note.
  local w, wins = panel_win('pkm-sidebar'), #vim.api.nvim_list_wins()
  vim.api.nvim_set_current_win(w)
  vim.cmd('rightbelow vsplit ' .. vim.fn.fnameescape(note))
  settle()
  check("a note opened in a split from a panel stays", #vim.api.nvim_list_wins() == wins + 1)
  vim.cmd('vsplit')
  settle()
  check("splitting a note window still works", #vim.api.nvim_list_wins() == wins + 2)
end

-- Telescope is not in this suite, so its row order is guarded at the source: a
-- pass-through sorter scoring 0 lets Telescope reorder rows by ordinal length.
do
  local offenders = {}
  for _, f in ipairs(vim.fn.globpath(vim.fn.getcwd() .. '/lua/pkm', '**/*.lua', false, true)) do
    local src = table.concat(vim.fn.readfile(f), '\n')
    if src:find('scoring_function%s*=%s*function%([^)]*%)%s*return 0%s+end') then
      offenders[#offenders + 1] = vim.fs.basename(f)
    end
  end
  check("no picker uses a pass-through sorter that scores 0", #offenders == 0,
    table.concat(offenders, ', '))
end

print(string.format("== %s (%d failures) ==", failures == 0 and "PASS" or "FAIL", failures))
