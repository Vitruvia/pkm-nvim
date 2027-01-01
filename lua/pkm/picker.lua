-- =============================================================================
-- pkm.picker — Note selection and confirmation front-ends
-- =============================================================================
-- Dependencies : pkm.utils, pkm.yaml (lazy), pkm.index (lazy), telescope (optional)
-- Consumed by  : pkm.export (results picker), pkm.tags (tag picker, batch flow)
--
-- Two front-ends, one gesture. Every operation that acts on a *set* of notes
-- goes through select(): filter first, then mark with <Tab>, then confirm.
-- Whether Telescope is installed changes nothing about that gesture — this
-- module is the only place that knows which of the two is in play.
--
-- Selection rule, shared by both front-ends: <CR> with nothing marked confirms
-- **everything currently listed**, which is what the title counts. Marking with
-- <Tab> narrows the confirmation to the marks. Typing in the Telescope prompt
-- filters by exact substring (never fuzzy) and therefore also narrows what an
-- unmarked <CR> confirms.
--
-- That one gesture is why a batch preview is not a screen of its own: the
-- "before → after" list is just select() with a different row renderer
-- (opts.display), so marking never flips meaning between screens.
--
-- No function here writes anything: they collect an answer and hand it to a
-- callback. What the caller does with it — copy, retag, delete — is the
-- caller's business.
--
-- Public API:
--   select(paths, opts, on_confirm)   → note picker; on_confirm(string[] paths)
--   select_tag(rows, opts, on_choice) → tag picker with counts, optionally
--                                       creating what is typed; on_choice(tag)
--   choose(rows, opts, on_choice)     → one of N, in the order the caller
--                                       ranked them; on_choice(row, index)
--   select_live(opts, on_confirm)     → the prompt *is* the operation: rows are
--                                       recomputed from what is typed
--   confirm(opts)                     → scrollable list + <CR>/q; no selection
-- =============================================================================

local M = {}

local utils = require('pkm.utils')

-- =============================================================================
-- SECTION: Row rendering
-- =============================================================================

