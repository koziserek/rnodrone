-- Radio-bay link, radio side: talks to an RNode module in the external bay
-- over CRSF frames (see docs/05-radio-bay-link.md).
--
-- This file contains no EdgeTX calls. The caller supplies an `io` table:
--   io.push(command, bytes)  -> true if queued, false if busy, nil if there
--                               is no CRSF module (crossfireTelemetryPush)
--   io.pop()                 -> command, bytes or nil (crossfireTelemetryPop)
--   io.now()                 -> time in milliseconds
-- so the same code runs in the radio and in the host tests.
--
-- EdgeTX builds Lua with 32 bit integers and 32 bit floats: values such as
-- a frequency in Hz must stay integers and never pass through a float.

local M = {}

M.FRAME_TYPE     = 0x72
M.ADDR_RADIO     = 0xEA
M.ADDR_MODULE    = 0xEE
M.FRAG_DATA_MAX  = 55
M.MSG_MAX        = 1024
M.FRAG_LAST      = 0x80
M.RESPONSE       = 0x80

M.OP_HELLO      = 0x01
M.OP_KISS       = 0x10
M.OP_GET_IDENT  = 0x30
M.OP_SET_NAME   = 0x31
M.OP_ANNOUNCE   = 0x32
M.OP_PEER_LIST  = 0x40
M.OP_PN_LIST    = 0x44
M.OP_PN_SET     = 0x45
M.OP_MSG_SEND   = 0x50
M.OP_MSG_LIST   = 0x51
M.OP_MSG_GET    = 0x52
M.OP_MSG_DELETE = 0x53
M.OP_MSG_FETCH  = 0x54
M.OP_NOTIFY     = 0x7F

M.OK              = 0x00
M.ERR_UNKNOWN_OP  = 0x01
M.ERR_BAD_ARG     = 0x02
M.ERR_BUSY        = 0x03
M.ERR_TOO_LARGE   = 0x04
M.ERR_NOT_FOUND   = 0x05
M.ERR_REFUSED     = 0x06
M.ERR_NO_TRANSPORT = 0x07

-- RNode KISS commands used by the tool
M.CMD_FREQUENCY   = 0x01
M.CMD_BANDWIDTH   = 0x02
M.CMD_TXPOWER     = 0x03
M.CMD_SF          = 0x04
M.CMD_CR          = 0x05
M.CMD_RADIO_STATE = 0x06
M.CMD_LT_ALOCK    = 0x0C
M.CMD_STAT_RSSI   = 0x23
M.CMD_STAT_SNR    = 0x24
M.CMD_STAT_CHTM   = 0x25
M.CMD_FW_VERSION  = 0x50
M.CMD_CONF_SAVE   = 0x53
M.CMD_CONF_DELETE = 0x54
M.CMD_ERROR       = 0x90

local FEND, FESC, TFEND, TFESC = 0xC0, 0xDB, 0xDC, 0xDD

-- Timing. A request is repeated with the same transaction id, so the
-- module answers a repeat from its stored reply instead of acting twice.
M.REPLY_TIMEOUT_MS = 1500
M.MAX_ATTEMPTS     = 4

-- ---- Byte helpers -------------------------------------------------------

-- 32 bit big endian, as RNode sends frequency and bandwidth
function M.be32(n)
  return { (n >> 24) & 0xFF, (n >> 16) & 0xFF, (n >> 8) & 0xFF, n & 0xFF }
end

function M.u32(b, i)
  i = i or 1
  if #b < i + 3 then return nil end
  return (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]
end

function M.bytes(s)
  local t = {}
  for i = 1, #s do t[i] = string.byte(s, i) end
  return t
end

function M.str(b, first, last)
  local parts = {}
  for i = first or 1, last or #b do parts[#parts + 1] = string.char(b[i]) end
  return table.concat(parts)
end

-- ---- KISS -----------------------------------------------------------------

