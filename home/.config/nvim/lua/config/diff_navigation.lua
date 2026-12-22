local M = {}
local api = vim.api
local diff_lines = require("config.diff_lines")
local sessions, cache, order = {}, {}, {}

function M.read(vcs, root, revision, path, done)
  local key = table.concat({ vcs, root, revision, path }, "\0")
  local immutable = revision:match("^%x+$") and #revision >= 40
  if immutable and cache[key] then
    return done(cache[key])
  end
  local spec = (revision == "index" and "" or revision) .. ":" .. path
  vim.system(
    { vcs, "show", spec },
    { cwd = root, text = true, timeout = 15000 },
    vim.schedule_wrap(function(result)
      if result.code ~= 0 then
        return done(nil, result.stderr)
      end
      if immutable and not cache[key] then
        cache[key] = result.stdout
        table.insert(order, key)
        if #order > 32 then
          cache[table.remove(order, 1)] = nil
        end
      end
      done(result.stdout)
    end)
  )
end

local function get_session()
  local s = sessions[api.nvim_get_current_tabpage()]
  local win = api.nvim_get_current_win()
  if s and require("config.diff_view").pair(win) and vim.wo[win].diff and (s.wins[1] == win or s.wins[2] == win) then
    return s
  end
end

local function snapshot(s)
  local frame = {
    paths = vim.deepcopy(s.paths),
    independent = s.independent,
    views = {},
    buffers = {},
    focus = api.nvim_get_current_win() == s.wins[1] and 1 or 2,
  }
  for i, win in ipairs(s.wins) do
    frame.views[i] = api.nvim_win_call(win, vim.fn.winsaveview)
    frame.buffers[i] = api.nvim_win_get_buf(win)
  end
  return frame
end

local function restore_view(view)
  -- winrestview clamps the viewport to the fold header if the target is hidden.
  while vim.fn.foldclosed(view.lnum) ~= -1 do
    vim.cmd.foldopen({ range = { view.lnum } })
  end
  vim.fn.winrestview(view)
end

local map
local function show(s, frame)
  s.paths, s.independent = frame.paths, frame.independent
  require("config.diff_view").set_buffers(s.wins[1], s.wins[2], frame.buffers)
  for i, win in ipairs(s.wins) do
    api.nvim_win_call(win, function()
      vim.wo.cursorbind = not frame.independent
      restore_view(frame.views[i])
    end)
    map(frame.buffers[i])
  end
  api.nvim_set_current_win(s.wins[frame.focus])
end

local function move(delta)
  local s = get_session()
  if s then
    s.token = {}
    local nextpos = s.pos + delta
    if s.history[nextpos] then
      for _, b in ipairs(s.history[nextpos].buffers) do
        if not api.nvim_buf_is_valid(b) then
          return vim.notify("The previous diff buffer was deleted", vim.log.levels.WARN)
        end
      end
      s.history[s.pos] = snapshot(s)
      s.pos = nextpos
      return show(s, s.history[nextpos])
    end
    if delta < 0 and s.origin and api.nvim_tabpage_is_valid(s.origin) then
      s.history[s.pos] = snapshot(s)
      api.nvim_set_current_tabpage(s.origin)
      local parent = sessions[s.origin]
      if parent and parent.return_frame then
        local f = parent.return_frame
        for i, win in ipairs(parent.wins) do
          api.nvim_win_call(win, function()
            restore_view(f.views[i])
          end)
        end
        api.nvim_set_current_win(parent.wins[f.focus])
      end
      return
    elseif delta > 0 and s.child and api.nvim_tabpage_is_valid(s.child) then
      return api.nvim_set_current_tabpage(s.child)
    end
  end
  vim.cmd.normal({
    (vim.v.count > 0 and tostring(vim.v.count) or "") .. vim.keycode(delta < 0 and "<C-o>" or "<C-i>"),
    bang = true,
  })
end

local function absolute(root, path)
  return path:sub(1, 1) == "/" and path or vim.fs.joinpath(root, path)
end

local function missing(err)
  return not err
    or err:find("no path", 1, true)
    or err:find("does not exist", 1, true)
    or err:find("not in the index", 1, true)
    or err:find("exists on disk", 1, true)
end

