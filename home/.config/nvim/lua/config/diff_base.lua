local M = {}
local bases, requests = {}, {}

function M.get(root)
	return bases[root]
end

function M.apply_git(buf, base)
	vim.b[buf].review_diff_base = base and base.label
	vim.api.nvim_buf_call(buf, function()
		require("gitsigns").change_base(base and base.hash)
	end)
end

local function set(vcs, root, base)
	bases[root] = base
	if vcs == "arc" then
		vim.api.nvim_exec_autocmds("User", { pattern = "ArcDiffBaseChanged", data = { root = root } })
	else
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if vim.api.nvim_buf_is_loaded(buf) and vim.b[buf].gitsigns_status_dict then
				if vim.fs.root(vim.api.nvim_buf_get_name(buf), ".git") == root then
					M.apply_git(buf, base)
				end
			end
		end
	end
	local git = require("snacks.explorer.git")
	if git.state[root] then
		git.state[root].tick = git.state[root].tick + 1
		git.refresh(root)
	end
	for _, picker in ipairs(Snacks.picker.get({ source = "explorer" })) do
		picker.list:set_target()
		picker:find()
	end
	for _, picker in ipairs(Snacks.picker.get()) do
		if picker.opts.changes_scopes then
			picker:action("refresh_changes")
		elseif picker.opts.review_root == root then
			local scope = picker.opts.cwd
			picker:close()
			require("config.source-control").open_at(false, vcs, scope)
			break
		end
	end
	vim.cmd.redrawstatus()
	vim.notify(base and ("Diff against " .. base.label .. " (" .. base.hash:sub(1, 8) .. ")") or "Working changes")
end

local function checkout()
	local vcs, scope = require("config.source-control").context()
	return vcs, vcs == "arc" and require("config.arcadia").find_root(scope) or scope
end

function M.enabled()
	local _, root = checkout()
	return bases[root] ~= nil
end

local function pick_commit(vcs, root, target, token, resolve)
	local cmd = vcs == "git" and { "git", "log", "--no-color", "--format=%H %s" }
		or { "arc", "log", "--no-color", "--no-decorate", "--oneline" }
	if target then
		table.insert(cmd, target .. "..HEAD")
	else
		vim.list_extend(cmd, { "-n", "50", "HEAD" })
	end
	vim.system(cmd, { cwd = root, text = true, timeout = 15000 }, vim.schedule_wrap(function(result)
		if requests[root] ~= token then return end
		local choices = {}
		if result.code == 0 then
			for line in (result.stdout or ""):gmatch("[^\n]+") do
				local hash, subject = line:match("^(%x+) (.*)$")
				if hash then
					choices[#choices + 1] = { hash = hash, text = hash:sub(1, 8) .. "  " .. subject }
				end
			end
		else
			vim.notify("Could not load branch commits: " .. vim.trim(result.stderr or ""), vim.log.levels.WARN)
		end
		choices[#choices + 1] = { text = "Enter a commit or branch manually…" }
		Snacks.picker.select(choices, {
			prompt = target and ("Branch commits since " .. target) or "Recent commits on this branch",
			format_item = function(item) return item.text end,
		}, function(item)
			if not item or requests[root] ~= token then return end
			if item.hash then
				resolve(item.hash)
			else
				vim.ui.input({ prompt = "Compare with commit or branch: " }, resolve)
			end
		end)
	end))
end

function M.select(custom)
	local vcs, root = checkout()
	if not vcs then
		return vim.notify("Open a file in an Arcadia or Git checkout", vim.log.levels.WARN)
	end
	local token = {}
	requests[root] = token
	if not custom and bases[root] then
		return set(vcs, root, nil)
	end

	local function resolve(ref)
		if requests[root] ~= token or not ref or vim.trim(ref) == "" then
			return
		end
		ref = vim.trim(ref)
		if ref:sub(1, 1) == "-" then
			return vim.notify("Expected a commit or branch name", vim.log.levels.ERROR)
		end
		local cmd = { vcs, "merge-base", ref, "HEAD" }
		if custom then
			cmd = vcs == "git" and { vcs, "rev-parse", "--verify", ref .. "^{commit}" } or { vcs, "rev-parse", ref }
		end
		vim.system(
			cmd,
			{ cwd = root, text = true, timeout = 15000 },
			vim.schedule_wrap(function(result)
				if requests[root] ~= token then
					return
				end
				local hash = vim.trim(result.stdout or "")
				if result.code ~= 0 or not hash:match("^%x+$") or (#hash ~= 40 and #hash ~= 64) then
					return vim.notify(
						"Could not resolve diff base " .. ref .. "\n" .. vim.trim(result.stderr or ""),
						vim.log.levels.ERROR
					)
				end
				set(vcs, root, { hash = hash, label = ref == hash and hash:sub(1, 8) or ref })
			end)
		)
	end

	local target = vcs == "arc" and "trunk" or require("config.source-control").git_base(root)
	if custom then
		pick_commit(vcs, root, target, token, resolve)
	else
		if not target then
			return vim.notify(
				"Could not find the Git base branch. Choose a revision with <leader>ugr.",
				vim.log.levels.ERROR
			)
		end
		resolve(target)
	end
end

return M
