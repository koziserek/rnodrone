-- RNode tool: pages and state. No EdgeTX globals are used here; the entry
-- script passes the link library, a link, the lcd table and a table of
-- event codes, flags and colours, so this file also runs in host tests.
--
-- Radio settings are limited to what is legal for this project: the Swiss
-- 869.400-869.650 MHz sub-band (500 mW ERP, 10 % duty cycle). The module
-- firmware enforces the same limits; the tool only avoids offering
-- settings the module would refuse to transmit on.

local App = {}
App.__index = App

App.BAND_MIN = 869400000
App.BAND_MAX = 869650000
App.FREQ_STEP = 12500
App.DEFAULT_FREQ = 869525000
App.BANDWIDTHS = { 62500, 125000, 250000 }
App.POWERS = { 20, 24, 27 }                 -- dBm steps of the module's PA
App.POWER_MW = { [20] = 100, [24] = 250, [27] = 500 }
App.STATUS_INTERVAL_MS = 2000

local PAGES = { "Status", "Radio", "Messages" }

-- Hz as MHz text, using integers only (EdgeTX Lua floats are 32 bit)
function App.mhz(hz)
  if not hz or hz == 0 then return "-" end
  return string.format("%d.%04d", hz // 1000000, (hz % 1000000) // 100)
end

function App.khz(hz)
  if not hz or hz == 0 then return "-" end
  if hz % 1000 == 0 then return string.format("%d", hz // 1000) end
  return string.format("%d.%d", hz // 1000, (hz % 1000) // 100)
end

-- Centre frequencies at which a channel of width bw lies inside the band
function App.freqRange(bw)
  local half = (bw + 1) // 2
  local lo, hi = App.BAND_MIN + half, App.BAND_MAX - half
  -- keep to the step grid, counted from the middle of the band
  lo = App.DEFAULT_FREQ - ((App.DEFAULT_FREQ - lo) // App.FREQ_STEP) * App.FREQ_STEP
  hi = App.DEFAULT_FREQ + ((hi - App.DEFAULT_FREQ) // App.FREQ_STEP) * App.FREQ_STEP
  return lo, hi
end

function App.clampFreq(freq, bw)
  local lo, hi = App.freqRange(bw)
  if freq < lo then return lo end
  if freq > hi then return hi end
  return freq
end

function App.new(baylink, link, lcd, c, Messages)
  local self = setmetatable({}, App)
  self.M, self.link, self.lcd, self.c = baylink, link, lcd, c
  self.page = 1
  self.hello = nil          -- { version, fw, caps, msgMax }
  self.helloAsked = false
  self.status = {}          -- last values reported by the module
  self.statusAt = nil
  self.note = nil           -- one line of feedback at the bottom
  -- Radio page: what the user is editing. The lowest power step is the default.
  self.edit = { freq = App.DEFAULT_FREQ, bw = 125000, sf = 8, cr = 5, txp = 20, on = false }
  self.editLoaded = false
  self.focus = 1
  self.editing = false
  self.messages = Messages and Messages.new(self) or nil
  link.onNotify = function(data) if self.messages then self.messages:notify(data) end end
  return self
end

-- ---- Talking to the module ---------------------------------------------------

-- A request the user asked for. If the link is busy with background
-- polling it waits for the link instead of being refused; a newer user
-- request replaces one that is still waiting.
function App:submit(opcode, data, done)
  if self.link:request(opcode, data, done) then return end
  self.queued = { opcode = opcode, data = data, done = done }
end

function App:askHello()
  local M = self.M
  self.helloAsked = true
  self.link:request(M.OP_HELLO, {}, function(status, d)
    if status == M.OK and #d >= 6 then
      self.hello = { version = d[1], fwMajor = d[2], fwMinor = d[3], caps = d[4], msgMax = (d[5] << 8) | d[6] }
    else
      self.helloAsked = false   -- ask again later
    end
  end)
end

function App:takeReply(data)
  local M, s = self.M, self.status
  for _, f in ipairs(M.kissParse(data)) do
    local d = f.data
    if f.cmd == M.CMD_FREQUENCY then s.freq = M.u32(d)
    elseif f.cmd == M.CMD_BANDWIDTH then s.bw = M.u32(d)
    elseif f.cmd == M.CMD_TXPOWER then s.txp = d[1]
    elseif f.cmd == M.CMD_SF then s.sf = d[1]
    elseif f.cmd == M.CMD_CR then s.cr = d[1]
    elseif f.cmd == M.CMD_RADIO_STATE then s.on = d[1] == 1
    elseif f.cmd == M.CMD_ERROR then s.error = d[1]
    end
  end
  -- Start the Radio page from the module's settings, once, if they are usable
  if not self.editLoaded and s.sf then
    self.editLoaded = true
    local e = self.edit
    for _, bw in ipairs(App.BANDWIDTHS) do if s.bw == bw then e.bw = bw end end
    if s.freq and s.freq >= App.BAND_MIN and s.freq <= App.BAND_MAX then e.freq = App.clampFreq(s.freq, e.bw) end
    if s.sf >= 7 and s.sf <= 12 then e.sf = s.sf end
    if s.cr and s.cr >= 5 and s.cr <= 8 then e.cr = s.cr end
    if App.POWER_MW[s.txp] then e.txp = s.txp end
    e.on = s.on or false
  end
end

function App:askStatus()
  local M = self.M
  local q = {}
  M.kissBuild(M.CMD_FREQUENCY, { 0, 0, 0, 0 }, q)
  M.kissBuild(M.CMD_BANDWIDTH, { 0, 0, 0, 0 }, q)
  M.kissBuild(M.CMD_TXPOWER, { 0xFF }, q)
  M.kissBuild(M.CMD_SF, { 0xFF }, q)
  M.kissBuild(M.CMD_CR, { 0xFF }, q)
  M.kissBuild(M.CMD_RADIO_STATE, { 0xFF }, q)
  self.statusAt = self.link.io.now()
  self.link:request(M.OP_KISS, q, function(status, d)
    if status == M.OK then self:takeReply(d) end
  end)
end

-- Send the edited settings. The radio is switched off first so a change
-- never takes effect half way, and switched on last if requested.
function App:apply()
  local M, e = self.M, self.edit
  local q = {}
  M.kissBuild(M.CMD_RADIO_STATE, { 0 }, q)
  M.kissBuild(M.CMD_FREQUENCY, M.be32(e.freq), q)
  M.kissBuild(M.CMD_BANDWIDTH, M.be32(e.bw), q)
  M.kissBuild(M.CMD_TXPOWER, { e.txp }, q)
  M.kissBuild(M.CMD_SF, { e.sf }, q)
  M.kissBuild(M.CMD_CR, { e.cr }, q)
  if e.on then M.kissBuild(M.CMD_RADIO_STATE, { 1 }, q) end
  self.note = "Sending..."
  self:submit(M.OP_KISS, q, function(status, d)
    if status ~= M.OK then
      self.note = status and ("Module refused (" .. status .. ")") or "No answer from module"
      return
    end
    self:takeReply(d)
    local s = self.status
    if s.freq == e.freq and s.bw == e.bw and s.sf == e.sf and s.cr == e.cr and s.txp == e.txp and (s.on or false) == e.on then
      self.note = "Applied"
    else
      self.note = "Module reports different settings"
    end
  end)
end

-- Keep the module's current radio settings as its start-up settings, or
-- forget them. With start-up settings the module switches its radio on by
-- itself at power-up and routes for other nodes; without them the radio
-- stays off until this tool turns it on. The firmware sends no reply to
-- these commands, so the tool cannot confirm them.
function App:startup(save)
  local M, s, e = self.M, self.status, self.edit
  if save then
    if not s.on then self.note = "Turn the radio on and apply first"; return end
    if s.freq ~= e.freq or s.bw ~= e.bw or s.sf ~= e.sf or s.cr ~= e.cr or s.txp ~= e.txp then
      self.note = "Apply the settings first"; return
    end
  end
  local q = M.kissBuild(save and M.CMD_CONF_SAVE or M.CMD_CONF_DELETE, { 0 })
  self.note = "Sending..."
  self:submit(M.OP_KISS, q, function(status)
    if status ~= M.OK then self.note = "No answer from module"
    elseif save then self.note = "Requested. Radio will start at power-up: keep the antenna on"
    else self.note = "Requested. Radio stays off at power-up" end
  end)
end

-- ---- Radio page fields ---------------------------------------------------------

local function cycle(list, value, step)
  local at = 1
  for i, v in ipairs(list) do if v == value then at = i end end
  at = at + step
  if at < 1 then at = 1 elseif at > #list then at = #list end
  return list[at]
end

local FIELDS = {
  { label = "Frequency", unit = "MHz",
    text = function(e) return App.mhz(e.freq) end,
    change = function(e, step) e.freq = App.clampFreq(e.freq + step * App.FREQ_STEP, e.bw) end },
  { label = "Bandwidth", unit = "kHz",
    text = function(e) return App.khz(e.bw) end,
    change = function(e, step) e.bw = cycle(App.BANDWIDTHS, e.bw, step); e.freq = App.clampFreq(e.freq, e.bw) end },
  { label = "Spreading factor", unit = "",
    text = function(e) return tostring(e.sf) end,
    change = function(e, step) e.sf = math.max(7, math.min(12, e.sf + step)) end },
  { label = "Coding rate", unit = "",
    text = function(e) return "4/" .. e.cr end,
    change = function(e, step) e.cr = math.max(5, math.min(8, e.cr + step)) end },
  { label = "TX power", unit = "",
    text = function(e) return e.txp .. " dBm (" .. App.POWER_MW[e.txp] .. " mW)" end,
    change = function(e, step) e.txp = cycle(App.POWERS, e.txp, step) end },
  { label = "Radio", unit = "",
    text = function(e) return e.on and "On" or "Off" end,
    change = function(e) e.on = not e.on end },
  { label = "Apply", action = "apply" },
  { label = "Save as start-up settings", action = "save" },
  { label = "Clear start-up settings", action = "clear" },
}
App.FIELDS = FIELDS

-- The Messages page, if the module firmware supports messaging
function App:messaging()
  if self.messages and self.hello and self.hello.caps & 0x02 ~= 0 then return self.messages end
  return nil
end

-- ---- Events ---------------------------------------------------------------------

function App:handle(event)
  local c = self.c
  if event == nil or event == 0 then return false end
  local msg = self.page == 3 and self:messaging() or nil
  if msg and event ~= c.NEXT_PAGE and event ~= c.PREV_PAGE then
    if msg:handle(event) then return false end
  end
  if event == c.EXIT then
    if self.editing then self.editing = false; return false end
    return true
  end
  if event == c.NEXT_PAGE or event == c.PREV_PAGE then
    if not self.editing and not (msg and msg:captures()) then
      local step = event == c.NEXT_PAGE and 1 or -1
      self.page = (self.page - 1 + step) % #PAGES + 1
      self.note = nil
    end
    return false
  end
  if self.page ~= 2 then return false end

  local field = FIELDS[self.focus]
  if event == c.ENTER then
    if field.action == "apply" then self:apply()
    elseif field.action then self:startup(field.action == "save")
    else self.editing = not self.editing end
  elseif event == c.NEXT or event == c.PREV then
    local step = event == c.NEXT and 1 or -1
    if self.editing then
      field.change(self.edit, step)
    else
      self.focus = math.max(1, math.min(#FIELDS, self.focus + step))
    end
  end
  return false
end

-- ---- Drawing ----------------------------------------------------------------------

-- The module refused for lack of standalone mode: say so, and correct the
-- Status page in case the module restarted without the tool noticing
function App:needsStartup(text)
  self.note = text
  if self.hello then self.hello.caps = self.hello.caps & ~0x04 end
end

function App:row(y, label, value, flags)
  local lcd, c = self.lcd, self.c
  lcd.drawText(10, y, label, c.TEXT)
  lcd.drawText(150, y, value, (flags or 0) | c.TEXT)
end

function App:linkText()
  if self.link.noModule then return "No CRSF module: set the external module to CRSF" end
  if not self.link:alive() then return "Waiting for the module..." end
  if not self.hello then return "Module found, connecting..." end
  return nil
end

function App:draw()
  local lcd, c, s = self.lcd, self.c, self.status
  lcd.clear(c.BG)
  lcd.drawFilledRectangle(0, 0, c.W, 28, c.BAR)
  lcd.drawText(10, 4, "RNode", c.BOLD | c.BAR_TEXT)
  local unread = self.messages and self.messages.unread or 0
  local title = PAGES[self.page] .. (unread > 0 and (" (" .. unread .. " new)") or "")
  lcd.drawText(c.W - 10, 4, title .. "  " .. self.page .. "/" .. #PAGES, c.RIGHT | c.BAR_TEXT)

  local waiting = self:linkText()
  if waiting then
    lcd.drawText(10, 44, waiting, c.WARN)
    return
  end

  if self.page == 1 then
    local h = self.hello
    self:row(40, "Firmware", h.fwMajor .. "." .. string.format("%02d", h.fwMinor))
    self:row(64, "Radio", s.on == nil and "-" or (s.on and "On" or "Off"))
    self:row(88, "Frequency", App.mhz(s.freq) .. " MHz")
    self:row(112, "Bandwidth", App.khz(s.bw) .. " kHz")
    self:row(136, "SF / CR", (s.sf or "-") .. "  4/" .. (s.cr or "-"))
    local mw = App.POWER_MW[s.txp]
    self:row(160, "TX power", s.txp and s.txp ~= 0xFF and (s.txp .. " dBm" .. (mw and (" (" .. mw .. " mW)") or "")) or "-")
    -- Sending needs the module in standalone mode (start-up settings saved)
    local messaging = "Not in this firmware"
    if h.caps & 0x02 ~= 0 then messaging = h.caps & 0x04 ~= 0 and "Ready" or "Needs start-up settings" end
    self:row(184, "Messaging", messaging)
  elseif self.page == 2 then
    for i, f in ipairs(FIELDS) do
      local y = 34 + (i - 1) * 21
      local flags = 0
      if i == self.focus then flags = self.editing and (c.INVERS | c.BOLD) or c.INVERS end
      if f.action then
        lcd.drawText(10, y, "[ " .. f.label .. " ]", flags | c.TEXT)
      else
        lcd.drawText(10, y, f.label, c.TEXT)
        lcd.drawText(150, y, f.text(self.edit) .. (f.unit ~= "" and (" " .. f.unit) or ""), flags | c.TEXT)
      end
    end
  else
    local msg = self:messaging()
    if msg then msg:draw()
    else lcd.drawText(10, 44, "This module firmware has no messaging.", c.DIM) end
  end

  if self.note then lcd.drawText(10, c.H - 18, self.note, c.SMLSIZE | c.TEXT) end
end

-- ---- One script run ------------------------------------------------------------

function App:run(event)
  if self:handle(event) then return 1 end
  local link = self.link
  link:poll()
  if not link:busy() then
    if self.queued then
      local q = self.queued
      self.queued = nil
      link:request(q.opcode, q.data, q.done)
    elseif not self.hello then
      -- The module answers as soon as it is there; asking also tells
      -- EdgeTX's absence of a CRSF module apart from a silent module
      if not self.helloAt or link.io.now() - self.helloAt >= 1000 then
        self.helloAt = link.io.now()
        self:askHello()
      end
    elseif self:messaging() and (self.page == 3 or self.messages.dirty) and self.messages:tick(link.io.now()) then
      -- the Messages page started a request
    elseif not self.statusAt or link.io.now() - self.statusAt >= App.STATUS_INTERVAL_MS then
      self:askStatus()
    end
  end
  self:draw()
  return 0
end

return App