local function buffer(s, side, path, done)
  local rev = s.revisions[side]
  if rev == "LOCAL" then
    local name = absolute(s.root, path)
    local buf = vim.fn.bufnr(name)
    if buf < 0 and vim.fn.filereadable(name) == 0 then
      return done()
    end
    buf = vim.fn.bufadd(name)
    vim.fn.bufload(buf)
    return done(buf)
  end
  if path:sub(1, 1) == "/" then
    return done()
  end
  M.read(s.vcs, s.root, rev, path, function(content, err)
    if s.closed then
      return
    end
    if not content then
      return done(nil, err)
    end
    local buf = api.nvim_create_buf(false, true)
    local lines = vim.split(content, "\n", { plain = true })
    if lines[#lines] == "" then
      table.remove(lines)
    end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = vim.filetype.match({ filename = path }) or ""
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].modifiable, vim.bo[buf].readonly = false, true
    api.nvim_buf_set_name(buf, ("[Review %s %d] %s"):format(rev, buf, path))
    s.owned[buf] = true
    done(buf)
  end)
end

-- Keep identically named methods in different classes or namespaces distinct.
local function scope(node, buf)
  local names = {}
  while node do
    local kind = node:type()
    if kind:find("class") or kind:find("namespace") or kind == "struct_specifier" or kind == "qualified_identifier" then
      local name = node:field(kind == "qualified_identifier" and "scope" or "name")[1]
      if name then
        table.insert(names, 1, vim.treesitter.get_node_text(name, buf))
      end
    end
    node = node:parent()
  end
  return table.concat(names, "::")
end

