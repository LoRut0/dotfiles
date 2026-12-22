-- Run from dotfiles with nvim --headless -u NONE -i NONE -n -l tests/test_changes_preview.lua
local fn = vim.fn
local tmp = fn.tempname()
fn.mkdir(tmp, "p")
tmp = vim.uv.fs_realpath(tmp)
local root = tmp .. "/repo"
local child = fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true })
local function rpc(method, ...)
  return vim.rpcrequest(child, method, ...)
end
local function lua(code, ...)
  return rpc("nvim_exec_lua", code, { ... })
end
local function wait(expr)
  assert(
    vim.wait(4000, function()
      return lua("return not not (" .. expr .. ")") == true
    end, 15),
    expr .. "\n" .. lua("return vim.api.nvim_exec2('messages',{output=true}).output")
  )
end
local function key(keys)
  rpc("nvim_input", keys)
end
local function run()
  local function git(...)
    local res = vim.system({ "git", ... }, { cwd = root }):wait()
    assert(res.code == 0, res.stderr)
  end
  fn.mkdir(root .. "/src", "p")
  git("init", "-q")
  local file = root .. "/src/example.cpp"
  local lines = { "int Convert(", "    int value", ") {" }
  for i = 4, 200 do
    lines[i] = "    value += " .. i .. ";"
  end
  lines[201] = "}"
  fn.writefile(lines, file)
  git("add", "src/example.cpp")
  -- Six unchanged lines on either side leave gaps of 29, 3 and 60.
  for _, n in ipairs({ 30, 72, 88, 161 }) do
    lines[n] = "    value -= " .. n .. ";"
  end
  fn.writefile(lines, file)
  fn.writefile({ "test" }, root .. "/other")
  local long = string.rep("abc", 36)
  fn.mkdir(root .. "/" .. long)
  fn.writefile({ "long" }, root .. "/" .. long .. "/foo")
  rpc("nvim_ui_attach", 160, 35, { rgb = true })
  lua(
    [=[
    api,fn=vim.api,vim.fn
    vim.opt.rtp:prepend(fn.stdpath("data").."/lazy/snacks.nvim")
    vim.opt.rtp:prepend(fn.getcwd().."/home/.config/nvim")
    vim.env.XDG_DATA_HOME=(...).."/data"
    vim.env.XDG_STATE_HOME=(...).."/state"
    vim.o.mouse="a"
    vim.o.mousetime=0
    require("snacks").setup({picker={}})
    p=require("config.source-control").open_at(false,"git",(...).."/repo")
    function choose(path)
      for item,i in p:iter() do if item.path==path then p.list:view(i) return end end
      error(path)
    end
    function loaded(path)
      s=p.reader
      return s and s.rows and s.item.path==path and not p:is_active()
    end
    function button(k,dir)
      for i,r in ipairs(s.rows) do
        if r.key==k then
          for _,b in ipairs(r.buttons) do
            if b.dir==dir then return i,b end
          end
        end
      end
    end
    function pos() return api.nvim_win_get_cursor(s.win)[1] end
    function width() return api.nvim_win_get_width(p.list.win.win) end
  ]=],
    tmp
  )
  wait("p.shown and p.changes_stats and not p:is_active()")
  wait("width()==math.floor(156*3/7)")
  lua([=[
    p.input:set("example")
    p:find({refresh=false})
  ]=])
  wait("not p:is_active() and p.list:count()==2")
  assert(lua("return width()") == 66)
  rpc("nvim_ui_try_resize", 190, 35)
  wait("width()==math.floor(186*3/7)")
  rpc("nvim_ui_try_resize", 160, 35)
  wait("width()==66")
  lua([=[
    p.input:set("")
    p:find({refresh=false})
  ]=])
  wait("not p:is_active() and p.list:count()==5")
  fn.delete(root .. "/" .. long .. "/foo")
  lua([[p:action("refresh_changes")]])
  wait("p.changes_stats and not p:is_active() and width()<50")
  lua("choose('src/example.cpp')")
  wait("loaded('src/example.cpp')")
  lua([=[
    assert(width()<50 and width()+api.nvim_win_get_width(s.win)==156)
    assert(#s.jumps==5 and #s.sections==2)
    assert(s.rows[2].text:find("Convert",1,true),s.rows[2].text)
    assert(s.rows[s.jumps[1]].spans)
    assert(s.rows[s.jumps[1]].old==30 and s.rows[s.jumps[1]+1].new==30)
    assert(not vim.bo[s.buf].modifiable)
    assert(s.rows[button('1:79','up')].count==3)
    assert(s.rows[button('1:37','up')].count==20)
    before=#s.rows
  ]=])
  key("<C-w>l")
  wait("api.nvim_get_current_win()==s.win")
  -- The first expansion stops just before the multiline signature.
  key("2GK")
  wait("s.rows[2].signature and s.rows[2].count==3")
  key("K")
  wait("s.rows[2].new==1 and not s.rows[2].heading and not s.rows[2].signature")
  key("2Gzt")
  wait("fn.getwininfo(s.win)[1].topline==2 and s.title==''")
  key("5Gzt")
  wait("s.title:find('Convert',1,true)")
  key("zMgg")
  wait("pos()==1 and #s.rows==before and s.rows[2].signature")
  -- A truncated @@ label, as emitted by Arc for a long C++ initializer.
  lua([=[
    local P=require("config.changes_patch")
    local reader=require("config.changes_preview")
    local saved=s.sections
    local lines={}
    for i=1,61 do lines[i]="// line "..i end
    lines[46]="const std::unordered_map<int, int> payment_methods_adapters = {"
    lines[62]="    {1, 2},"
    lines[63]="};"
    local diff="--- a/file\n+++ b/file\n@@ -18 +18 @@\n-// old\n+// line 18\n@@ -62 +62 @@ const std::unordered_map<int, int> payment_methods_ada\n-    {1, 1},\n+    {1, 2},\n"
    s.sections={P.section(diff,table.concat(lines,"\n"),"cpp")}
    reader.expand(p,"reset")
    local function expand(dir)
      reader.expand(p,dir,(button("1:19",dir)))
    end
    assert(s.rows[button("1:19","up")].signature)
    expand("up")
    local divider=s.rows[button("1:19","up")]
    assert(not divider.signature and not divider.text:find("payment_methods"))
    expand("up")
    expand("up")
    local function check()
      local seen=false
      for _,r in ipairs(s.rows) do
        assert(r.key~="1:19" and not r.signature)
        if r.new==46 then seen=true end
        if r.new and r.new>=19 and r.new<=46 then assert(not r.heading) end
        if r.new==47 then assert(r.heading:find("payment_methods")) end
      end
      assert(seen)
    end
    check()
    reader.expand(p,"reset")
    expand("down")
    assert(s.rows[button("1:19","up")].signature)
    expand("down")
    assert(not s.rows[button("1:19","up")].signature)
    expand("up")
    check()
    -- A deletion uses old line numbers. An earlier insertion shifts the
    -- declaration from line 21 to line 22, just inside the first expansion.
    local body={ "// added" }
    for i=2,21 do body[i]="// context" end
    body[22]="void Run() {"
    for i=23,41 do body[i]="    Work();" end
    body[42]="}"
    local removed="--- a/file\n+++ b/file\n@@ -0,0 +1 @@\n+// added\n@@ -41,2 +42 @@\n-    Stop();\n }\n"
    s.sections={P.section(removed,table.concat(body,"\n"),"cpp")}
    reader.expand(p,"reset")
    local k="1:2"
    assert(s.rows[button(k,"up")].signature)
    reader.expand(p,"up",(button(k,"up")))
    local at=button(k,"up")
    assert(not s.rows[at].signature and s.rows[at+1].new==22)
    assert(not s.rows[at+1].heading and s.rows[at+2].heading=="void Run() {")
    s.sections=saved
    reader.expand(p,"reset")
  ]=])
  key("]h")
  wait("pos()==s.jumps[1]")
  key("2]h")
  wait("pos()==s.jumps[3]")
  key("[h")
  wait("pos()==s.jumps[2]")
  lua([=[api.nvim_win_set_cursor(s.win,{button('1:37','up'),0})]=])
  key("J")
  wait("#s.rows==before+20 and s.rows[pos()].count==9")
  key("K")
  wait("#s.rows==before+28")
  lua([=[
    local prev
    for _,r in ipairs(s.rows) do
      if r.new and not r.staged and r.new<=78 then
        assert(not prev or r.new==prev+1,tostring(r.new))
        prev=r.new
      end
    end
    assert(prev==78)
  ]=])
  key("zM")
  wait("#s.rows==before")
  lua([=[api.nvim_win_set_cursor(s.win,{button('1:79','up'),0})]=])
  key("K")
  wait("#s.rows==before+2 and not button('1:79','up')")
  lua([=[api.nvim_win_set_cursor(s.win,{button('1:95','down'),0})]=])
  key("J")
  wait("s.rows[pos()].count==20 and s.state.gaps['1:95'].down==20")
  key("K")
  wait("s.rows[pos()].count==20 and s.state.gaps['1:95'].up==20")
  key("J")
  wait("not button('1:95','up') and #s.rows==before+61")
  key("zMgg")
  wait("pos()==1 and #s.rows==before")
  -- Real mouse input exercises the virtual buttons while the tree has focus.
  key("<C-w>h")
  wait("api.nvim_get_current_win()==p.list.win.win")
  local function click(id, dir)
    local pt = lua(
      [=[
      local row,b=button(...)
      local p=fn.screenpos(s.win,row,1)
      return {p.row,fn.getwininfo(s.win)[1].wincol+b.first}
    ]=],
      id,
      dir
    )
    assert(pt[1] > 0, vim.inspect(pt))
    for _, action in ipairs({ "press", "release" }) do
      rpc("nvim_input_mouse", "left", action, "", 0, pt[1] - 1, pt[2] - 1)
    end
  end
  click("1:37", "up")
  wait("#s.rows==before+20 and s.state.gaps['1:37'].up==20")
  click("1:37", "down")
  wait("#s.rows==before+28 and api.nvim_get_current_win()==p.list.win.win")
  key("<C-w>l")
  wait("api.nvim_get_current_win()==s.win")
  key("20Gzt")
  wait("pos()==20 and p.preview.title:find('Convert',1,true)")
  key("<Esc>")
  wait("api.nvim_get_current_win()==p.list.win.win")
  lua([=[choose("other")]=])
  wait("loaded('other')")
  lua([=[choose("src/example.cpp")]=])
  wait("loaded('src/example.cpp') and pos()==20 and #s.rows==before+28")
  key("<C-w>l")
  wait("api.nvim_get_current_win()==s.win")
  key("c")
  wait("p.changes_review:count(s.item)==1")
  key("gg]ho")
  wait("p.closed and fn.line('.')==30 and fn.expand('%:t')=='example.cpp'")
  lua([=[
    local P=require("config.changes_patch")
    local gone=P.section("--- a/test.cpp\n+++ /dev/null\n@@ -1,3 +0,0 @@\n-void Gone() {\n-    return;\n-}\n","", "cpp")
    assert(gone.hunks[1].label=="void Gone() {",vim.inspect(gone))
    local patch=P.section("--- a/file\n+++ b/file\n@@ -2 +2,2 @@ demo\n+new\n old\n","before\nnew\nold\n","")
    assert(patch.hunks[1].label=="demo")
    assert(P.working_line(patch,2)==3 and P.working_line(patch,1)==1)
    assert(vim.v.errmsg=="",vim.v.errmsg)
  ]=])
end
local ok, err = xpcall(run, debug.traceback)
fn.jobstop(child)
fn.delete(tmp, "rf")
assert(ok, err)
print("Changes preview navigation, context, mouse and signatures verified")
