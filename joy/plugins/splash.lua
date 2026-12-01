-- splash: a prettier start screen, mounted over joy's own (replace = "splash").
-- Each item closes it and runs what joy's own item runs. A finder closed
-- without a choice leaves joy's own screen up: :Splash brings this one back.

local ID = "pretty-splash"

local function exec(cmd) return function() joy.editor.exec(cmd) end end

-- A second buffer ends joy's start screen; the empty one under it goes once
-- joy has seen both.
local function new_file()
  local e = joy.editor.get()
  joy.window.set_buffer(e.window, joy.buffer.create())
  joy.timer.after(100, function() pcall(joy.buffer.close, e.buffer) end)
end

local menu = {
  { utf8.char(0xf002), "Find File", "f", exec("files") },
  { utf8.char(0xf15b), "New File", "n", new_file },
  { utf8.char(0xf0f6), "Find Text", "g", exec("grep") },
  { utf8.char(0xf1da), "Recent Files", "r", exec("recent") },
  { utf8.char(0xf07b), "Projects", "p", exec("project") },
  { utf8.char(0xf021), "Restore Session", "s", function() joy.editor.exec("project " .. joy.editor.get().cwd) end, session = true },
  { utf8.char(0xf013), "Config", "c", function() joy.buffer.open(joy.fs.join(joy.editor.get().dirs.config, "config.toml")) end },
  { utf8.char(0xf02d), "Docs", "h", exec("help") },
  { utf8.char(0xf08b), "Quit", "q", exec("qa") },
}

local function fg(styles, role, fallback)
  local s = styles[role]
  return s and s.fg ~= "" and s.fg or fallback
end

