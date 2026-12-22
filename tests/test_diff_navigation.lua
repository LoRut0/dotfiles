-- Run from dotfiles with nvim --headless -u NONE -i NONE -n -l tests/test_diff_navigation.lua
local api, fn = vim.api, vim.fn
local repo = fn.getcwd()
vim.opt.rtp:prepend(repo .. "/home/.config/nvim")
for _, plugin in ipairs({ "plenary.nvim", "diffview.nvim", "snacks.nvim" }) do
	vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/" .. plugin)
end
vim.cmd("filetype on")
local root = fn.tempname()
fn.mkdir(root, "p")
root = vim.uv.fs_realpath(root)
local function git(...)
	local r = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
	assert(r.code == 0, r.stderr)
	return vim.trim(r.stdout)
end
local function wait_for(cb, msg)
	assert(vim.wait(4000, cb, 5), msg)
end
local function key(s)
	fn.feedkeys(vim.keycode(s), "xt")
	vim.wait(15)
end
local function line()
	return api.nvim_get_current_line()
end
local function listed_unnamed()
	local ids = {}
	for _, buf in ipairs(fn.getbufinfo({ buflisted = 1 })) do
		if buf.name == "" then
			ids[#ids + 1] = buf.bufnr
		end
	end
	return ids
end
local nav = require("config.diff_navigation")
require("snacks").setup({ picker = { config = nav.configure_picker } })
vim.keymap.set("n", "gr", function()
	Snacks.picker.lsp_references()
end, { nowait = true })
vim.keymap.set("n", "gb", function()
	nav.move(-1)
end)
vim.keymap.set("n", "gB", function()
	nav.move(1)
end)
local ok, err = xpcall(function()
	git("init", "-q")
	local initial = { "def lost():", "    return 1", "", "def outer():", "    return lost()", "", "outer()" }
	local path = root .. "/sample.py"
	fn.writefile(initial, path)
	git("add", "sample.py")
	fn.writefile({ "def outer():", "    return 2", "", "outer()" }, path)
	fn.mkdir(root .. "/bin")
	assert(vim.uv.fs_symlink(fn.exepath("git"), root .. "/bin/arc"))
	vim.env.PATH = root .. "/bin:" .. vim.env.PATH
	vim.cmd.tabnew()
	local left = api.nvim_get_current_win()
	api.nvim_buf_set_lines(0, 0, -1, false, initial)
	vim.bo.buftype = "nofile"
	vim.bo.filetype = "python"
	vim.cmd("rightbelow vsplit " .. fn.fnameescape(path))
	local right = api.nvim_get_current_win()
	vim.cmd("windo diffthis | setlocal nofoldenable")
	require("config.diff_view").attach(left, right)
	nav.attach(
		left,
		right,
		{ vcs = "arc", root = root, revisions = { "index", "LOCAL" }, paths = { "sample.py", "sample.py" } }
	)
	api.nvim_set_current_win(left)
	api.nvim_win_set_cursor(left, { 7, 0 })
	wait_for(function()
		return fn.maparg("gd") ~= ""
	end, "gd missing")
	key("gd")
	wait_for(function()
		return line() == "def outer():"
	end, "paired jump")
	assert(api.nvim_win_call(right, line) == "def outer():")
	api.nvim_win_set_cursor(left, { 5, 12 })
	key("gd")
	wait_for(function()
		return line() == "def lost():"
	end, "deleted definition")
	assert(api.nvim_win_call(right, line) == "def outer():" and api.nvim_win_get_cursor(right)[1] == 1)
	key("gb")
	assert(line() == "    return lost()")
	key("gb")
	assert(line() == "outer()")
	key("gB")
	assert(line() == "    return lost()")
	vim.cmd.tabclose()
	-- The working buffer keeps the gd dispatcher in normal editor windows.
	vim.cmd.tabedit(fn.fnameescape(path))
	vim.wo.foldmethod = "manual"
	vim.cmd("1,3fold")
	api.nvim_win_set_cursor(0, { 4, 0 })
	assert(fn.foldclosed(1) == 1)
	key("gd")
	assert(line() == "def outer():" and fn.foldclosed(1) == -1, "native gd reveals the definition")
	vim.cmd.tabclose()
	local ref = "  $ref: 'basic_types.yaml#/components/schemas/TemplatePrice'"
	local yaml = root .. "/common-responses.yaml"
	local types = root .. "/basic_types.yaml"
	fn.writefile({ "one:", ref, "two:", ref }, yaml)
	fn.writefile({ "# schema", "components:", "  schemas:", "    TemplatePrice: {type: string}" }, types)
	git("add", "common-responses.yaml", "basic_types.yaml")
	fn.writefile(
		{ "unrelated:", "  TemplatePrice: {}", "components:", "  schemas:", "    TemplatePrice: {type: string}" },
		types
	)
	vim.cmd.tabnew()
	left = api.nvim_get_current_win()
	api.nvim_buf_set_lines(0, 0, -1, false, fn.readfile(yaml))
	vim.bo.buftype = "nofile"
	vim.bo.filetype = "yaml"
	vim.cmd("rightbelow vsplit " .. fn.fnameescape(yaml))
	right = api.nvim_get_current_win()
	vim.cmd("windo diffthis | setlocal nofoldenable")
	require("config.diff_view").attach(left, right)
	nav.attach(
		left,
		right,
		{
			vcs = "git",
			root = root,
			revisions = { "index", "LOCAL" },
			paths = {
				"common-responses.yaml",
				"common-responses.yaml",
			},
		}
	)
	for _, w in ipairs({ right, left }) do
		api.nvim_set_current_win(w)
		api.nvim_win_set_cursor(w, { 4, 4 })
		key("gd")
		wait_for(function()
			return nav.displayed_path() == types
		end, "paired YAML reference")
		assert(api.nvim_win_get_cursor(left)[1] == 4 and api.nvim_win_get_cursor(right)[1] == 5)
		assert(api.nvim_win_call(left, function()
			return fn.diff_hlID(2, 1) == 0
		end), "unchanged target line marked as changed after gd")
		assert(api.nvim_win_call(right, function()
			return fn.diff_hlID(3, 1) == 0
		end), "working target still diffed against the source")
		key("gb")
		assert(api.nvim_get_current_win() == w and line() == ref)
		assert(fn.foldclosed(4) == -1, "returning to the YAML reference reveals its line")
		assert(api.nvim_win_call(w, function()
			return fn.diff_hlID(4, 3) == 0
		end), "history restored a stale comparison")
	end
	-- New reference and schema exist only in the working tree; the index still has the file.
	api.nvim_set_current_win(right)
	api.nvim_buf_set_lines(0, -1, -1, false, { "new:", "  $ref: 'basic_types.yaml#/components/schemas/NewPrice'" })
	local target = fn.bufnr(types)
	api.nvim_buf_set_lines(target, -1, -1, false, { "    NewPrice: {}" })
	api.nvim_win_set_cursor(right, { 6, 4 })
	key("gd")
	wait_for(function()
		return nav.displayed_path() == types
	end, "missing schema")
	assert(api.nvim_win_get_cursor(right)[1] == 6 and api.nvim_win_get_cursor(left)[1] == 4)
	assert(api.nvim_win_call(left, line):match("TemplatePrice"))
	key("gb")
	fn.writefile({ "only_local: true" }, root .. "/local-only.yaml")
	api.nvim_buf_set_lines(0, 5, 6, false, { "  $ref: 'local-only.yaml#/only_local'" })
	key("gd")
	wait_for(function()
		return nav.displayed_path() == root .. "/local-only.yaml"
	end, "missing target file")
	assert(api.nvim_win_call(left, line) == "" and vim.bo[api.nvim_win_get_buf(left)].readonly)
	vim.cmd.tabclose()
	if fn.executable("clangd") == 1 then
		local source = root .. "/main.cpp"
		local header = root .. "/value.hpp"
		local call = '#include "value.hpp"'
		local cpp = {
			call, "int main() { return value(); }",
			"int only_here() { return 7; }", "int use_only() { return only_here(); }",
			"int twice(int x) { return x * 2; }",
			"double twice(double x) { return x * 2.0; }",
			"template<class T> auto apply(T arg) { return twice(arg); }",
		}
		for i = 1, 80 do
			cpp[#cpp + 1] = "// shared " .. i
		end
		cpp[8] = "int folded();"
		cpp[9] = "int caller() { return folded(); }"
		cpp[65] = "int folded() { return 7; }"
		cpp[#cpp + 1] = "int second() { return value(); }"
		fn.writefile(cpp, source)
		fn.writefile({ "inline int value() { return 7; }" }, header)
		git("add", "main.cpp", "value.hpp")
		vim.cmd.tabnew()
		local old = api.nvim_get_current_win()
		api.nvim_buf_set_lines(0, 0, -1, false, fn.readfile(source))
		vim.bo.buftype = "nofile"
		vim.bo.filetype = "cpp"
		vim.cmd("rightbelow vsplit " .. fn.fnameescape(source))
		local working = api.nvim_get_current_win()
		local edited = "double twice(double x) { return x + x; }"
		api.nvim_buf_set_lines(0, 5, 6, false, { edited })
		api.nvim_buf_set_lines(0, 40, 40, false, { "// added", "// in working copy" })
		vim.cmd("windo diffthis | setlocal nofoldenable")
		require("config.diff_view").attach(old, working)
		nav.attach(
			old,
			working,
			{ vcs = "git", root = root, revisions = { "index", "LOCAL" }, paths = { "main.cpp", "main.cpp" } }
		)
		local id = assert(
			vim.lsp.start({ name = "fixture-clangd", cmd = { "clangd", "--background-index=0" }, root_dir = root })
		)
		wait_for(function()
			return vim.lsp.get_client_by_id(id).initialized
		end, "clangd initialization")
		local definition_rows = { [old] = 65, [working] = 67 }
		local function visible_definition()
			vim.cmd.redraw()
			for w, row in pairs(definition_rows) do
				api.nvim_win_call(w, function()
					assert(vim.deep_equal(api.nvim_win_get_cursor(w), { row, 4 }), "exact symbol position")
					assert(fn.foldclosed(row) == -1 and fn.screenpos(w, row, 5).row > 0, "definition is visible")
					assert(fn.winsaveview().topline == row - 5, "jump keeps the context above the definition")
					assert(fn.foldclosed(22) > 0, "unrelated fold stays closed")
				end)
			end
		end
		for _, win in ipairs({ working, old }) do
			vim.cmd("windo normal! zM")
			api.nvim_set_current_win(win)
			api.nvim_win_set_cursor(win, { 9, assert(cpp[9]:find("folded", 1, true)) - 1 })
			assert(fn.foldclosed(definition_rows[win]) > 0, "definition must start inside a closed diff fold")
			key("gd")
			wait_for(function() return line() == cpp[65] end, "definition inside a diff fold")
			visible_definition()
			key("gb")
			assert(api.nvim_get_current_win() == win and line() == cpp[9])
			key("gB")
			visible_definition()
			key("gb")
		end
		api.nvim_set_current_win(working)
		local h = fn.bufadd(header)
		fn.bufload(h)
		api.nvim_buf_set_lines(h, 0, 0, false, { "// unsaved" })
		api.nvim_win_set_cursor(working, { 2, 21 })
		key("gd")
		wait_for(function()
			return api.nvim_get_current_buf() == h
		end, "clangd cross-file definition")
		assert(api.nvim_win_get_cursor(working)[1] == 2 and api.nvim_win_get_cursor(old)[1] == 1)
		assert(api.nvim_win_call(working, function()
			return fn.diff_hlID(2, 1) == 0 and fn.diff_hlID(1, 1) ~= 0
		end), "clangd jump should highlight only the inserted comment")
		assert(vim.bo[h].modified)
		key("gb")
		assert(api.nvim_buf_get_name(0) == source and vim.bo[h].modified)
		-- This function has exactly one caller. Snacks confirms it without
		-- ever showing a picker window.
		api.nvim_win_set_cursor(working, { 3, 5 })
		key("gr")
		wait_for(function()
			return api.nvim_win_get_cursor(working)[1] == 4 and api.nvim_win_get_cursor(old)[1] == 4
		end, "auto-confirmed reference")
		key("gb")
		assert(vim.lsp.buf_attach_client(h, id))
		assert(vim.lsp.buf_request_sync(h, "textDocument/documentSymbol", {
			textDocument = { uri = vim.uri_from_bufnr(h) },
		}, 4000))
		local function choose_location(picker_source, file, row, keys, preview_line)
			local picker
			wait_for(function()
				picker = Snacks.picker.get({ source = picker_source })[1]
				return picker and picker.shown and not picker:is_active()
			end, picker_source .. " picker")
			local preview = picker.preview.win.win
			if preview and api.nvim_win_is_valid(preview) then
				assert(not vim.wo[preview].diff and not vim.wo[preview].scrollbind and not vim.wo[preview].cursorbind)
			end
			picker:focus("list")
			for item, index in picker:iter() do
				if item.file == file and item.pos[1] == row then
					picker.list:view(index)
					if preview_line then
						assert(preview and api.nvim_win_is_valid(preview), "definition preview is visible")
						if vim.o.columns >= 120 then
							assert(api.nvim_win_get_position(preview)[2] > api.nvim_win_get_position(picker.list.win.win)[2])
						end
						wait_for(function()
							return picker.preview.item == item and api.nvim_win_call(preview, line) == preview_line
						end, "preview the selected revision")
						assert(item.line == preview_line and api.nvim_win_get_cursor(preview)[1] == row)
						assert(api.nvim_win_call(preview, function() return fn.foldclosed(row) == -1 end))
						local symbol = preview_line:match("([%w_]+)%(")
						assert(preview_line:sub(item.pos[2] + 1, item.end_pos[2]) == symbol, "highlight the definition")
					end
					key(keys or "<CR>")
					return
				end
			end
			error("Missing location at " .. file .. ":" .. row)
		end
		for _, win in ipairs({ working, old }) do
			api.nvim_set_current_win(win)
			api.nvim_win_set_cursor(win, { 7, assert(cpp[7]:find("twice", 1, true)) - 1 })
			key("gd")
			choose_location("lsp_definitions", source, 6, "<Esc>", edited)
			assert(api.nvim_get_current_win() == win and api.nvim_win_get_cursor(win)[1] == 7)
			key("gd")
			choose_location("lsp_definitions", source, 6, "<CR>", edited)
			choose_location("lsp_definitions", source, 6, "<CR>", cpp[6])
			wait_for(function()
				return api.nvim_win_call(working, line) == edited and api.nvim_win_call(old, line) == cpp[6]
			end, "paired overload selection")
			assert(api.nvim_get_current_win() == win and vim.wo[old].scrollbind and vim.wo[working].scrollbind)
			key("gb")
			assert(api.nvim_win_get_cursor(win)[1] == 7)
			api.nvim_win_set_cursor(win, { 2, 21 })
			key("gr")
			choose_location("lsp_references", source, #cpp + 2, "<Esc>")
			assert(api.nvim_get_current_win() == win and api.nvim_win_get_cursor(win)[1] == 2, "cancelling references")
			key("gr")
			choose_location("lsp_references", source, #cpp + 2)
			wait_for(function()
				return api.nvim_win_get_cursor(working)[1] == #cpp + 2 and api.nvim_win_get_cursor(old)[1] == #cpp
			end, "same-file reference shifted between revisions")
			assert(api.nvim_get_current_win() == win and vim.wo[old].scrollbind and vim.wo[working].scrollbind)
			local function top(w)
				return api.nvim_win_call(w, fn.winsaveview).topline
			end
			local a, b = top(old), top(working)
			key("<C-y>")
			assert(top(old) < a and top(working) < b, "scrolling after a reference must move both panes")
			key("gb")
			assert(api.nvim_get_current_win() == win and api.nvim_win_get_cursor(win)[1] == 2)
			key("gr")
			choose_location("lsp_references", header, 2)
			wait_for(function() return nav.displayed_path() == header end, "cross-file reference")
			assert(require("config.diff_view").pair(win) and vim.wo[old].diff and vim.wo[working].diff)
			assert(api.nvim_win_call(working, function() return fn.diff_hlID(2, 1) == 0 and fn.diff_hlID(1, 1) ~= 0 end))
			key("gb")
			assert(nav.displayed_path() == source)
			key("gB")
			assert(nav.displayed_path() == header)
			key("gb")
		end
		local sources = Snacks.config.picker.sources
		Snacks.config.picker.sources = { lsp_definitions = { auto_confirm = false } }
		api.nvim_set_current_win(old)
		api.nvim_win_set_cursor(old, { 2, 21 })
		key("gd")
		choose_location("lsp_definitions", header, 2, "<CR>", "inline int value() { return 7; }")
		wait_for(function() return nav.displayed_path() == header end, "single-result definition picker")
		assert(api.nvim_get_current_win() == old and api.nvim_win_get_cursor(old)[1] == 1)
		key("gb")
		vim.cmd.tabedit(fn.fnameescape(source))
		vim.wo.foldmethod = "manual"
		vim.cmd("60,75fold")
		api.nvim_win_set_cursor(0, { 9, assert(cpp[9]:find("folded", 1, true)) - 1 })
		assert(fn.foldclosed(67) == 60)
		key("gd")
		choose_location("lsp_definitions", source, 67, "<Esc>", cpp[65])
		assert(fn.foldclosed(67) == 60 and line() == cpp[9], "cancelling keeps the editor fold closed")
		key("gd")
		choose_location("lsp_definitions", source, 67, "<CR>", cpp[65])
		assert(fn.foldclosed(67) == -1 and line() == cpp[65], "clangd reveals the folded implementation")
		vim.cmd.tabclose()
		Snacks.config.picker.sources = sources
		-- An ordinary :edit supplies its line after it has replaced a pane.
		api.nvim_set_current_win(working)
		vim.cmd.edit("+2 " .. fn.fnameescape(header))
		wait_for(function() return nav.displayed_path() == header end, "direct editor jump")
		assert(api.nvim_win_get_cursor(old)[1] == 1 and api.nvim_win_get_cursor(working)[1] == 2)
		assert(vim.wo[old].scrollbind and vim.wo[working].scrollbind)
		key("gb")
		assert(nav.displayed_path() == source and api.nvim_win_call(working, line):find("main"))
		fn.setqflist({ { filename = header, lnum = 2, col = 12 } })
		vim.cmd.cfirst()
		wait_for(function() return nav.displayed_path() == header end, "quickfix jump")
		assert(api.nvim_win_get_cursor(old)[1] == 1 and api.nvim_win_get_cursor(working)[1] == 2)
		Snacks.picker.pick({ items = { { file = source, pos = { 41, 3 }, text = "added" } }, auto_confirm = true })
		wait_for(function() return nav.displayed_path() == source end, "added location")
		assert(api.nvim_win_get_cursor(old)[1] == 41 and api.nvim_win_call(old, line):match("shared"))
		local added_file = root .. "/local-only.yaml"
		Snacks.picker.pick({ items = { { file = added_file, pos = { 1, 0 }, text = added_file } }, auto_confirm = true })
		wait_for(function() return nav.displayed_path() == added_file end, "added file")
		assert(api.nvim_win_call(old, line) == "" and vim.bo[api.nvim_win_get_buf(old)].readonly)
		vim.lsp.get_client_by_id(id):stop()
		wait_for(function()
			return not vim.lsp.get_client_by_id(id)
		end, "clangd shutdown")
		vim.cmd.tabclose()
	end
	vim.cmd("runtime plugin/diffview.lua")
	local opts = vim.deepcopy(require("plugins.source-control").opts)
	opts.use_icons = false
	require("diffview").setup(opts)
	vim.cmd(
		"DiffviewOpen -uno --selected-file="
			.. fn.fnameescape(path)
			.. " -C"
			.. fn.fnameescape(root)
			.. " -- "
			.. fn.fnameescape(path)
	)
	local view = require("diffview.lib").get_current_view()
	wait_for(function()
		return view and view.cur_layout.b and view.cur_layout.b:is_file_open() and nav.displayed_path() == path
	end, "native Diffview pair")
	local native = api.nvim_get_current_tabpage()
	local unnamed = listed_unnamed()
	api.nvim_set_current_win(view.cur_layout.b.id)
	vim.cmd("normal! G0zv")
	vim.wait(20)
	key("gd")
	wait_for(function()
		return api.nvim_get_current_tabpage() ~= native and line() == "def outer():"
	end, "native paired jump")
	assert(vim.deep_equal(listed_unnamed(), unnamed), "a paired jump added an unnamed buffer")
	key("gb")
	assert(api.nvim_get_current_tabpage() == native)
	Snacks.picker.pick({ items = { { file = yaml, pos = { 2, 4 }, text = yaml } }, auto_confirm = true })
	wait_for(function()
		return api.nvim_get_current_tabpage() ~= native and nav.displayed_path() == yaml
	end, "native Diffview file jump")
	assert(vim.wo.diff and vim.wo.scrollbind)
	key("gb")
	assert(api.nvim_get_current_tabpage() == native and nav.displayed_path() == path)
	fn.writefile({ "new file" }, root .. "/other.py")
	local source = require("config.source-control")
	local function overlay()
		local picker = source.open_at(false, "git", root)
		wait_for(function()
			return picker.shown and not picker:is_active()
		end, "changes picker")
		picker:focus("list")
		return picker
	end
	local picker = overlay()
	local pos = api.nvim_win_get_cursor(view.cur_layout.b.id)
	key("<Esc>")
	assert(picker.closed and api.nvim_get_current_tabpage() == native)
	assert(vim.deep_equal(pos, api.nvim_win_get_cursor(view.cur_layout.b.id)))
	picker = overlay()
	for item, index in picker:iter() do
		if item.file == root .. "/other.py" then
			picker.list:view(index)
			break
		end
	end
	key("<CR>")
	wait_for(function()
		return not api.nvim_tabpage_is_valid(native) and nav.displayed_path() == root .. "/other.py"
	end, "switching comparison")
	fn.mkdir(root .. "/.arc")
	fn.writefile({ "fixture" }, root .. "/.arc/HEAD")
	local function select_file(p, file, keys)
		wait_for(function()
			return p.shown and not p:is_active()
		end, "Arc changes")
		p:focus("list")
		for item, index in p:iter() do
			if item.file == file then
				p.list:view(index)
				key(keys)
				return
			end
		end
		error("Missing fixture file " .. file)
	end
	unnamed = listed_unnamed()
	select_file(source.open_at(false, "arc", root), path, "<CR>")
	wait_for(function()
		return nav.displayed_path() == path and not require("diffview.lib").get_current_view()
	end, "Arc file diff")
	assert(vim.deep_equal(listed_unnamed(), unnamed), "opening the diff changed the list of unnamed buffers")
	local tab = api.nvim_get_current_tabpage()
	local win = api.nvim_get_current_win()
	local original = api.nvim_get_current_buf()
	api.nvim_buf_set_lines(original, 0, 0, false, { "# unsaved edit" })
	select_file(source.open(false), path, "<CR>")
	assert(tab == api.nvim_get_current_tabpage() and win == api.nvim_get_current_win())
	select_file(source.open(false), root .. "/other.py", "<CR>")
	wait_for(function()
		return nav.displayed_path() == root .. "/other.py"
	end, "Arc switch")
	assert(tab == api.nvim_get_current_tabpage() and win == api.nvim_get_current_win() and vim.bo[original].modified)
	select_file(source.open(false), path, "o")
	assert(api.nvim_get_current_buf() == original and not vim.wo.diff)
	assert(vim.deep_equal(listed_unnamed(), unnamed), "opening the working copy added an unnamed buffer")
	vim.cmd.tabclose()
	select_file(source.open(false), root .. "/other.py", "o")
	assert(api.nvim_buf_get_name(0) == root .. "/other.py" and not vim.wo.diff)
	assert(vim.deep_equal(listed_unnamed(), unnamed), "editing the current diff file added an unnamed buffer")
end, debug.traceback)
fn.delete(root, "rf")
assert(ok, err)
print("Paired definitions, references, scrolling, direct jumps, history, and Git Diffview verified")
