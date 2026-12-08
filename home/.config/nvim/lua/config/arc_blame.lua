local M = {}

local function head_line(original, current, row)
  -- Compare line contents independently of the final newline.
  if original ~= "" and original:sub(-1) ~= "\n" then
    original = original .. "\n"
  end
  return require("config.diff_lines").original_line(original, current, row)
end

function M.open(buf, root, path)
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local snapshot = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
  local function run(args, done, missing_ok)
    vim.system(
      args,
      { cwd = root, text = true, timeout = 15000 },
      vim.schedule_wrap(function(result)
        if
          vim.api.nvim_get_current_win() ~= win
          or vim.api.nvim_get_current_buf() ~= buf
          or vim.api.nvim_buf_get_changedtick(buf) ~= tick
          or vim.api.nvim_win_get_cursor(win)[1] ~= row
        then
          return
        end
        if result.code ~= 0 then
          if missing_ok and (result.stderr or ""):find("no path '", 1, true) then
            return Snacks.notify.info("Line has uncommitted changes")
          end
          return Snacks.notify.error(
            vim.trim(result.stderr or "") ~= "" and vim.trim(result.stderr) or "Arc command failed"
          )
        end
        done(result.stdout)
      end)
    )
  end

  run({ "arc", "rev-parse", "HEAD" }, function(output)
    local head = vim.trim(output)
    run({ "arc", "show", head .. ":" .. path }, function(original)
      local line = head_line(original, snapshot, row)
      if not line then
        return Snacks.notify.info("Line has uncommitted changes")
      end
      run({ "arc", "blame", "--json", "-L", ("%d,%d"):format(line, line), head, "./" .. path }, function(json)
        local ok, blame = pcall(vim.json.decode, json)
        local commit = ok and blame.commits and blame.commits[1]
        if not commit then
          return Snacks.notify.warn("Arc returned no commit for this line")
        end
        local file = "./" .. (commit.path or path)
        local parent = commit.parents and commit.parents[1]
        local cmd = parent and { "arc", "diff", "--no-color", parent, commit.commit, "--", file }
          or { "arc", "log", "--no-walk", "-p", "--no-color", commit.commit, "--", file }
        run(cmd, function(diff)
          Snacks.win({
            title = " Arc blame · " .. commit.commit:sub(1, 12) .. " ",
            text = table.concat({ commit.author .. "  " .. commit.date, "", commit.message, "", diff }, "\n"),
            ft = "diff",
            width = 0.85,
            height = 0.8,
            enter = true,
            keys = { ["<Esc>"] = "close" },
          })
        end)
      end)
    end, true)
  end)
end

return M