--- Display string for one note row: "<filename>  [tag1, tag2]".
--- Tags are shown with the spelling stored in the file, not the index's
--- normalised copy, so the row matches what the note actually says.
---@param path string
---@return string
local function build_display(path)
  local name  = vim.fn.fnamemodify(path, ':t')
  local lines = utils.read_lines(path)
  local fm    = lines and require('pkm.yaml').parse_frontmatter(lines) or nil

  local tags = {}
  if fm and type(fm.tags) == 'table' then
    for _, t in ipairs(fm.tags) do
      if type(t) == 'string' then tags[#tags + 1] = t end
    end
  end

  return name .. (#tags > 0 and ('  [' .. table.concat(tags, ', ') .. ']') or '')
end

--- Compose the title both front-ends show.
---@param title string   Caller's label, e.g. 'PKMExport'
---@param count integer
---@param hint  string   What <CR> does, e.g. 'export listed'
---@return string
local function title_line(title, count, hint)
  return string.format('%s:  %d note%s  ·  <Tab> mark subset  ·  <CR> %s',
    title, count, count == 1 and '' or 's', hint)
end

--- Right-pad to a display width, counting columns rather than bytes so that
--- accented tags ("língua-portuguesa") line up with plain ASCII ones.
---@param text  string
---@param width integer
---@return string
local function pad_to(text, width)
  return text .. string.rep(' ', math.max(width - vim.fn.strdisplaywidth(text), 0))
end

--- Preview body for one tag: the notes carrying it, title first.
--- Read from the index, so it costs nothing beyond what is already in memory.
---@param row table  { tag, count, paths }
---@return string[]
local function tag_preview_lines(row)
  local index = require('pkm.index')

  if row.is_new then
    return { '# ' .. row.tag, '', 'New tag — no note carries it yet.' }
  end

  local lines = {
    '# ' .. row.tag,
    '',
    string.format('%d note%s', row.count, row.count == 1 and '' or 's'),
    '',
  }
  if row.note then table.insert(lines, 3, row.note) end

  for _, path in ipairs(row.paths) do
    local entry = index.get(path)
    lines[#lines + 1] = string.format('%s %s',
      utils.type_prefix(entry and entry.note_type or nil),
      (entry and entry.title ~= '' and entry.title) or vim.fn.fnamemodify(path, ':t:r'))
    lines[#lines + 1] = '      ' .. vim.fn.fnamemodify(path, ':t')
  end

  return lines
end

-- =============================================================================
-- SECTION: Telescope front-end
-- =============================================================================

---@param paths      string[]
---@param opts       table     { title, hint, display, on_cancel? }
---@param on_confirm function(paths: string[])
local function telescope_select(paths, opts, on_confirm)
  local pickers      = require('telescope.pickers')
  local finders      = require('telescope.finders')
  local actions      = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local previewers   = require('telescope.previewers')
  local sorters      = require('telescope.sorters')

  -- Built once; the dynamic finder filters this table on every keystroke.
  local entries = {}
  for _, path in ipairs(paths) do
    local display = opts.display(path)
    entries[#entries + 1] = {
      value   = path,
      display = display,
      ordinal = display,
      path    = path,   -- required by the vim_buffer_cat previewer
    }
  end

  --- Entries the prompt currently leaves visible. Shared by the finder and the
  --- confirm action, so "everything listed" cannot drift from what is on screen.
  ---@param prompt string|nil
  ---@return table[]
  local function visible_entries(prompt)
    if not prompt or prompt == '' then return entries end
    local needle   = prompt:lower()
    local filtered = {}
    for _, e in ipairs(entries) do
      if e.ordinal:lower():find(needle, 1, true) then filtered[#filtered + 1] = e end
    end
    return filtered
  end

  pickers.new({}, {
    prompt_title = title_line(opts.title, #entries, opts.hint)
      .. '  ·  type for exact filter',

    finder = finders.new_dynamic({
      fn          = visible_entries,
      entry_maker = function(e) return e end,
    }),

    -- Pass-through sorter, so Telescope cannot reintroduce a fuzzy pass on top of
    -- the exact substring filter above. It must score 1, as sorters.empty does:
    -- below 1 Telescope breaks ties by ordinal length and shuffles the rows. The
    -- same holds for every picker in this file.
    sorter = sorters.empty(),

    previewer = previewers.vim_buffer_cat.new({}),

    attach_mappings = function(prompt_bufnr, map)
      local sel_next = actions.toggle_selection + actions.move_selection_next
      local sel_prev = actions.toggle_selection + actions.move_selection_previous
      map('i', '<Tab>',   sel_next)
      map('n', '<Tab>',   sel_next)
      map('i', '<S-Tab>', sel_prev)
      map('n', '<S-Tab>', sel_prev)

      actions.select_default:replace(function()
        local picker     = action_state.get_current_picker(prompt_bufnr)
        local selections = picker:get_multi_selection()
        if #selections == 0 then
          selections = visible_entries(action_state.get_current_line())
        end

        actions.close(prompt_bufnr)

        if #selections == 0 then
          vim.notify('[pkm] nothing listed to act on', vim.log.levels.INFO)
          return
        end

        local chosen = {}
        for _, sel in ipairs(selections) do chosen[#chosen + 1] = sel.value end
        vim.schedule(function() on_confirm(chosen) end)
      end)

      return true
    end,
  }):find()
end

--- Display string for one tag row, padded so the counts line up.
---@param row   table    { tag, count, note? }
---@param width integer
---@return string
local function tag_display(row, width)
  if row.is_new then
    return string.format("%s  ← new tag", pad_to(row.tag, width))
  end
  return string.format('%s  (%d note%s)%s',
    pad_to(row.tag, width), row.count, row.count == 1 and '' or 's',
    row.note and ('  ·  ' .. row.note) or '')
end

--- Tag rows the prompt leaves visible, plus — when the caller allows it and the
--- typed text is not already a tag — the option to create that tag, first.
--- Matching is a case- and accent-insensitive substring (`utils.fold`), so
--- typing `fisica` still lists `física`: a near-duplicate shows up right under
--- the "new tag" row before it is created. What is created is the text as typed
--- (trimmed, lower-cased) — the fold only decides what is *shown*. Order is the
--- caller's; nothing is re-ranked.
---@param rows      table[]      { { tag, count, paths, note? }, … }
---@param prompt    string|nil
---@param allow_new boolean|nil
---@return table[]
local function tag_rows_matching(rows, prompt, allow_new)
  if not prompt or prompt == '' then return rows end

  local typed = prompt:match('^%s*(.-)%s*$'):lower()
  local needle, filtered, exact = utils.fold(typed), {}, false
  for _, row in ipairs(rows) do
    if utils.fold(row.tag):find(needle, 1, true) then filtered[#filtered + 1] = row end
    if row.tag:lower() == typed then exact = true end
  end

  if allow_new and not exact and typed ~= '' then
    table.insert(filtered, 1, { tag = typed, count = 0, paths = {}, is_new = true })
  end

  return filtered
end

-- Exposed for the headless tests (the filter is the part a screen hides).
M._tag_rows_matching = tag_rows_matching

--- Prompt title: what the panel does, how many tags it lists, and how to use it.
---@param opts table
---@param n    integer
---@return string
local function tag_title(opts, n)
  return string.format('%s:  %d tag%s%s%s%s%s', opts.title, n, n == 1 and '' or 's',
    opts.allow_new and '  ·  type to create' or '',
    opts.multi and '  ·  <Tab> mark' or '',
    opts.on_back and '  ·  <C-b> back' or '',
    opts.keep_open and '  ·  <Esc> done' or '')
end

--- Longest tag's display width, so the counts line up.
---@param rows table[]
---@return integer
local function tag_width(rows)
  local width = 0
  for _, row in ipairs(rows) do
    width = math.max(width, vim.fn.strdisplaywidth(row.tag))
  end
  return width
end

---@param rows      table[]   { { tag, count, paths, note? }, … }
---@param opts      table     { title, allow_new?, keep_open?, multi?, refresh?, on_close?, on_back? }
---@param on_choice function(tag: string|string[])
local function telescope_select_tag(rows, opts, on_choice)
  local pickers      = require('telescope.pickers')
  local finders      = require('telescope.finders')
  local actions      = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local previewers   = require('telescope.previewers')
  local sorters      = require('telescope.sorters')

  local width = tag_width(rows)

  -- One entry per row for as long as the rows live. Telescope keeps marks by
  -- entry identity, and the dynamic finder runs on every keystroke: a fresh
  -- entry each time would lose the marks as soon as something is typed.
  local entry_of = {}

  ---@param prompt string|nil
  ---@return table[]
  local function visible_rows(prompt)
    return tag_rows_matching(rows, prompt, opts.allow_new)
  end

  pickers.new({}, {
    prompt_title = tag_title(opts, #rows),

    finder = finders.new_dynamic({
      fn = visible_rows,
      entry_maker = function(row)
        local entry = entry_of[row]
        if not entry then
          entry = { value = row, ordinal = row.tag, display = tag_display(row, width) }
          entry_of[row] = entry
        end
        return entry
      end,
    }),

    -- Pass-through: the caller's order is meaningful (context ranking), so
    -- nothing here may re-sort it.
    sorter = sorters.empty(),

    previewer = previewers.new_buffer_previewer({
      title = 'Notes with this tag',
      define_preview = function(self, entry)
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false,
          tag_preview_lines(entry.value))
        vim.api.nvim_set_option_value('filetype', 'markdown', { buf = self.state.bufnr })
      end,
    }),

    attach_mappings = function(prompt_bufnr, map)
      local going_back = false

      if opts.multi then
        local sel_next = actions.toggle_selection + actions.move_selection_next
        local sel_prev = actions.toggle_selection + actions.move_selection_previous
        map({ 'i', 'n' }, '<Tab>',   sel_next)
        map({ 'i', 'n' }, '<S-Tab>', sel_prev)
      end

      if opts.on_back then
        map({ 'i', 'n' }, '<C-b>', function()
          going_back = true
          actions.close(prompt_bufnr)
          vim.schedule(opts.on_back)
        end)
      end

      --- What <CR> acts on: the tag under the cursor, or with `multi` the
      --- marked tags (the one under the cursor when none is marked).
      ---@return string|string[]|nil
      local function chosen()
        local sel = action_state.get_selected_entry()
        if not opts.multi then return sel and sel.value.tag end
        local marked = action_state.get_current_picker(prompt_bufnr):get_multi_selection()
        if #marked == 0 then marked = { sel } end
        if #marked == 0 then return nil end
        return vim.tbl_map(function(entry) return entry.value.tag end, marked)
      end

      actions.select_default:replace(function()
        local choice = chosen()
        if not opts.keep_open then
          actions.close(prompt_bufnr)
          if choice then vim.schedule(function() on_choice(choice) end) end
          return
        end

        -- Kept open: apply now (synchronously, so the re-rank sees the write),
        -- then re-rank, clear the prompt and stay for the next tag. Nothing
        -- left to offer (and nothing to create) ends the panel by itself.
        -- A choice that answers false changed nothing: marks and prompt stay.
        if not choice or on_choice(choice) == false then return end
        local fresh = opts.refresh and opts.refresh() or rows
        if #fresh == 0 and not opts.allow_new then
          actions.close(prompt_bufnr)
          return
        end
        rows, width, entry_of = fresh, tag_width(fresh), {}
        local current = action_state.get_current_picker(prompt_bufnr)
        pcall(function() current.prompt_border:change_title(tag_title(opts, #rows)) end)
        current:refresh(current.finder, { reset_prompt = true })
      end)
      if opts.keep_open and opts.on_close then
        actions.close:enhance({ post = function()
          if not going_back then vim.schedule(opts.on_close) end
        end })
      end
      return true
    end,
  }):find()
end

-- =============================================================================
-- SECTION: One of N — a menu whose order carries information
-- =============================================================================
--
-- select() knows about notes and select_tag() about tags. A menu that only
-- ranks its own options — which view, which way out of a filter — needs neither,
-- and used to fall through to a bare vim.ui.select, which is why a Telescope
-- user met the plain command-line list in the middle of a Telescope flow.
--
-- The caller's order is the answer here, not an accident of insertion: it is
-- what puts the reachable option first and the pointless one last. So nothing
-- re-sorts, and the row's original index travels with it.

---@param rows      table[]
---@param opts      table     { title, display, preview?, preview_title?, on_back? }
---@param on_choice function(row: table, index: integer)
local function telescope_choose(rows, opts, on_choice)
  local pickers      = require('telescope.pickers')
  local finders      = require('telescope.finders')
  local actions      = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local previewers   = require('telescope.previewers')
  local sorters      = require('telescope.sorters')

  local items = {}
  for i, row in ipairs(rows) do
    items[i] = { row = row, index = i, text = opts.display(row) }
  end

  --- Exact substring, like the rest of this module — never fuzzy.
  ---@param prompt string|nil
  ---@return table[]
  local function visible(prompt)
    if not prompt or prompt == '' then return items end
    local needle, out = prompt:lower(), {}
    for _, item in ipairs(items) do
      if item.text:lower():find(needle, 1, true) then out[#out + 1] = item end
    end
    return out
  end

  pickers.new({
    sorting_strategy = 'ascending',
    layout_config    = { prompt_position = 'top' },
  }, {
    prompt_title = opts.title .. (opts.on_back and '  ·  <C-b> back' or ''),

    finder = finders.new_dynamic({
      fn = visible,
      entry_maker = function(item)
        return { value = item, display = item.text, ordinal = item.text }
      end,
    }),

    -- sorters.empty scores 1. A score of 0 would let Telescope break the ties by
    -- ordinal length and shuffle an order that is the caller's.
    sorter = sorters.empty(),

    previewer = opts.preview and previewers.new_buffer_previewer({
      title = opts.preview_title or 'Preview',
      define_preview = function(self, entry)
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false,
          opts.preview(entry.value.row) or {})
        vim.api.nvim_set_option_value('filetype', 'markdown', { buf = self.state.bufnr })
      end,
    }) or nil,

    attach_mappings = function(prompt_bufnr, map)
      if opts.on_back then
        local function go_back()
          actions.close(prompt_bufnr)
          vim.schedule(opts.on_back)
        end
        map('i', '<C-b>', go_back)
        map('n', '<C-b>', go_back)
      end

      actions.select_default:replace(function()
        local sel = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        if sel then
          vim.schedule(function() on_choice(sel.value.row, sel.value.index) end)
        end
      end)

      return true
    end,
  }):find()
end

-- =============================================================================
-- SECTION: Live front-end — the prompt *is* the operation
-- =============================================================================
--
-- select() filters a fixed list. This one recomputes the list on every
-- keystroke from what was typed, so a transformation can be written and seen at
-- the same time: one panel instead of a form, a result screen, and a
-- confirmation. `compute(prompt)` owns the meaning of the text; this module
-- only draws rows and collects the answer.

---@param opts       table  { title, hint, compute, display, preview?, on_back?, on_cancel? }
---@param on_confirm function(rows: table[])
local function telescope_select_live(opts, on_confirm)
  local pickers      = require('telescope.pickers')
  local finders      = require('telescope.finders')
  local actions      = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local previewers   = require('telescope.previewers')
  local sorters      = require('telescope.sorters')

  pickers.new({
    sorting_strategy = 'ascending',
    layout_config    = { prompt_position = 'top' },
  }, {
    prompt_title = opts.title .. '  ·  <Tab> mark subset  ·  <CR> ' .. opts.hint
      .. (opts.on_back and '  ·  <C-b> back' or ''),

    finder = finders.new_dynamic({
      fn = function(prompt) return opts.compute(prompt) end,
      entry_maker = function(row)
        local display = opts.display(row)
        return { value = row, display = display, ordinal = display }
      end,
    }),

    -- Pass-through: the rows are already in the order compute() chose, and a
    -- sorter would scramble a list the user is reading as a preview.
    sorter = sorters.empty(),

    previewer = opts.preview and previewers.new_buffer_previewer({
      title = 'Result',
      define_preview = function(self, entry)
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false,
          opts.preview(entry.value))
        vim.api.nvim_set_option_value('filetype', 'markdown', { buf = self.state.bufnr })
      end,
    }) or nil,

    attach_mappings = function(prompt_bufnr, map)
      local sel_next = actions.toggle_selection + actions.move_selection_next
      local sel_prev = actions.toggle_selection + actions.move_selection_previous
      map('i', '<Tab>',   sel_next)
      map('n', '<Tab>',   sel_next)
      map('i', '<S-Tab>', sel_prev)
      map('n', '<S-Tab>', sel_prev)

      -- <C-b>: step back to whatever chose this set of notes, for when the
      -- selection was wrong rather than the expression.
      if opts.on_back then
        local function go_back()
          actions.close(prompt_bufnr)
          vim.schedule(opts.on_back)
        end
        map('i', '<C-b>', go_back)
        map('n', '<C-b>', go_back)
      end

      actions.select_default:replace(function()
        local picker     = action_state.get_current_picker(prompt_bufnr)
        local selections = picker:get_multi_selection()

        local rows = {}
        if #selections > 0 then
          for _, sel in ipairs(selections) do rows[#rows + 1] = sel.value end
        else
          for entry in picker.manager:iter() do rows[#rows + 1] = entry.value end
        end

        actions.close(prompt_bufnr)
        if #rows == 0 then
          vim.notify('[pkm] nothing to apply', vim.log.levels.INFO)
          return
        end
        vim.schedule(function() on_confirm(rows) end)
      end)

      return true
    end,
  }):find()
end

-- =============================================================================
-- SECTION: Float front-end (no Telescope)
-- =============================================================================

--- Open a scrollable, read-only float over `lines` and wire confirm/cancel.
---@param title      string
---@param lines      string[]
---@param on_confirm function()
---@param on_cancel  function|nil
local function float_window(title, lines, on_confirm, on_cancel)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false,  { buf = buf })
  vim.api.nvim_set_option_value('bufhidden',  'wipe', { buf = buf })

  local width  = math.min(82, vim.o.columns - 4)
  local height = math.min(#lines + 2, math.floor(vim.o.lines * 0.7))
  local win    = vim.api.nvim_open_win(buf, true, {
    relative  = 'editor',
    width     = width,
    height    = height,
    col       = math.floor((vim.o.columns - width)  / 2),
    row       = math.floor((vim.o.lines   - height) / 2),
    style     = 'minimal',
    border    = 'rounded',
    title     = ' ' .. title .. ' ',
    title_pos = 'center',
  })

  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end

  local ko = { noremap = true, silent = true, buffer = buf }
  vim.keymap.set('n', '<CR>', function() close(); on_confirm() end, ko)
  for _, lhs in ipairs({ 'q', '<Esc>' }) do
    vim.keymap.set('n', lhs, function()
      close()
      if on_cancel then on_cancel() end
    end, ko)
  end
end

-- =============================================================================
-- SECTION: Public API
-- =============================================================================

--- Pick notes from a list and hand the confirmed subset to on_confirm.
--- Telescope when available (filter as you type, `<Tab>` to mark), the float
--- fallback otherwise (whole list, `<CR>` confirms all).
---
--- `opts.display` renders one row. It defaults to filename + tags; a batch
--- preview passes its own renderer so the same picker shows "before → after"
--- without changing what marking and `<CR>` mean.
---@param paths      string[]  Candidates, already collected by the caller
---@param opts       table     { title, hint, display? = function(path)→string, on_cancel? }
---@param on_confirm function(paths: string[])
function M.select(paths, opts, on_confirm)
  opts = opts or {}
  opts.title   = opts.title   or 'PKM'
  opts.hint    = opts.hint    or 'confirm'
  opts.display = opts.display or build_display

  if #paths == 0 then
    vim.notify('[pkm] no notes to choose from', vim.log.levels.INFO)
    return
  end

  if pcall(require, 'telescope') then
    telescope_select(paths, opts, on_confirm)
    return
  end

  local header = '  ' .. title_line(opts.title, #paths, opts.hint)
    .. '  ·  q/<Esc> cancel'
  local lines  = { header, '  ' .. string.rep('─', math.max(#header - 2, 10)) }
  for _, p in ipairs(paths) do
    lines[#lines + 1] = '  • ' .. opts.display(p)
  end

  float_window(opts.title, lines,
    function() vim.schedule(function() on_confirm(paths) end) end,
    opts.on_cancel)
end

--- Pick one tag from a counted list and hand it to on_choice.
--- Telescope shows the note count beside each tag, the caller's optional `note`
--- (why this tag is being suggested), and previews the notes that carry it;
--- without Telescope it degrades to `vim.ui.select`. The caller builds the rows
--- (see `tags.tag_counts` / `tags.suggest_tags`) and their order is preserved
--- exactly — which is what keeps this module free of any tag knowledge.
---
--- With `opts.allow_new`, typing a tag that does not exist offers to create it:
--- the same screen answers "which of my tags?" and "a new one, this".
---
--- With `opts.keep_open` the panel is for repeated use (PRINCIPLES § Design,
--- rule 8): each pick runs `on_choice` at once and the panel stays, re-listed
--- from `opts.refresh()` (default: the same rows) with the prompt cleared, until
--- `<Esc>` — or until the refreshed list is empty and nothing can be created.
--- `opts.on_close` runs once when it ends. `on_choice` runs while the panel
--- still has focus, so it must act on its target without moving to it
--- (`nvim_win_call` / `nvim_buf_call`). Without Telescope the fallback list
--- re-opens after each pick and ends on cancel. An `on_choice` that returns
--- false (a declined confirmation) leaves the panel exactly as it was.
---
--- With `opts.multi`, <Tab> marks several tags and `on_choice` receives a list:
--- the marks, or the tag under the cursor when nothing is marked. The fallback
--- hands over a list of one. `opts.on_back` adds <C-b> (Telescope only), which
--- closes the panel and runs it instead of `on_close`.
---@param rows      table[]  { { tag, count, paths, note? }, … }
---@param opts      table    { title = string, allow_new? = boolean,
---                            keep_open? = boolean, multi? = boolean,
---                            refresh? = fun(): table[],
---                            on_close? = fun(), on_back? = fun() }
---@param on_choice function(tag: string|string[]): boolean|nil
function M.select_tag(rows, opts, on_choice)
  opts = opts or {}
  opts.title = opts.title or 'Tags'

  if #rows == 0 and not opts.allow_new then
    vim.notify('[pkm] no tags to choose from', vim.log.levels.INFO)
    return
  end

  if pcall(require, 'telescope') then
    telescope_select_tag(rows, opts, on_choice)
    return
  end

  local open_list   -- forward: the fallback list, re-opened when kept open

  --- After a pick (or a cancelled "new tag"): re-list when kept open, else done.
  local function after_pick()
    if not opts.keep_open then return end
    rows = opts.refresh and opts.refresh() or rows
    if #rows == 0 and not opts.allow_new then
      if opts.on_close then opts.on_close() end
      return
    end
    open_list()
  end

  --- Free text, for the fallback's "new tag" entry and for an empty list.
  local function ask_new()
    vim.ui.input({ prompt = 'New tag: ' }, function(text)
      local tag = text and text:match('^%s*(.-)%s*$'):lower()
      vim.schedule(function()
        if tag and tag ~= '' then
          on_choice(opts.multi and { tag } or tag)
          after_pick()
        elseif #rows > 0 then
          after_pick()                         -- cancelled: back to the list
        elseif opts.keep_open and opts.on_close then
          opts.on_close()                      -- cancelled with no list: done
        end
      end)
    end)
  end

  open_list = function()
    if #rows == 0 then
      ask_new()
      return
    end

    local items = {}
    if opts.allow_new then items[1] = { is_new_prompt = true } end
    for _, row in ipairs(rows) do items[#items + 1] = row end

    vim.ui.select(items, {
      prompt      = opts.title,
      format_item = function(item)
        if item.is_new_prompt then return '+ new tag…' end
        return string.format('%s  (%d note%s)%s',
          item.tag, item.count, item.count == 1 and '' or 's',
          item.note and ('  ·  ' .. item.note) or '')
      end,
    }, function(item)
      if not item then
        if opts.keep_open and opts.on_close then vim.schedule(opts.on_close) end
        return
      end
      if item.is_new_prompt then
        vim.schedule(ask_new)
      else
        vim.schedule(function()
          on_choice(opts.multi and { item.tag } or item.tag)
          after_pick()
        end)
      end
    end)
  end

  open_list()
end

--- Pick one row from a ranked list and hand it back with its position.
--- The generic menu: no knowledge of notes or tags, so any flow that has
--- already worked out *which options are worth offering, in what order* can use
--- the same panel the rest of the operation runs in — a Telescope user should
--- not meet the command-line list halfway through a Telescope flow.
---
--- Order is preserved exactly; typing filters by substring without re-ranking.
--- Without Telescope it degrades to `vim.ui.select` with the same rows and the
--- same rendering — where cancelling is the only gesture available, so it is
--- what triggers `on_back`; under Telescope that is `<C-b>`, and `<Esc>` simply
--- closes.
---@param rows      table[]  Anything the caller can render
---@param opts      table    { title, display = function(row)→string,
---                            preview? = function(row)→string[],
---                            preview_title?, on_back? = function }
---@param on_choice function(row: table, index: integer)
function M.choose(rows, opts, on_choice)
  opts = opts or {}
  opts.title   = opts.title   or 'PKM'
  opts.display = opts.display or tostring

  if not rows or #rows == 0 then
    vim.notify('[pkm] nothing to choose from', vim.log.levels.INFO)
    return
  end

  if pcall(require, 'telescope') then
    telescope_choose(rows, opts, on_choice)
    return
  end

  vim.ui.select(rows, {
    prompt      = opts.title,
    format_item = opts.display,
  }, function(row, idx)
    if not row then
      if opts.on_back then vim.schedule(opts.on_back) end
      return
    end
    vim.schedule(function() on_choice(row, idx) end)
  end)
end

--- Type an operation and watch it apply, in one panel.
--- `compute(prompt)` turns whatever is typed into the rows to show — matches,
--- results, whatever the operation means — and `<CR>` hands back the rows that
--- are marked, or every row listed when none are. The result is written and
--- reviewed in the same place, instead of a form followed by a preview that
--- shows the notes without the change in them.
---
--- Without Telescope it degrades to a single `vim.ui.input` followed by the
--- ordinary confirmation picker: two screens rather than one, but the same
--- input and the same answer.
---@param opts       table  { title, hint, compute = function(prompt)→rows,
---                           display = function(row)→string,
---                           preview? = function(row)→string[],
---                           on_back? = function  (bound to <C-b>),
---                           on_cancel? = function }
---@param on_confirm function(rows: table[])
function M.select_live(opts, on_confirm)
  opts = opts or {}
  opts.title = opts.title or 'PKM'
  opts.hint  = opts.hint  or 'apply to listed'

  if pcall(require, 'telescope') then
    telescope_select_live(opts, on_confirm)
    return
  end

  vim.ui.input({ prompt = opts.title .. ': ' }, function(text)
    if not text or text == '' then
      if opts.on_cancel then opts.on_cancel() end
      return
    end

    local rows = opts.compute(text)
    if #rows == 0 then
      vim.notify('[pkm] nothing matched', vim.log.levels.INFO)
      return
    end

    -- The float front-end lists strings, so the rows are keyed by their own
    -- display line and mapped back on confirmation.
    local lines, by_line = {}, {}
    for _, row in ipairs(rows) do
      local line = opts.display(row)
      lines[#lines + 1] = line
      by_line[line]     = row
    end

    vim.schedule(function()
      M.select(lines, {
        title     = opts.title,
        hint      = opts.hint,
        display   = function(line) return line end,
        on_cancel = opts.on_cancel,
      }, function(confirmed)
        local chosen = {}
        for _, line in ipairs(confirmed) do chosen[#chosen + 1] = by_line[line] end
        on_confirm(chosen)
      end)
    end)
  end)
end

--- Show a read-only list and ask for confirmation. No selection, no marks:
--- `<CR>` accepts the whole thing, `q`/`<Esc>` backs out. For an all-or-nothing
--- gate over a change the user cannot usefully narrow — where select() would
--- promise a per-note choice the operation does not have.
---@param opts table  { title, lines, on_confirm, on_cancel? }
function M.confirm(opts)
  float_window(opts.title or 'PKM', opts.lines or {},
    opts.on_confirm or function() end, opts.on_cancel)
end

return M
