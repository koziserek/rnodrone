-- RNode tool: the Messages page. Inbox, reading, choosing a recipient,
-- writing a message with the rotary encoder, and fetching messages left
-- at a propagation node. No EdgeTX globals are used; see app.lua.
--
-- Messages are LXMF messages of up to MAX_TEXT bytes of text. The module
-- holds the inbox, the list of peers and the propagation nodes; this page
-- only shows them.

local Msg = {}
Msg.__index = Msg

Msg.MAX_TEXT = 1000           -- LXMF_SEND_LONG_MAX in the module firmware
Msg.MAX_SINGLE = 287          -- LXMF_SEND_CONTENT_MAX: longer text goes over a link
Msg.REFRESH_MS = 5000
Msg.WRAP = 36                 -- characters per line when showing a message
Msg.SENT_KEPT = 8             -- sent messages whose outcome is still awaited
Msg.LIST_ROWS = 6             -- inbox rows on screen

local FLAG_VERIFIED, FLAG_UNKNOWN, FLAG_READ, FLAG_TRUNCATED = 0x01, 0x02, 0x04, 0x08
local NODE_SELECTED, NODE_HEARD = 0x01, 0x02
-- Outcome of a sent message (LXMF_SENT_*) and of a fetch (LXMF_SYNC_*)
local SENT_FAILED, SENT_DELIVERED, SENT_UNCONFIRMED = 0, 1, 2
local SYNC_DONE, SYNC_DENIED = 0, 2
-- The module remembers identities and routes only in standalone mode
Msg.NEEDS_STARTUP = "Save start-up settings and restart the module first"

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
  self.view = "list"          -- list, read, peers, write, nodes
  self.inbox = {}             -- { id, flags, from (hash key), fromBytes, time, len }
  self.peers = {}             -- { key, bytes, name }
  self.nodes = {}             -- propagation nodes: { key, bytes, name, selected, heard }
  self.sent = {}              -- tag -> { name, long }, for messages whose outcome is awaited
  self.sentTags = {}          -- those tags, oldest first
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
    -- Outcome of a sent message: outcome, tag
    local entry = self.sent[data[3] or 0]
    local name = entry and entry.name or "recipient"
    if entry then
      self.sent[data[3]] = nil
      for i, tag in ipairs(self.sentTags) do
        if tag == data[3] then table.remove(self.sentTags, i); break end
      end
    end
    if data[2] == SENT_DELIVERED then self.app.note = "Delivered to " .. name
    elseif data[2] == SENT_UNCONFIRMED then self.app.note = "No confirmation from " .. name
    else self.app.note = "Not delivered to " .. name end
  elseif data[1] == 0x03 then
    -- A fetch from the propagation node ended: outcome, fetched, left at the node
    local fetched, left = data[3] or 0, data[4] or 0
    if data[2] == SYNC_DONE then
      if fetched > 0 then
        self.app.note = "Fetched " .. fetched .. (left > 0 and (", " .. left .. " left at the node") or "")
      elseif left > 0 then
        self.app.note = left .. " at the node, too large to fetch"
      else
        self.app.note = "Nothing waiting at the node"
      end
    elseif data[2] == SYNC_DENIED then
      self.app.note = "The node refuses this module"
    else
      self.app.note = "Fetch failed"
    end
    self.dirty = true
  end
end

function Msg:nodeName(node)
  return node.name or (string.sub(node.key, 1, 8) .. "...")
end

function Msg:chosenNode()
  for _, n in ipairs(self.nodes) do if n.selected then return n end end
  return nil
end

