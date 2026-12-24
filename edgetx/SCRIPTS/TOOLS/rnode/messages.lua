-- RNode tool: the Messages page. Inbox, reading, choosing a recipient and
-- writing a message with the rotary encoder. No EdgeTX globals are used;
-- see app.lua.
--
-- Messages are LXMF messages sent as a single packet, so the text is
-- limited to MAX_TEXT bytes. The module keeps the inbox and the list of
-- peers in RAM only.

local Msg = {}
Msg.__index = Msg

Msg.MAX_TEXT = 1000           -- LXMF_SEND_LONG_MAX in the module firmware
Msg.MAX_SINGLE = 287          -- LXMF_SEND_CONTENT_MAX: longer text goes over a link
Msg.REFRESH_MS = 5000
Msg.WRAP = 36                 -- characters per line when showing a message

local FLAG_VERIFIED, FLAG_UNKNOWN, FLAG_READ, FLAG_TRUNCATED = 0x01, 0x02, 0x04, 0x08

-- Character wheel for writing. The first three entries are actions.
local SEND, DEL = "\1", "\2"
local WHEEL = { SEND, DEL, " " }
-- EdgeTX's Lua has no string methods: write string.sub(text, 1, 2), never the
-- method form with a colon. tests/run_tests.sh refuses the method form.
for ch in string.gmatch("abcdefghijklmnopqrstuvwxyz0123456789.,?!-':/()@ABCDEFGHIJKLMNOPQRSTUVWXYZ", ".") do
  WHEEL[#WHEEL + 1] = ch
end
local WHEEL_START = 4         -- "a"
Msg.WHEEL = WHEEL

local function wheelLabel(item)
  if item == SEND then return "[send]" end
  if item == DEL then return "[delete]" end
  if item == " " then return "[space]" end
  return item
end

-- Printable ASCII only: the radio's fonts do not cover UTF-8
local function printable(bytes, first, last)
  local parts = {}
  for i = first, last do
    local b = bytes[i]
    parts[#parts + 1] = (b >= 32 and b < 127) and string.char(b) or (b == 10 and "\n" or "?")
  end
  return table.concat(parts)
end

function Msg.hashKey(bytes, first)
  local parts = {}
  for i = first, first + 15 do parts[#parts + 1] = string.format("%02x", bytes[i]) end
  return table.concat(parts)
end

-- Break text into lines of at most `width` characters, at spaces if possible
function Msg.wrap(text, width)
  local lines = {}
  for para in string.gmatch(text .. "\n", "(.-)\n") do
    while #para > width do
      local cut = width
      for i = width + 1, 2, -1 do
        if string.sub(para, i, i) == " " then cut = i - 1; break end
      end
      lines[#lines + 1] = string.sub(para, 1, cut)
      para = string.gsub(string.sub(para, cut + 1), "^ ", "")
    end
    lines[#lines + 1] = para
  end
  return lines
end

function Msg.new(app)
  local self = setmetatable({}, Msg)
  self.app = app
  self.view = "list"          -- list, read, peers, write
  self.inbox = {}             -- { id, flags, from (hash key), fromBytes, time, len }
  self.peers = {}             -- { key, bytes, name }
  self.names = {}             -- hash key -> name
  self.unread = 0
  self.focus = 1
  self.refreshAt = nil
  self.dirty = true           -- lists need fetching
  self.open = nil             -- message being read
  self.to = nil               -- recipient of the message being written
  self.text = ""
  self.wheel = WHEEL_START
  return self
end

function Msg:senderName(key)
  return self.names[key] or (string.sub(key, 1, 8) .. "...")
end

-- A notification from the module
function Msg:notify(data)
  if data[1] == 0x01 then
    self.unread = data[2] or 0
    self.dirty = true
  elseif data[1] == 0x02 then
    -- Outcome of the long message on its way
    local name = self.pendingTo or "recipient"
    self.pendingTo = nil
    self.app.note = (data[2] == 1 and "Delivered to " or "Not delivered to ") .. name
  end
end

-- ---- Requests -----------------------------------------------------------------

function Msg:fetchPeers()
  local M, app = self.app.M, self.app
  return app.link:request(M.OP_PEER_LIST, {}, function(status, d)
    if status ~= M.OK or #d < 1 then return end
    local peers, i = {}, 2
    for _ = 1, d[1] do
      if i + 16 > #d then break end
      local key, bytes = Msg.hashKey(d, i), {}
      for k = i, i + 15 do bytes[#bytes + 1] = d[k] end
      local n = d[i + 16]
      local name = n > 0 and printable(d, i + 17, i + 16 + n) or nil
      peers[#peers + 1] = { key = key, bytes = bytes, name = name }
      if name then self.names[key] = name end
      i = i + 17 + n
    end
    self.peers = peers
  end)
end

function Msg:fetchInbox()
  local M, app = self.app.M, self.app
  return app.link:request(M.OP_MSG_LIST, {}, function(status, d)
    if status ~= M.OK or #d < 1 then return end
    local inbox, unread = {}, 0
    for k = 0, d[1] - 1 do
      local i = 2 + k * 24
      if i + 23 > #d then break end
      local bytes = {}
      for j = i + 2, i + 17 do bytes[#bytes + 1] = d[j] end
      local e = { id = d[i], flags = d[i + 1], from = Msg.hashKey(d, i + 2), fromBytes = bytes,
                  time = M.u32(d, i + 18), len = (d[i + 22] << 8) | d[i + 23] }
      if e.flags & FLAG_READ == 0 then unread = unread + 1 end
      inbox[#inbox + 1] = e
    end
    self.inbox, self.unread = inbox, unread
    if self.focus > #inbox + 1 then self.focus = #inbox + 1 end
  end)
end

function Msg:openMessage(entry)
  local M, app = self.app.M, self.app
  app.note = nil
  app:submit(M.OP_MSG_GET, { entry.id }, function(status, d)
    if status ~= M.OK or #d < 21 then
      app.note = "Message is no longer in the module"
      self.dirty = true
      return
    end
    self.open = { from = entry.from, fromBytes = entry.fromBytes, flags = d[1],
                  lines = Msg.wrap(printable(d, 22, #d), Msg.WRAP) }
    self.view = "read"
    self.dirty = true       -- it is read now
  end)
end

function Msg:send()
  local M, app = self.app.M, self.app
  if #self.text == 0 then app.note = "Nothing to send"; return end
  local data = {}
  for i = 1, 16 do data[i] = self.to.bytes[i] end
  for _, b in ipairs(M.be32(app.link.io.time())) do data[#data + 1] = b end
  for _, b in ipairs(M.bytes(self.text)) do data[#data + 1] = b end
  app.note = "Sending..."
  app:submit(M.OP_MSG_SEND, data, function(status)
    if status == M.OK then
      local name = self:senderName(self.to.key)
      if #self.text > Msg.MAX_SINGLE then
        -- Over a link: the module reports the outcome later
        self.pendingTo = name
        app.note = "Sending to " .. name .. "..."
      else
        app.note = "Sent to " .. name
      end
      self.text, self.wheel, self.view, self.focus = "", WHEEL_START, "list", 1
    elseif status == M.ERR_NOT_FOUND then
      app.note = "Recipient not reachable yet, try again later"
    elseif status == M.ERR_REFUSED then
      app.note = "The radio is off (see the Radio page)"
    elseif status == M.ERR_TOO_LARGE then
      app.note = "Message too long"
    elseif status == M.ERR_BUSY then
      app.note = "Still sending the previous long message"
    elseif status then
      app.note = "Module refused (" .. status .. ")"
    else
      app.note = "No answer from module"
    end
  end)
end

function Msg:announce()
  local M, app = self.app.M, self.app
  app.note = "Announcing..."
  app:submit(M.OP_ANNOUNCE, {}, function(status)
    if status == M.OK then app.note = "Announced"
    elseif status == M.ERR_REFUSED then app.note = "The radio is off (see the Radio page)"
    else app.note = "Announce failed" end
  end)
end

-- Called once per run while the link is idle. Returns true if a request
-- was started.
function Msg:tick(now)
  if self.view == "write" then return false end   -- do not hold up typing
  if not self.dirty and self.refreshAt and now - self.refreshAt < Msg.REFRESH_MS then return false end
  if self.step == "inbox" then
    self.step = nil
    self.dirty = false
    self.refreshAt = now
    return self:fetchInbox()
  end
  self.step = "inbox"
  return self:fetchPeers()
end

-- ---- Events -------------------------------------------------------------------

-- Returns true if the event was used. EXIT in the list view is not used,
-- so the tool closes.
function Msg:handle(event)
  local c, app = self.app.c, self.app
  local step = event == c.NEXT and 1 or (event == c.PREV and -1 or 0)

  if self.view == "list" then
    if step ~= 0 then
      self.focus = math.max(1, math.min(#self.inbox + 1, self.focus + step))
    elseif event == c.ENTER then
      if self.focus == 1 then self.view, self.focus = "peers", 1
      else self:openMessage(self.inbox[self.focus - 1]) end
    else
      return false
    end
    return true
  end

  if self.view == "read" then
    if event == c.ENTER then
      -- Reply
      self.to = { key = self.open.from, bytes = self.open.fromBytes }
      self.view, self.text, self.wheel = "write", "", WHEEL_START
    elseif event == c.EXIT then
      self.view = "list"
    end
    return true
  end

  if self.view == "peers" then
    if step ~= 0 then
      self.focus = math.max(1, math.min(#self.peers + 1, self.focus + step))
    elseif event == c.ENTER then
      if self.focus == 1 then self:announce()
      else
        self.to = self.peers[self.focus - 1]
        self.view, self.text, self.wheel = "write", "", WHEEL_START
      end
    elseif event == c.EXIT then
      self.view, self.focus = "list", 1
    end
    return true
  end

  -- write
  if step ~= 0 then
    self.wheel = (self.wheel - 1 + step) % #WHEEL + 1
  elseif event == c.ENTER then
    local item = WHEEL[self.wheel]
    if item == SEND then self:send()
    elseif item == DEL then self.text = string.sub(self.text, 1, -2)
    elseif #self.text < Msg.MAX_TEXT then self.text = self.text .. item
    else app.note = "Message is full" end
  elseif event == c.EXIT then
    self.view, self.focus = "list", 1
    app.note = nil
  end
  return true
end

-- True while the page keys should not change the page
function Msg:captures()
  return self.view == "write"
end

-- ---- Drawing --------------------------------------------------------------------

function Msg:draw()
  local lcd, c = self.app.lcd, self.app.c
  local function line(y, text, focused, colour)
    lcd.drawText(10, y, text, (focused and c.INVERS or 0) | (colour or c.TEXT))
  end

  if self.view == "list" then
    line(36, "[ New message ]", self.focus == 1)
    if #self.inbox == 0 then line(64, "No messages", false, c.DIM) end
    for i, e in ipairs(self.inbox) do
      if i > 7 then break end
      local mark = (e.flags & FLAG_READ == 0) and "* " or "  "
      line(36 + i * 24, mark .. self:senderName(e.from) .. "  (" .. e.len .. ")", self.focus == i + 1)
    end

  elseif self.view == "read" then
    local m = self.open
    local trust = (m.flags & FLAG_VERIFIED ~= 0) and "verified" or "sender not verified"
    line(36, "From " .. self:senderName(m.from) .. "  (" .. trust .. ")", false, (m.flags & FLAG_VERIFIED ~= 0) and c.TEXT or c.WARN)
    for i, text in ipairs(m.lines) do
      if i > 8 then break end
      lcd.drawText(10, 40 + i * 20, text, c.SMLSIZE | c.TEXT)
    end
    if m.flags & FLAG_TRUNCATED ~= 0 then lcd.drawText(10, 204, "(cut short)", c.SMLSIZE | c.DIM) end

  elseif self.view == "peers" then
    line(36, "[ Announce this node ]", self.focus == 1)
    if #self.peers == 0 then line(64, "No one heard yet", false, c.DIM) end
    for i, p in ipairs(self.peers) do
      if i > 7 then break end
      line(36 + i * 24, self:senderName(p.key), self.focus == i + 1)
    end

  else
    line(36, "To " .. self:senderName(self.to.key) .. "   " .. #self.text .. "/" .. Msg.MAX_TEXT ..
      (#self.text > Msg.MAX_SINGLE and "  long" or ""))
    local lines = Msg.wrap(self.text .. "_", Msg.WRAP)
    local first = math.max(1, #lines - 5)
    for i = first, #lines do
      lcd.drawText(10, 60 + (i - first) * 20, lines[i], c.SMLSIZE | c.TEXT)
    end
    line(186, wheelLabel(WHEEL[self.wheel]), true)
  end
end

return Msg