-- Append one KISS frame to the byte list `out` (created if nil).
function M.kissBuild(command, data, out)
  out = out or {}
  out[#out + 1] = FEND
  out[#out + 1] = command
  for i = 1, #(data or {}) do
    local b = data[i]
    if b == FEND then
      out[#out + 1] = FESC; out[#out + 1] = TFEND
    elseif b == FESC then
      out[#out + 1] = FESC; out[#out + 1] = TFESC
    else
      out[#out + 1] = b
    end
  end
  out[#out + 1] = FEND
  return out
end

-- Split a KISS byte stream, from index `first`, into a list of
-- { cmd = n, data = {...} }. Incomplete or malformed frames are skipped.
function M.kissParse(stream, first)
  local frames = {}
  local i, n = first or 1, #stream
  while i <= n do
    while i <= n and stream[i] ~= FEND do i = i + 1 end
    while i <= n and stream[i] == FEND do i = i + 1 end
    if i > n then break end
    local cmd = stream[i]; i = i + 1
    local data, ok, closed = {}, true, false
    while i <= n do
      local b = stream[i]; i = i + 1
      if b == FEND then closed = true; i = i - 1; break end
      if b == FESC then
        if i > n then ok = false; break end
        local e = stream[i]; i = i + 1
        if e == TFEND then b = FEND elseif e == TFESC then b = FESC else ok = false end
      end
      if ok then data[#data + 1] = b end
    end
    if not closed then break end
    if ok then frames[#frames + 1] = { cmd = cmd, data = data } end
  end
  return frames
end

-- ---- Fragments ------------------------------------------------------------

function M.fragmentCount(len)
  if len > M.MSG_MAX then return 0 end
  if len == 0 then return 1 end
  return (len + M.FRAG_DATA_MAX - 1) // M.FRAG_DATA_MAX
end

-- Payload of fragment `index` (from 0) as passed to crossfireTelemetryPush:
-- destination, origin, opcode, txn, frag, data...
function M.fragment(opcode, txn, data, index)
  local count = M.fragmentCount(#data)
  if count == 0 or index < 0 or index >= count then return nil end
  local frag = index
  if index == count - 1 then frag = frag | M.FRAG_LAST end
  local p = { M.ADDR_MODULE, M.ADDR_RADIO, opcode, txn, frag }
  local first = index * M.FRAG_DATA_MAX + 1
  local last = math.min(#data, first + M.FRAG_DATA_MAX - 1)
  for i = first, last do p[#p + 1] = data[i] end
  return p
end

-- ---- Link -----------------------------------------------------------------

local Link = {}
Link.__index = Link

function M.new(io)
  local self = setmetatable({}, Link)
  self.io = io
  self.txn = 0
  self.req = nil          -- request in progress
  self.rx = nil           -- reassembly in progress
  self.onNotify = nil     -- function(data)
  self.noModule = false   -- EdgeTX reports no CRSF module
  self.lastHeard = nil    -- time a frame last arrived from the module
  self.stats = { requests = 0, retries = 0, failures = 0, dropped = 0 }
  return self
end

function Link:busy()
  return self.req ~= nil
end

-- Start a request. `done(status, data)` is called once: status is the
-- module's status byte and data the reply bytes after it, or status nil if
-- the module did not answer. Returns false if a request is in progress or
-- the data is too long.
function Link:request(opcode, data, done)
  data = data or {}
  if self.req or M.fragmentCount(#data) == 0 then return false end
  self.txn = self.txn % 255 + 1
  self.req = {
    opcode = opcode, txn = self.txn, data = data, done = done,
    count = M.fragmentCount(#data), next = 0, attempts = 1, sentAt = nil,
  }
  self.stats.requests = self.stats.requests + 1
  return true
end

function Link:finish(status, data)
  local req = self.req
  self.req = nil
  if req and req.done then req.done(status, data) end
end

-- One received bay-link frame: bytes after the CRSF type.
function Link:receive(p)
  if #p < 5 or p[1] ~= M.ADDR_RADIO then return end
  local opcode, txn, frag = p[3], p[4], p[5]
  local index, last = frag & 0x7F, (frag & M.FRAG_LAST) ~= 0
  local chunk = #p - 5

  if index == 0 then
    if self.rx and self.rx.next > 0 then self.stats.dropped = self.stats.dropped + 1 end
    self.rx = { opcode = opcode, txn = txn, data = {}, next = 0 }
  elseif not self.rx or self.rx.next ~= index or self.rx.opcode ~= opcode or self.rx.txn ~= txn then
    if self.rx then self.stats.dropped = self.stats.dropped + 1 end
    self.rx = nil
    return
  end

  local rx = self.rx
  if #rx.data + chunk > M.MSG_MAX or (not last and chunk ~= M.FRAG_DATA_MAX) then
    self.stats.dropped = self.stats.dropped + 1
    self.rx = nil
    return
  end
  for i = 6, #p do rx.data[#rx.data + 1] = p[i] end

  -- Any fragment of the reply we are waiting for shows the module is working on it
  local req = self.req
  local ours = req and opcode == (req.opcode | M.RESPONSE) and txn == req.txn
  if ours and req.sentAt then req.sentAt = self.io.now() end

  if not last then rx.next = index + 1; return end
  self.rx = nil

  if opcode == M.OP_NOTIFY then
    if self.onNotify then self.onNotify(rx.data) end
  elseif ours and req.next >= req.count then
    local status = rx.data[1]
    local data = {}
    for i = 2, #rx.data do data[#data + 1] = rx.data[i] end
    self:finish(status, data)
  end
end

-- Call once per script run.
function Link:poll()
  local now = self.io.now()

  -- Empty EdgeTX's queue completely: it only holds about four frames
  while true do
    local command, data = self.io.pop()
    if command == nil then break end
    self.lastHeard = now
    if command == M.FRAME_TYPE and data then self:receive(data) end
  end

  local req = self.req
  if not req then return end

  if req.next < req.count then
    -- Send the next fragment; EdgeTX takes one frame per call at most
    local r = self.io.push(M.FRAME_TYPE, M.fragment(req.opcode, req.txn, req.data, req.next))
    if r == nil then
      self.noModule = true
      self.stats.failures = self.stats.failures + 1
      self:finish(nil, nil)
      return
    end
    self.noModule = false
    if r then
      req.next = req.next + 1
      if req.next == req.count then req.sentAt = now end
    end
  elseif now - req.sentAt > M.REPLY_TIMEOUT_MS then
    if req.attempts >= M.MAX_ATTEMPTS then
      self.stats.failures = self.stats.failures + 1
      self:finish(nil, nil)
    else
      req.attempts = req.attempts + 1
      req.next = 0
      req.sentAt = nil
      self.stats.retries = self.stats.retries + 1
    end
  end
end

-- True if the module was heard within the last `ms` milliseconds.
function Link:alive(ms)
  return self.lastHeard ~= nil and self.io.now() - self.lastHeard <= (ms or 3000)
end

return M