-- Remember a sent message until the module reports what became of it
function Msg:remember(tag, name, long)
  if not self.sent[tag] then
    self.sentTags[#self.sentTags + 1] = tag
    if #self.sentTags > Msg.SENT_KEPT then self.sent[table.remove(self.sentTags, 1)] = nil end
  end
  self.sent[tag] = { name = name, long = long }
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

function Msg:fetchNodes()
  local M, app = self.app.M, self.app
  return app.link:request(M.OP_PN_LIST, {}, function(status, d)
    if status ~= M.OK or #d < 1 then return end
    local nodes, i = {}, 2
    for _ = 1, d[1] do
      if i + 17 > #d then break end
      local key, bytes = Msg.hashKey(d, i + 1), {}
      for k = i + 1, i + 16 do bytes[#bytes + 1] = d[k] end
      local n = d[i + 17]
      nodes[#nodes + 1] = { key = key, bytes = bytes, name = n > 0 and printable(d, i + 18, i + 17 + n) or nil,
                            selected = d[i] & NODE_SELECTED ~= 0, heard = d[i] & NODE_HEARD ~= 0 }
      i = i + 18 + n
    end
    self.nodes = nodes
    if self.view == "nodes" and self.focus > #nodes + 1 then self.focus = #nodes + 1 end
  end)
end

function Msg:chooseNode(node)
  local M, app = self.app.M, self.app
  app.note = nil
  app:submit(M.OP_PN_SET, node.bytes, function(status)
    if status == M.OK then
      app.note = "Fetching from " .. self:nodeName(node) .. " from now on"
      for _, n in ipairs(self.nodes) do n.selected = (n.key == node.key) end
    elseif status then
      app.note = "Module refused (" .. status .. ")"
    else
      app.note = "No answer from module"
    end
    self.nodesAt = nil
  end)
end

function Msg:fetch()
  local M, app = self.app.M, self.app
  local node = self:chosenNode()
  if not node then app.note = "Choose a node first"; return end
  app.note = "Asking..."
  app:submit(M.OP_MSG_FETCH, {}, function(status)
    if status == M.OK then
      app.note = "Fetching from " .. self:nodeName(node) .. "..."
      self.view, self.focus = "list", 2
    elseif status == M.ERR_NOT_FOUND then
      app.note = "Node not reachable yet, try again later"
    elseif status == M.ERR_REFUSED then
      app.note = "The radio is off (see the Radio page)"
    elseif status == M.ERR_BUSY then
      app.note = "Busy with another transfer"
    elseif status == M.ERR_NO_TRANSPORT then
      app:needsStartup(Msg.NEEDS_STARTUP)
    elseif status == M.ERR_BAD_ARG then
      app.note = "Choose a node first"
    elseif status then
      app.note = "Module refused (" .. status .. ")"
    else
      app.note = "No answer from module"
    end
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
    if self.view == "list" and self.focus > #inbox + 2 then self.focus = #inbox + 2 end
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
  app:submit(M.OP_MSG_SEND, data, function(status, d)
    if status == M.OK then
      local name = self:senderName(self.to.key)
      local long = #self.text > Msg.MAX_SINGLE
      -- The module reports later, under this tag, whether the recipient confirmed it
      if d and d[1] then self:remember(d[1], name, long) end
      if long then
        app.note = "Sending to " .. name .. "..."     -- over a link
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
      app.note = "Busy with another transfer"
    elseif status == M.ERR_NO_TRANSPORT then
      app:needsStartup(Msg.NEEDS_STARTUP)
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
    elseif status == M.ERR_NO_TRANSPORT then app:needsStartup(Msg.NEEDS_STARTUP)
    else app.note = "Announce failed" end
  end)
end

-- Called once per run while the link is idle. Returns true if a request
-- was started.
function Msg:tick(now)
  if self.view == "write" then return false end   -- do not hold up typing
  if self.view == "nodes" then
    -- Only the node list matters here
    if self.nodesAt and now - self.nodesAt < Msg.REFRESH_MS then return false end
    self.nodesAt = now
    return self:fetchNodes()
  end
  if not self.dirty and self.refreshAt and now - self.refreshAt < Msg.REFRESH_MS then return false end
  if self.step == "inbox" then
    self.step = nil
    self.dirty = false
    self.refreshAt = now
    return self:fetchInbox()
  end
  if self.step == "nodes" then
    self.step = "inbox"
    return self:fetchNodes()
  end
  self.step = "nodes"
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
      self.focus = math.max(1, math.min(#self.inbox + 2, self.focus + step))
    elseif event == c.ENTER then
      if self.focus == 1 then self.view, self.focus = "peers", 1
      elseif self.focus == 2 then self.view, self.focus, self.nodesAt = "nodes", 1, nil
      else self:openMessage(self.inbox[self.focus - 2]) end
    else
      return false
    end
    return true
  end

  if self.view == "nodes" then
    if step ~= 0 then
      self.focus = math.max(1, math.min(#self.nodes + 1, self.focus + step))
    elseif event == c.ENTER then
      if self.focus == 1 then self:fetch()
      else self:chooseNode(self.nodes[self.focus - 1]) end
    elseif event == c.EXIT then
      self.view, self.focus = "list", 2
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
    local node = self:chosenNode()
    line(36, "[ New message ]", self.focus == 1)
    line(60, node and ("[ Fetch from " .. self:nodeName(node) .. " ]") or "[ Fetch from a node ]", self.focus == 2)
    if #self.inbox == 0 then line(88, "No messages", false, c.DIM) end
    -- Scroll so that the focused message stays on screen
    local first = math.max(1, math.min(self.focus - 2, #self.inbox) - Msg.LIST_ROWS + 1)
    for i = first, math.min(#self.inbox, first + Msg.LIST_ROWS - 1) do
      local e = self.inbox[i]
      local mark = (e.flags & FLAG_READ == 0) and "* " or "  "
      line(84 + (i - first) * 24, mark .. self:senderName(e.from) .. "  (" .. e.len .. ")", self.focus == i + 2)
    end

  elseif self.view == "nodes" then
    line(36, "[ Fetch messages ]", self.focus == 1)
    if #self.nodes == 0 then line(64, "No propagation node heard yet", false, c.DIM) end
    for i, n in ipairs(self.nodes) do
      if i > 6 then break end
      line(36 + i * 24, (n.selected and "> " or "  ") .. self:nodeName(n) .. (n.heard and "" or "  (not heard)"), self.focus == i + 1)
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