local function has_session(cwd, data)
  local ok, raw = pcall(joy.fs.read, joy.fs.join(data, "sessions", joy.util.sha256(cwd):sub(1, 16) .. ".json"))
  if not ok or not raw then return false end
  local s
  ok, s = pcall(joy.json.decode, raw)
  return ok and type(s) == "table" and ((s.files and #s.files > 0) or s.layout ~= nil)
end

local function git_branch(cwd)
  local dir = cwd
  while dir and dir ~= "" do
    local head = joy.fs.join(dir, ".git", "HEAD")
    if joy.fs.exists(head) then
      local ok, text = pcall(joy.fs.read, head)
      return ok and text:match("ref: refs/heads/(%S+)") or nil
    end
    local parent = joy.fs.dirname(dir)
    if parent == dir then return nil end
    dir = parent
  end
end

local function greeting()
  local h = tonumber(os.date("%H"))
  if h < 5 then return "Burning the midnight oil" end
  if h < 12 then return "Good morning" end
  if h < 18 then return "Good afternoon" end
  return "Good evening"
end

-- Builds the whole screen as one string: spans can't hold newlines, so each
-- row is rendered on its own and the rows are joined.
local function render(m)
  local theme = joy.theme.get()
  local st = theme.styles
  local bg = theme.background and st.background and st.background.bg ~= "" and st.background.bg or nil
  local accent = fg(st, "function", "#6b50ff")
  local dim = { link = "comment", bg = bg }
  local text = { link = "text", bg = bg }

  local rows = {}
  local function row(spans, w)
    rows[#rows + 1] = { spans = spans, w = w }
  end
  local function blank() row({}, 0) end

  local hello = greeting() .. ", " .. (os.getenv("USER") or "friend")
  row({ { text = hello, style = { fg = accent, bg = bg, bold = true } } }, joy.util.width(hello))
  local date = os.date("%A, %d %B · %H:%M")
  row({ { text = date, style = dim } }, joy.util.width(date))
  blank()
  blank()

  m.hits = {}
  local label_w = 18
  for i, item in ipairs(m.items) do
    local sel = i == m.cursor
    local pointer = sel and "▌ " or "  "
    local label = item[2] .. (" "):rep(label_w - joy.util.width(item[2]))
    local key = " " .. item[3] .. " "
    local style = sel and { fg = accent, bg = bg, bold = true } or text
    row({
      { text = pointer, style = { fg = accent, bg = bg } },
      { text = item[1] .. "  ", style = { fg = sel and accent or fg(st, "comment", ""), bg = bg } },
      { text = label, style = style },
      { text = key, style = sel and { fg = bg or "#000000", bg = accent, bold = true } or { link = "comment", bg = bg, reverse = true } },
    }, 2 + joy.util.width(item[1]) + 2 + label_w + joy.util.width(key))
    m.hits[#rows] = i
  end
  blank()
  blank()

  local foot = m.where
  if m.branch then foot = foot .. "  " .. utf8.char(0xe725) .. " " .. m.branch end
  row({ { text = foot, style = dim } }, joy.util.width(foot))
  local hint = "j/k move · enter open · or press a key"
  row({ { text = hint, style = { link = "comment", bg = bg, italic = true } } }, joy.util.width(hint))

  -- Center the block, and pad every row so the background fills the screen.
  local W, H = m.width, m.height
  local menu_w = 2 + 1 + 2 + label_w + 3
  local top = math.max(math.floor((H - #rows) / 2), 0)
  local out = {}
  local pad = function(n) return n > 0 and { text = (" "):rep(n), style = { bg = bg } } or nil end
  for y = 1, H do
    local r = rows[y - top]
    local spans = {}
    local used = 0
    if r then
      -- Menu rows share one left edge; the rest center on their own.
      local w = m.hits[y - top] and menu_w or r.w
      local left = math.max(math.floor((W - w) / 2), 0)
      spans[#spans + 1] = pad(left)
      for _, s in ipairs(r.spans) do spans[#spans + 1] = s end
      used = left + r.w
    end
    spans[#spans + 1] = pad(W - used)
    out[y] = #spans > 0 and joy.ui.render(spans) or ""
  end
  m.frame = table.concat(out, "\n")
  return m
end

-- Closes this screen, then runs the item: a task may wait, update can't.
local function run(m, item)
  joy.timer.after(0, function()
    joy.ui.close(ID)
    local ok, err = pcall(item[4])
    if not ok then joy.ui.notify(tostring(err), { level = "error" }) end
  end)
  return m, nil
end

local function model(state)
  return {
    init = function() return render(state), nil end,
    update = function(m, msg)
      if msg.type == "resize" then
        m.width, m.height = msg.width, msg.height
        return render(m), nil
      end
      if msg.type ~= "key" then return m, nil end
      local k = msg.key
      if k == "down" or k == "j" or k == "tab" then
        m.cursor = m.cursor % #m.items + 1
        return render(m), nil
      end
      if k == "up" or k == "k" or k == "shift+tab" then
        m.cursor = (m.cursor - 2) % #m.items + 1
        return render(m), nil
      end
      if k == "enter" or k == "l" then return run(m, m.items[m.cursor]) end
      for _, item in ipairs(m.items) do
        if item[3] == k then return run(m, item) end
      end
      return m, nil
    end,
    view = function(m) return m.frame end,
  }
end

local function mount()
  local e = joy.editor.get()
  local items = {}
  local session = has_session(e.cwd, e.dirs.data)
  for _, item in ipairs(menu) do
    if not item.session or session then items[#items + 1] = item end
  end
  local home = os.getenv("HOME") or ""
  local where = e.cwd
  if home ~= "" and where:sub(1, #home) == home then where = "~" .. where:sub(#home + 1) end
  joy.ui.mount(ID, model({
    items = items, cursor = 1, width = e.width, height = e.height, hits = {},
    where = where, branch = git_branch(e.cwd),
  }), { replace = "splash" })
end

-- joy shows its start screen when it starts without a file to open; plugins'
-- unlisted buffers (oil's) don't count, as they don't for joy.
local function splash_wanted()
  for _, b in ipairs(joy.buffer.list()) do
    if b.path ~= "" and not b.unlisted then return false end
  end
  for _, arg in ipairs(joy.editor.get().args) do
    local st = joy.fs.stat(arg)
    if not (st and st.type == "directory") then return false end
  end
  return true
end

joy.on("ready", function()
  if splash_wanted() then mount() end
end)

joy.command.set("Splash", mount, { desc = "Show the pretty start screen" })