local function definitions(buf, word)
  local out = {}
  local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
  local ok, parser = pcall(vim.treesitter.get_parser, buf, lang)
  if not ok or not parser then
    return out
  end
  local query = vim.treesitter.query.get(lang, "locals")
  if not query then
    return out
  end
  for id, node in query:iter_captures(parser:parse()[1]:root(), buf) do
    if query.captures[id]:match("^local%.definition") and vim.treesitter.get_node_text(node, buf) == word then
      local row, col = node:start()
      out[#out + 1] = { buf = buf, row = row + 1, col = col, scope = scope(node, buf) }
    end
  end
  return out
end

-- Resolve a YAML mapping path against the actual pane contents, including
-- revision buffers and unsaved edits. Identical keys in other maps don't match.
local function yaml_pointer(buf, pointer)
  if pointer == "" then
    return 1, 0
  end
  local tree = vim.treesitter.get_parser(buf, "yaml"):parse(true)[1]
  local node = tree:root()
  local last_row, last_col
  for encoded in pointer:gmatch("/([^/]*)") do
    local part = encoded:gsub("~1", "/"):gsub("~0", "~")
    while node and not node:type():match("mapping$") and not node:type():match("sequence$") do
      local inner
      for child in node:iter_children() do
        if child:named() and child:type() ~= "comment" then
          inner = child
          break
        end
      end
      node = inner
    end
    if not node then
      return
    end
    local key, value
    if node:type():match("mapping$") then
      for child in node:iter_children() do
        local k = child:field("key")[1]
        if k then
          local text = vim.treesitter.get_node_text(k, buf):gsub([=[^(['"])(.*)%1$]=], "%2")
          if text == part then
            key, value = k, child:field("value")[1]
            break
          end
        end
      end
    elseif node:type():match("sequence$") and part:match("^%d+$") then
      value = node:named_child(tonumber(part))
      key = value
    end
    if not key then
      return
    end
    node = value
    local row, col = key:start()
    -- Keep the key's position even for a scalar or empty final value.
    last_row, last_col = row + 1, col
  end
  return last_row, last_col
end

local function begin_jump(s, src, departure)
  local token = {}
  s.token = token
  local origin = api.nvim_get_current_tabpage()
  local from = departure or snapshot(s)
  local function valid()
    return s.token == token
      and sessions[origin] == s
      and api.nvim_get_current_tabpage() == origin
      and api.nvim_get_current_win() == s.wins[src]
      and get_session() == s
  end
  local function finish(targets, independent)
    if not valid() then
      return
    end
    if s.native then
      local parent = s
      parent.return_frame = from
      local position = vim.t.changes_position
      if parent.child and api.nvim_tabpage_is_valid(parent.child) then
        api.nvim_set_current_tabpage(parent.child)
        s = sessions[parent.child]
        s.history, s.pos = {}, 0
      else
        local left, right = require("config.diff_view").new_tab()
        vim.t.changes_position = position
        s = {
          wins = { left, right },
          root = s.root,
          scope = s.scope,
          vcs = s.vcs,
          revisions = s.revisions,
          owned = {},
          history = {},
          pos = 0,
          origin = origin,
        }
        parent.child = api.nvim_get_current_tabpage()
        sessions[parent.child] = s
      end
      for _, target in ipairs(targets) do
        if parent.owned[target.buf] then
          s.owned[target.buf] = true
          parent.owned[target.buf] = nil
        end
      end
    else
      s.history[s.pos] = from
      for i = #s.history, s.pos + 1, -1 do
        s.history[i] = nil
      end
    end
    local f = { paths = {}, buffers = {}, views = {}, focus = src, independent = independent }
    for i, x in ipairs(targets) do
      local buf = x.buf
      if not buf then
        buf = api.nvim_create_buf(false, true)
        vim.bo[buf].modifiable, vim.bo[buf].readonly = false, true
        s.owned[buf] = true
      end
      f.buffers[i], f.paths[i], f.views[i] =
        buf, x.path, { lnum = x.row, col = x.col, topline = math.max(1, x.row - 5) }
    end
    s.pos = s.pos + 1
    s.history[s.pos] = f
    show(s, f)
  end
  return valid, finish
end

local function working_position(s, side)
  local source = api.nvim_win_get_buf(s.wins[side])
  local pos = api.nvim_win_get_cursor(s.wins[side])
  if s.revisions[side] == "LOCAL" then
    return source, pos
  end
  local peer = 3 - side
  local name = absolute(s.root, s.paths[s.revisions[peer] == "LOCAL" and peer or side])
  if vim.fn.filereadable(name) == 0 then
    return
  end
  local working = vim.fn.bufadd(name)
  vim.fn.bufload(working)
  return working, diff_lines.position(source, pos, working)
end

local function request_locations(buf, pos, method, context, valid, done)
  vim.lsp.buf_request_all(buf, method, function(client)
    local line = api.nvim_buf_get_lines(buf, pos[1] - 1, pos[1], false)[1]
    return {
      textDocument = { uri = vim.uri_from_bufnr(buf) },
      position = { line = pos[1] - 1, character = vim.str_utfindex(line, client.offset_encoding, pos[2], false) },
      context = context,
    }
  end, function(results)
    if not valid() then
      return
    end
    local items = {}
    for id, response in pairs(results) do
      local client = vim.lsp.get_client_by_id(id)
      local loc = response.result
      if client and loc then
        local locations = vim.islist(loc) and loc or { loc }
        vim.list_extend(items, vim.lsp.util.locations_to_items(locations, client.offset_encoding))
      end
    end
    done(items)
  end)
end

-- A file picker, quickfix and the LSP all report working-copy coordinates.
-- Resolve that occurrence in each revision before replacing either buffer.
local function follow_file(s, working, pos, departure)
  local focus = api.nvim_get_current_win() == s.wins[1] and 1 or 2
  local valid, finish = begin_jump(s, focus, departure)
  local name = api.nvim_buf_get_name(working)
  local path = vim.fs.relpath(s.root, name) or name
  local local_side = s.revisions[1] == "LOCAL" and 1 or 2
  local row = math.max(1, math.min(pos[1], api.nvim_buf_line_count(working)))
  local line = api.nvim_buf_get_lines(working, row - 1, row, false)[1]
  pos = { row, math.max(0, math.min(pos[2], #line)) }
  local targets, independent = {}, false
  local function resolve(side)
    local p = path == s.paths[local_side] and s.paths[side] or path
    local function loaded(buf, err)
      if not valid() then
        return
      end
      if not buf and not missing(err) then
        return vim.notify(err, vim.log.levels.WARN)
      end
      local mapped = buf and diff_lines.position(working, pos, buf)
      if buf and not mapped then
        independent = true
      end
      targets[side] = {
        buf = buf,
        path = p,
        row = mapped and mapped[1] or (buf and math.min(pos[1], api.nvim_buf_line_count(buf)) or 1),
        col = mapped and mapped[2] or 0,
      }
      if side == 1 then
        resolve(2)
      elseif targets[1].buf or targets[2].buf then
        finish(targets, independent)
      else
        vim.notify("File is absent from both revisions: " .. path)
      end
    end
    if s.revisions[side] == "LOCAL" and p == path then
      loaded(working)
    elseif s.paths[side] == p then
      loaded(api.nvim_win_get_buf(s.wins[side]))
    else
      buffer(s, side, p, loaded)
    end
  end
  resolve(1)
end

function M.configure_picker(opts)
  local s = get_session()
  local is_definition = opts.source == "lsp_definitions"
  if not s and not is_definition then
    return
  end
  -- A buffer shown in a diff can pass its window options to the preview
  -- even when the picker was opened in an ordinary editor tab.
  for _, name in ipairs({ "input", "list", "preview" }) do
    local win = opts.win[name]
    win.wo = vim.tbl_extend("force", win.wo or {}, { diff = false, scrollbind = false, cursorbind = false })
  end
  if is_definition then
    opts.win.preview.wo.foldenable = false
  end
  if not s then
    return
  end
  local confirm = opts.actions and opts.actions.confirm
  if (confirm and confirm ~= "jump" and confirm ~= "edit") or not opts.jump.close then
    return
  end
  local from, token = snapshot(s), s.token
  local win = s.wins[from.focus]
  opts.actions = opts.actions or {}
  opts.actions.confirm = function(picker, item, action)
    local jump = require("snacks.picker.actions").jump
    local selected = picker:selected({ fallback = true })
    local target = selected[1]
    if (action.cmd and action.cmd ~= "edit") or #selected ~= 1 or target.search then
      return jump(picker, item, action)
    end
    local file = Snacks.picker.util.path(target)
    local buf = target.buf or (file and vim.fn.filereadable(file) == 1 and vim.fn.bufadd(file))
    if not buf or not api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" or api.nvim_buf_get_name(buf) == "" then
      return jump(picker, item, action)
    end
    picker:norm(function()
      picker.main = win
      picker:close()
      if get_session() ~= s or s.token ~= token or api.nvim_get_current_win() ~= win then
        return
      end
      if picker.opts.jump.jumplist then
        vim.cmd("normal! m'")
      end
      if picker.opts.jump.tagstack then
        local mark = vim.fn.getpos(".")
        mark[1] = api.nvim_get_current_buf()
        vim.fn.settagstack(win, { items = { { tagname = vim.fn.expand("<cword>"), from = mark } } }, "t")
      end
      vim.bo[buf].buflisted = true
      vim.fn.bufload(buf)
      local pos = (picker.opts.jump.match and picker.matcher:bufpos(buf, target)) or target.pos or { 1, 0 }
      follow_file(s, buf, pos, from)
    end)
  end
end

-- Commands such as :edit, gf and quickfix can replace a pane directly. Save
-- the departure while both buffers are visible, then use the command's final
-- cursor position (it is set after BufEnter) as a normal paired jump.
api.nvim_create_autocmd("BufLeave", {
  callback = function(ev)
    local s = get_session()
    if s then
      s.departure = snapshot(s)
    else
      s = sessions[api.nvim_get_current_tabpage()]
      local from = s and s.departure
      if from and s.wins[from.focus] == api.nvim_get_current_win() and from.buffers[from.focus] == ev.buf then
        s.departure = nil
      end
    end
  end,
})
api.nvim_create_autocmd("BufEnter", {
  callback = function(ev)
    local tab, win = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
    local s = sessions[tab]
    local from = s and s.departure
    if
      not from
      or s.wins[from.focus] ~= win
      or from.buffers[from.focus] == ev.buf
      or vim.bo[ev.buf].buftype ~= ""
      or api.nvim_buf_get_name(ev.buf) == ""
    then
      return
    end
    vim.schedule(function()
      local peer = s.wins[3 - from.focus]
      if
        sessions[tab] ~= s
        or s.departure ~= from
        or api.nvim_get_current_win() ~= win
        or api.nvim_win_get_buf(win) ~= ev.buf
        or not api.nvim_win_is_valid(peer)
        or api.nvim_win_get_buf(peer) ~= from.buffers[3 - from.focus]
        or require("config.diff_view").pair(win)
        or not api.nvim_buf_is_valid(from.buffers[from.focus])
      then
        return
      end
      s.departure = nil
      local pos = api.nvim_win_get_cursor(win)
      local file = api.nvim_buf_get_name(ev.buf)
      -- Retire the original native diff while its buffers are displayed,
      -- including when the regular editor command has already turned diff off.
      if vim.wo[win].diff then
        vim.cmd.diffoff()
      end
      api.nvim_win_set_buf(win, from.buffers[from.focus])
      show(s, from)
      local working = vim.fn.bufadd(file)
      vim.fn.bufload(working)
      follow_file(s, working, pos, from)
    end)
  end,
})

local function jump(s)
  local src = api.nvim_get_current_win() == s.wins[1] and 1 or 2
  local peer = 3 - src
  local valid, visit = begin_jump(s, src)
  local function finish(a, b, counterpart_buf, counterpart_path)
    local fallback = {
      buf = counterpart_buf,
      path = counterpart_path or a.path,
      row = counterpart_buf and math.min(a.row, api.nvim_buf_line_count(counterpart_buf)) or 1,
      col = 0,
    }
    visit({ [src] = a, [peer] = b or fallback }, not b and counterpart_buf ~= nil)
  end
  local word = vim.fn.expand("<cword>")
  if vim.bo.filetype == "yaml" and pcall(vim.treesitter.language.add, "yaml") then
    local line = api.nvim_get_current_line()
    local ref = line:match([[^%s*%$ref:%s*'([^']+)']])
      or line:match([[^%s*%$ref:%s*"([^"]+)"]])
      or line:match([[^%s*%$ref:%s*([^%s'"]+)]])
    if ref and not ref:match("^%a[%w+.-]*:") then
      local file, pointer = ref:match("^([^#]*)#(.*)$")
      file = file or ref
      if not pointer or pointer == "" or pointer:sub(1, 1) == "/" then
        local function resolve(side, done)
          local path = s.paths[side]
          if file ~= "" then
            path = vim.fs.normalize(vim.fs.joinpath(vim.fs.dirname(path), file))
          end
          buffer(s, side, path, function(b, err)
            if not valid() then
              return
            end
            if not b and not missing(err) then
              return vim.notify(err, vim.log.levels.WARN)
            end
            local row, col
            if b then
              row, col = yaml_pointer(b, pointer or "")
            end
            done(row and { buf = b, path = path, row = row, col = col }, b, path)
          end)
        end
        return resolve(src, function(a)
          if not a then
            return vim.notify("Reference not found: " .. ref)
          end
          resolve(peer, function(b, peer_buf, path)
            finish(a, b, peer_buf, path)
          end)
        end)
      end
    end
  end
  if word == "" then
    return
  end
  local function choose(targets, primary, done)
    -- Let the picker apply its single-result preference to the initial lookup.
    -- A unique counterpart can be paired immediately after that choice.
    if #targets == 0 or (#targets == 1 and not primary) then
      return done(targets[1])
    end
    local items = {}
    for _, target in ipairs(targets) do
      local file = absolute(s.root, target.path)
      local line = api.nvim_buf_get_lines(target.buf, target.row - 1, target.row, false)[1] or ""
      local end_pos = target.end_pos
      if not end_pos and line:sub(target.col + 1, target.col + #word) == word then
        end_pos = { target.row, target.col + #word }
      end
      items[#items + 1] = {
        definition = target,
        file = file,
        buf = target.buf,
        pos = { target.row, target.col },
        end_pos = end_pos,
        line = line,
        text = file .. " " .. line,
        preview_title = vim.fs.basename(file),
      }
    end
    return Snacks.picker.lsp_definitions({
      finder = function()
        return items
      end,
      main = { current = true },
      confirm = function(picker, item, action)
        local selected = picker:selected({ fallback = true })
        if (action.cmd and action.cmd ~= "edit") or #selected > 1 then
          return Snacks.picker.actions.jump(picker, item, action)
        end
        picker:norm(function()
          picker:close()
          if selected[1] and valid() then
            done(selected[1].definition)
          end
        end)
      end,
    })
  end
  local function corresponding(target, side, path, done)
    buffer(s, side, path, function(buf, err)
      if not valid() then
        return
      end
      if not buf then
        if not missing(err) then
          return vim.notify(err, vim.log.levels.WARN)
        end
        return done()
      end
      local line = api.nvim_buf_get_lines(target.buf, target.row - 1, target.row, false)[1]
      if target.scope == nil then
        local ok, node = pcall(vim.treesitter.get_node, { bufnr = target.buf, pos = { target.row - 1, target.col } })
        if ok and node then
          target.scope = scope(node, target.buf)
        end
      end
      local candidates = definitions(buf, word)
      if target.scope then
        candidates = vim.tbl_filter(function(x)
          return x.scope == target.scope
        end, candidates)
      end
      if line and line:find(word, 1, true) then
        local exact = {}
        for n, text in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
          if text == line then
            local eligible = #candidates == 0 and (not target.scope or target.scope == "")
              or vim.iter(candidates):any(function(x)
                return x.row == n
              end)
            if eligible then
              exact[#exact + 1] = { buf = buf, row = n, col = target.col }
            end
          end
        end
        if #exact > 0 then
          candidates = exact
        end
      end
      for _, x in ipairs(candidates) do
        x.path = path
      end
      choose(candidates, false, function(location)
        done(location, buf)
      end)
    end)
  end
  local function search_revision(side, path, done, required_scope)
    local rev = s.revisions[side]
    local args = { s.vcs, "diff", "--name-only" }
    local sep = "\n"
    if s.vcs == "git" then
      vim.list_extend(args, { "-z", "--no-renames" })
      sep = "\0"
    end
    local other = s.revisions[3 - side]
    local function commit(r)
      return r ~= "index" and r ~= "LOCAL" and r:sub(1, 1) ~= ":"
    end
    if commit(rev) then
      args[#args + 1] = rev
    end
    if commit(other) then
      args[#args + 1] = other
    end
    if (rev == "index" and commit(other)) or (other == "index" and commit(rev)) then
      args[#args + 1] = "--cached"
    end
    vim.system(
      args,
      { cwd = s.root, text = true, timeout = 15000 },
      vim.schedule_wrap(function(result)
        if not valid() then
          return
        end
        if result.code ~= 0 then
          return vim.notify(result.stderr, vim.log.levels.WARN)
        end
        local paths, matches, seen = { path }, {}, {}
        vim.list_extend(paths, vim.split(result.stdout or "", sep, { trimempty = true, plain = true }))
        local ft = vim.bo[api.nvim_win_get_buf(s.wins[src])].filetype
        local expanded = false
        local function scan(n)
          if not valid() then
            return
          end
          local p = paths[n]
          if not p then
            if #matches == 0 and not expanded and side == src then
              expanded = true
              local command, directory
              if s.vcs == "git" then
                command = { "git", "grep", "-I", "-l", "-z", "-w", "-F" }
                if rev == "index" then
                  command[#command + 1] = "--cached"
                end
                vim.list_extend(command, { "-e", word })
                if commit(rev) then
                  command[#command + 1] = rev
                end
                directory = s.root
              else
                directory = s.scope
                if not directory or directory == s.root then
                  directory = vim.fs.dirname(absolute(s.root, path))
                end
                if directory ~= s.root and vim.fn.executable("rg") == 1 then
                  command = { "rg", "-l", "-0", "-w", "-F", "--", word, "." }
                end
              end
              if command then
                return vim.system(
                  command,
                  { cwd = directory, timeout = 15000 },
                  vim.schedule_wrap(function(found)
                    if not valid() then
                      return
                    end
                    if found.code > 1 then
                      return vim.notify(found.stderr, vim.log.levels.WARN)
                    end
                    for _, name in ipairs(vim.split(found.stdout or "", "\0", { plain = true, trimempty = true })) do
                      if commit(rev) and s.vcs == "git" then
                        name = name:sub(#rev + 2)
                      end
                      local rel = vim.fs.relpath(s.root, vim.fs.normalize(vim.fs.joinpath(directory, name)))
                      if rel then
                        paths[#paths + 1] = rel
                      end
                    end
                    scan(n)
                  end)
                )
              end
            end
            return choose(matches, side == src, done)
          end
          local candidate_ft = vim.filetype.match({ filename = p })
          local cpp_family = { cpp = true, c = true }
          if seen[p] or (p ~= path and candidate_ft ~= ft and not (cpp_family[ft] and cpp_family[candidate_ft])) then
            return vim.schedule(function()
              scan(n + 1)
            end)
          end
          seen[p] = true
          buffer(s, side, p, function(buf, err)
            if not valid() then
              return
            end
            if not buf and not missing(err) then
              return vim.notify(err, vim.log.levels.WARN)
            end
            if buf then
              local found = definitions(buf, word)
              if required_scope then
                found = vim.tbl_filter(function(x)
                  return x.scope == required_scope
                end, found)
              end
              for _, x in ipairs(found) do
                x.path = p
                matches[#matches + 1] = x
              end
              if #found == 0 and s.owned[buf] then
                s.owned[buf] = nil
                api.nvim_buf_delete(buf, {})
              end
            end
            vim.schedule(function()
              scan(n + 1)
            end)
          end)
        end
        scan(1)
      end)
    )
  end
  local function pair(a)
    if not a or not valid() then
      return
    end
    if a.path:sub(1, 1) == "/" then
      return finish(a)
    end
    local path = a.path == s.paths[src] and s.paths[peer] or a.path
    corresponding(a, peer, path, function(b, peer_buf)
      if b then
        return finish(a, b)
      end
      search_revision(peer, path, function(candidate)
        finish(a, candidate, peer_buf, path)
      end, a.scope)
    end)
  end
  local function historical()
    search_revision(src, s.paths[src], function(a)
      if not a then
        return vim.notify("No definition found for " .. word)
      end
      pair(a)
    end)
  end
  local buf, pos = working_position(s, src)
  local method = "textDocument/definition"
  if not pos or #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0 then
    return historical()
  end
  local projected = s.revisions[src] ~= "LOCAL"
  request_locations(buf, pos, method, nil, valid, function(locations)
    local items, seen = {}, {}
    for _, q in ipairs(locations) do
      local p = vim.fs.relpath(s.root, q.filename) or (not projected and q.filename)
      local key = ("%s:%d:%d"):format(q.filename, q.lnum, q.col)
      if p and not seen[key] then
        seen[key] = true
        local b = vim.fn.bufadd(q.filename)
        vim.fn.bufload(b)
        local target = {
          path = p,
          buf = b,
          row = q.lnum,
          col = q.col - 1,
          end_pos = q.end_lnum and q.end_col and { q.end_lnum, q.end_col - 1 },
        }
        -- A dependency can have unsaved edits that the requesting client
        -- hasn't indexed. Recover a unique definition in its live buffer.
        if vim.bo[b].modified then
          local line = api.nvim_buf_get_lines(b, q.lnum - 1, q.lnum, false)[1] or ""
          if line:sub(q.col, q.col + #word - 1) ~= word then
            local matches = definitions(b, word)
            if #matches == 1 then
              target = matches[1]
              target.path = p
            end
          end
        end
        items[#items + 1] = target
      end
    end
    if #items == 0 then
      return historical()
    end
    choose(items, true, function(item)
      if not projected then
        return pair(item)
      end
      corresponding(item, src, item.path, function(a)
        if not a then
          return historical()
        end
        if s.revisions[peer] == "LOCAL" then
          return finish(a, item)
        end
        pair(a)
      end)
    end)
  end)
end

local function update_scroll_target()
  -- An in-flight scroll can otherwise put the cursor back at the call site.
  local scroll = package.loaded["snacks.scroll"]
  if scroll and scroll.enabled then
    scroll.check(api.nvim_get_current_win())
  end
end

function M.definition()
  local s = get_session()
  if s then
    return jump(s)
  end
  if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/definition" }) == 0 then
    -- Neovim skips 'foldopen' when gd runs inside a mapping.
    vim.cmd("normal! gdzv")
    return update_scroll_target()
  end
  return Snacks.picker.lsp_definitions({
    confirm = function(picker, item, action)
      picker:norm(function()
        Snacks.picker.actions.jump(picker, item, action)
        update_scroll_target()
      end)
    end,
  })
end

local function revision_references()
  local s = get_session()
  if not s then
    return Snacks.picker.lsp_references()
  end
  local src = api.nvim_get_current_win() == s.wins[1] and 1 or 2
  local buf, pos = working_position(s, src)
  local method = "textDocument/references"
  if not pos or #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0 then
    return vim.notify("No working-copy reference lookup is available at this position")
  end
  local name = api.nvim_buf_get_name(buf)
  local valid = begin_jump(s, src)
  request_locations(buf, pos, method, { includeDeclaration = true }, valid, function(locations)
    local items = {}
    for _, loc in ipairs(locations) do
      if loc.filename ~= name or loc.lnum ~= pos[1] then
        items[#items + 1] = {
          file = loc.filename,
          pos = { loc.lnum, loc.col - 1 },
          line = loc.text,
          text = loc.filename .. " " .. loc.text,
        }
      end
    end
    Snacks.picker.lsp_references({
      finder = function()
        return items
      end,
    })
  end)
end

-- Working buffers may also be visible in an ordinary tab. Dispatch by window
-- and preserve the original buffer-local definition mapping there.
local handlers = {}
map = function(buf)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.bo[buf].buftype == "nofile" then
    vim.keymap.set("n", "gr", revision_references, { buffer = buf, nowait = true, desc = "References" })
  end
  local original
  for _, binding in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
    if binding.lhs == "gd" then
      original = binding
      break
    end
  end
  if handlers[buf] and original and original.callback == handlers[buf] then
    return
  end
  local function dispatch()
    local s = get_session()
    if s then
      return jump(s)
    end
    local fallback = original
    if not fallback then
      for _, binding in ipairs(api.nvim_get_keymap("n")) do
        if binding.lhs == "gd" then
          fallback = binding
          break
        end
      end
    end
    if not fallback then
      return M.definition()
    end
    if fallback.callback then
      return fallback.callback()
    end
    api.nvim_feedkeys(vim.keycode(fallback.rhs), fallback.noremap == 1 and "n" or "m", false)
  end
  handlers[buf] = dispatch
  vim.keymap.set("n", "gd", dispatch, { buffer = buf, desc = "Go to definition" })
end
api.nvim_create_autocmd("LspAttach", {
  callback = function(ev)
    vim.schedule(function()
      if handlers[ev.buf] then
        map(ev.buf)
      end
    end)
  end,
})
api.nvim_create_autocmd("BufWipeout", {
  callback = function(ev)
    handlers[ev.buf] = nil
  end,
})
local function release(s)
  s.closed = true
  for b in pairs(s.owned) do
    if api.nvim_buf_is_valid(b) and #vim.fn.win_findbuf(b) == 0 then
      api.nvim_buf_delete(b, { force = false })
    end
  end
end
function M.attach(left, right, info)
  local tab = api.nvim_win_get_tabpage(left)
  local old = sessions[tab]
  if
    old
    and old.native
    and info.native
    and vim.deep_equal(old.paths, info.paths)
    and vim.deep_equal(old.revisions, info.revisions)
  then
    old.wins = { left, right }
  else
    if old then
      release(old)
    end
    info.wins, info.pos, info.history, info.owned = { left, right }, 1, {}, {}
    sessions[tab] = info
  end
  for _, w in ipairs({ left, right }) do
    local b = api.nvim_win_get_buf(w)
    if vim.bo[b].buftype == "nofile" and vim.bo[b].bufhidden == "wipe" and not info.native then
      vim.bo[b].bufhidden = "hide"
      sessions[tab].owned[b] = true
    end
    map(b)
  end
end
function M.close_companion(tab)
  local s = sessions[tab]
  if s and s.child and api.nvim_tabpage_is_valid(s.child) and api.nvim_get_current_tabpage() ~= s.child then
    vim.cmd.tabclose(api.nvim_tabpage_get_number(s.child))
    s.child = nil
  end
end
function M.displayed_path()
  local s = sessions[api.nvim_get_current_tabpage()]
  if s and api.nvim_win_is_valid(s.wins[1]) and require("config.diff_view").pair(s.wins[1]) then
    return absolute(s.root, s.paths[2])
  end
end
M.move = move
api.nvim_create_autocmd("TabClosed", {
  callback = function()
    vim.schedule(function()
      for tab, s in pairs(sessions) do
        if not api.nvim_tabpage_is_valid(tab) then
          sessions[tab] = nil
          release(s)
        end
      end
    end)
  end,
})
return M
