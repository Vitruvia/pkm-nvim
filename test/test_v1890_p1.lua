-- test/test_v1890_p1.lua
-- Tests for v1.89.0: `:PKMTag merge` shows note counts and stays open.
-- Runs the no-Telescope fallback always, and the real Telescope screen when
-- telescope.nvim and plenary.nvim are installed under stdpath('data')/lazy.
--
-- Run from repo root:
--   nvim --headless -u test/min_init.lua -c "luafile test/test_v1890_p1.lua" -c "qa!"

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("  ok   " .. name)
  else
    print("  FAIL " .. name .. (detail and (" — " .. detail) or ""))
    failures = failures + 1
  end
end

print("== tag merge stays open (v1.89.0) ==")

local pkm   = require('pkm')
local utils = require('pkm.utils')
local yaml  = require('pkm.yaml')
local index = require('pkm.index')
local tags  = require('pkm.tags')

local dir = utils.join(pkm.config.root_path, pkm.config.folders.consolidated)
vim.fn.mkdir(dir, 'p')

local function seed()
  for stem, list in pairs({
    ['0001-a'] = { 'todo', 'pending' }, ['0002-b'] = { 'pending' },
    ['0003-c'] = { 'later' }, ['0004-d'] = { 'other' }, ['0005-e'] = { 'later', 'keep' },
  }) do
    local lines = { '---' }
    vim.list_extend(lines, yaml.generate_yaml({ title = 'Note ' .. stem, tags = list }))
    vim.list_extend(lines, { '---', '', 'Body' })
    local path = utils.join(dir, stem .. '.md')
    vim.fn.writefile(lines, path)
    index.invalidate(path)
  end
  index.rebuild()
end

local function counts()
  local out = {}
  for _, row in ipairs(tags.tag_counts()) do out[row.tag] = row.count end
  return out
end

local real_confirm, answer, asked = vim.fn.confirm, 1, 0
vim.fn.confirm = function() asked = asked + 1; return answer end

-- Fallback ------------------------------------------------------------------
if not pcall(require, 'telescope') then
  seed()
  local real_select, screens = vim.ui.select, {}
  local picks = { 'todo', 'pending', 'later' }   -- target, then two merges
  vim.ui.select = function(items, opts, cb)
    local labels, hit = {}, nil
    for _, item in ipairs(items) do
      labels[#labels + 1] = opts.format_item(item)
      if item.tag == picks[#screens + 1] then hit = item end
    end
    screens[#screens + 1] = table.concat(labels, '\n')
    cb(hit)
  end
  vim.cmd('PKMTag merge')
  vim.wait(2000, function() return #screens >= 4 end, 10)
  vim.ui.select = real_select
  local c = counts()
  check("fallback: re-opens after each merge, ends on cancel", #screens == 4, tostring(#screens))
  check("fallback: target list shows counts", screens[1]:find('pending  (2 notes)', 1, true) ~= nil)
  check("fallback: both merges applied", c.todo == 4 and not c.pending and not c.later, vim.inspect(c))
  check("fallback: target is not a source", not (screens[2] or 'todo'):find('todo', 1, true))
end

-- Telescope -----------------------------------------------------------------
local lazy = vim.fn.stdpath('data') .. '/lazy/'
vim.opt.runtimepath:append(lazy .. 'plenary.nvim')
vim.opt.runtimepath:append(lazy .. 'telescope.nvim')
if not (pcall(require, 'plenary') and pcall(require, 'telescope')) then
  print("  skip Telescope screen (not installed)")
else
  seed()
  vim.o.columns, vim.o.lines = 160, 50
  local state = require('telescope.actions.state')
  local function current()
    local buf = vim.api.nvim_get_current_buf()
    if vim.bo[buf].filetype ~= 'TelescopePrompt' then return nil end
    return state.get_current_picker(buf)
  end
  local function screen()
    local p = current()
    return p and table.concat(vim.api.nvim_buf_get_lines(p.results_bufnr, 0, -1, false), '\n') or ''
  end
  local function wait_for(fn) return vim.wait(3000, fn, 10) end
  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx!', false)
  end
  local function settle() vim.wait(150, function() return false end, 10) end
  --- Move to a tag's row by entry, independent of the sorting strategy.
  local function go(tag)
    local p = current()
    for entry in p.manager:iter() do
      if entry.value.tag == tag then
        p:set_selection(p:get_row(p.manager:find_entry(entry)))
        return
      end
    end
    error('no row for ' .. tag)
  end
  local actions = require('telescope.actions')
  local function run(name) actions[name](vim.api.nvim_get_current_buf()); settle() end

  vim.cmd('PKMTag merge')
  check("telescope: target list shows counts",
    wait_for(function() return screen():find('pending%s+%(2 notes%)') ~= nil end), screen())
  settle()
  go('todo'); run('select_default')
  check("telescope: source list shows counts, without the target",
    wait_for(function() return screen():find('later%s+%(2 notes%)') ~= nil end)
      and not screen():find('todo', 1, true), screen())
  local panel = current()

  go('pending'); run('toggle_selection')
  panel:set_prompt('later'); settle()
  go('later'); run('toggle_selection')
  check("telescope: marks survive typing", #panel:get_multi_selection() == 2,
    tostring(#panel:get_multi_selection()))

  answer = 2
  run('select_default')
  check("telescope: declining writes nothing and keeps the marks",
    counts().pending == 2 and current() == panel and #panel:get_multi_selection() == 2)

  answer = 1
  run('select_default')
  local c = counts()
  check("telescope: merges every marked tag", c.todo == 4 and not c.pending and not c.later, vim.inspect(c))
  check("telescope: panel stays, re-listed, marks cleared",
    current() == panel and not screen():find('pending', 1, true)
      and screen():find('other', 1, true) ~= nil and #panel:get_multi_selection() == 0, screen())

  go('other'); run('select_default')
  check("telescope: a second merge runs from the same panel",
    counts().todo == 5 and current() == panel, vim.inspect(counts()))

  press('<C-b>'); settle()
  check("telescope: <C-b> returns to the target list",
    current() ~= nil and current() ~= panel and screen():find('todo%s+%(5 notes%)') ~= nil, screen())
  press('<Esc><Esc>'); settle()
  check("telescope: <Esc> ends", current() == nil)
end

vim.fn.confirm = real_confirm
print(failures == 0 and "ALL PASS" or (failures .. " FAILURE(S)"))
if failures > 0 then vim.cmd('cq') end
