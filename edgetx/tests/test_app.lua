-- Host tests for the tool's pages, run against the module simulator.

local root, cmdPath, replyPath = arg[1], arg[2], arg[3]
local M = dofile(root .. "/SCRIPTS/TOOLS/rnode/baylink.lua")
local App = dofile(root .. "/SCRIPTS/TOOLS/rnode/app.lua")
local Messages = dofile(root .. "/SCRIPTS/TOOLS/rnode/messages.lua")
local H = dofile(root .. "/tests/harness.lua")
H.open(cmdPath, replyPath)

local checks, failures = 0, 0
local function check(cond, what)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL: " .. what .. "  (" .. debug.traceback("", 2):match("test_app.lua:%d+") .. ")")
  end
end

-- ---- Formatting and limits ------------------------------------------------------

check(App.mhz(869525000) == "869.5250", "mhz")
check(App.mhz(869462500) == "869.4625", "mhz 12.5 kHz grid")
check(App.mhz(0) == "-" and App.mhz(nil) == "-", "mhz unset")
check(App.khz(125000) == "125" and App.khz(62500) == "62.5", "khz")
-- Every offered centre frequency keeps the whole channel inside the band
for _, bw in ipairs(App.BANDWIDTHS) do
  local lo, hi = App.freqRange(bw)
  check(lo - bw // 2 >= App.BAND_MIN and hi + bw // 2 <= App.BAND_MAX, "range inside band at " .. bw)
  check(lo <= App.DEFAULT_FREQ and hi >= App.DEFAULT_FREQ, "default inside range at " .. bw)
  check((App.DEFAULT_FREQ - lo) % App.FREQ_STEP == 0 and (hi - App.DEFAULT_FREQ) % App.FREQ_STEP == 0, "range on grid at " .. bw)
end
local lo, hi = App.freqRange(250000)
check(lo == 869525000 and hi == 869525000, "250 kHz only fits at the centre")
lo, hi = App.freqRange(125000)
check(lo == 869462500 and hi == 869587500, "125 kHz range")
check(App.clampFreq(869400000, 125000) == 869462500 and App.clampFreq(900000000, 125000) == 869587500, "clamp")
-- Only the module's calibrated steps are offered, and never the 1 W step
check(#App.POWERS == 3 and App.POWERS[1] == 20 and App.POWERS[3] == 27, "power steps")

-- ---- A fake screen and the EdgeTX constants ----------------------------------------

local screen = {}
local lcd = {
  clear = function() screen = {} end,
  drawText = function(x, y, text, flags) screen[#screen + 1] = { x = x, y = y, text = tostring(text), flags = flags or 0 } end,
  drawFilledRectangle = function() end,
}
local c = {
  NEXT = 101, PREV = 102, ENTER = 103, EXIT = 104, NEXT_PAGE = 105, PREV_PAGE = 106,
  W = 320, H = 240, BOLD = 0x100, SMLSIZE = 0x200, INVERS = 0x400, RIGHT = 0x800,
  TEXT = 0x10000, DIM = 0x20000, WARN = 0x30000, BAR = 0x40000, BAR_TEXT = 0x50000, BG = 0x60000,
}
local function same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
local function shows(pattern)
  for _, t in ipairs(screen) do if t.text:find(pattern, 1, true) then return t end end
  return nil
end

local app = App.new(M, M.new(H.io), lcd, c, Messages)
local exited = false
local function run(event, times)
  for i = 1, times or 1 do
    H.run(function() if app:run(i == 1 and event or 0) ~= 0 then exited = true end end)
  end
end

-- ---- Start-up ------------------------------------------------------------------------

check(app.edit.txp == 20 and app.edit.on == false, "defaults: lowest power, radio off")
check(app.edit.freq == 869525000, "default frequency")

H.noModule = true
run(0, 3)
check(shows("No CRSF module"), "tells the user when no CRSF module is configured")
H.noModule = false
run(0, 60)
check(app.hello and app.hello.fwMajor == 1 and app.hello.fwMinor == 86, "hello received")
run(0, 40)
check(shows("Firmware") and shows("1.86"), "status page shows the firmware version")
check(shows("Off"), "radio reported off")
check(shows("Messaging") and shows("Ready"), "status page shows messaging ready")

-- ---- Radio page ----------------------------------------------------------------------

run(c.NEXT_PAGE)
check(app.page == 2 and shows("Frequency") and shows("869.5250 MHz"), "radio page")
check(shows("20 dBm (100 mW)"), "lowest power step shown")

-- Bandwidth to 250 kHz: move to the field, edit, turn
run(c.NEXT); run(c.ENTER); run(c.NEXT)
check(app.edit.bw == 250000 and app.edit.freq == 869525000, "bandwidth 250 kHz")
run(c.NEXT)
check(app.edit.bw == 250000, "bandwidth stops at the end of the list")
run(c.PREV)
check(app.edit.bw == 125000, "bandwidth back to 125 kHz")
-- Page keys do nothing while a field is being edited
run(c.NEXT_PAGE)
check(app.page == 2, "page keys ignored while editing")
run(c.EXIT)
check(not app.editing and not exited, "exit leaves edit mode first")

-- Frequency: cannot leave the band
run(c.PREV); run(c.ENTER)
for _ = 1, 20 do run(c.NEXT) end
check(app.edit.freq == 869587500, "frequency stops at the upper limit")
for _ = 1, 40 do run(c.PREV) end
check(app.edit.freq == 869462500, "frequency stops at the lower limit")
-- Widening the bandwidth pulls the frequency back inside
run(c.ENTER); run(c.NEXT); run(c.ENTER); run(c.NEXT)
check(app.edit.bw == 250000 and app.edit.freq == 869525000, "frequency follows the bandwidth")
run(c.PREV); run(c.ENTER)

-- Spreading factor 9, power 24 dBm, radio on
run(c.NEXT); run(c.ENTER); run(c.NEXT); run(c.ENTER)
check(app.edit.sf == 9, "sf")
run(c.NEXT); run(c.NEXT); run(c.ENTER); run(c.NEXT)
check(app.edit.txp == 24, "power 24 dBm")
for _ = 1, 5 do run(c.NEXT) end
check(app.edit.txp == 27, "power stops at 27 dBm")
run(c.PREV); run(c.ENTER)
run(c.NEXT); run(c.ENTER); run(c.NEXT); run(c.ENTER)
check(app.edit.on == true, "radio on")

-- Saving start-up settings is refused before the settings are applied
run(c.NEXT); run(c.NEXT)
check(App.FIELDS[app.focus].action == "save", "save focused")
run(c.ENTER)
check(app.note == "Turn the radio on and apply first", "save needs the radio on")
run(c.PREV)

-- Apply
check(App.FIELDS[app.focus].action == "apply", "apply focused")
run(c.ENTER)
run(0, 100)
check(app.note == "Applied", "applied (note: " .. tostring(app.note) .. ")")
local s = app.status
check(s.freq == 869525000 and s.bw == 125000 and s.sf == 9 and s.cr == 5 and s.txp == 24 and s.on == true, "module holds the settings")

-- Now the settings can be kept as start-up settings
run(c.NEXT); run(c.ENTER); run(0, 60)
check(app.note:find("Radio will start at power-up", 1, true), "start-up settings requested (" .. tostring(app.note) .. ")")
-- A changed, unapplied setting must be applied before saving
app.edit.sf = 10
run(c.ENTER)
check(app.note == "Apply the settings first", "save refuses unapplied changes")
app.edit.sf = 9
run(c.PREV)
check(App.FIELDS[app.focus].action == "apply", "back on apply")

-- The status page shows them
run(c.PREV_PAGE)
run(0, 5)
check(app.page == 1 and shows("869.5250 MHz") and shows("125 kHz") and shows("24 dBm (250 mW)") and shows("On"), "status page shows the settings")

-- Page wrap-around and the messages page
run(c.PREV_PAGE)
check(app.page == 3, "messages page")
run(c.NEXT_PAGE)
check(app.page == 1, "pages wrap around")

-- ---- Messages --------------------------------------------------------------------

check(same(Messages.wrap("one two three", 7), { "one two", "three" }), "wrap at spaces")
check(same(Messages.wrap("abcdefghij", 4), { "abcd", "efgh", "ij" }), "wrap long words")
check(same(Messages.wrap("a\nb", 10), { "a", "b" }) and same(Messages.wrap("", 10), { "" }), "wrap lines and empty")
check(Messages.MAX_TEXT == 1000 and Messages.MAX_SINGLE == 287, "text limits match the module's")

local msg = app.messages
run(c.PREV_PAGE)
run(0, 60)
check(#msg.inbox == 1 and #msg.peers == 2, "inbox and peers fetched")
check(shows("* Beat") and shows("New message") and shows("[ Fetch from a node ]"), "unread message from a named peer listed")
check(#msg.nodes == 2 and msg:chosenNode() == nil, "propagation nodes fetched, none chosen")
check(msg.unread == 1, "one unread")

-- Read it: the third row, after New message and Fetch
run(c.NEXT); run(c.NEXT); run(c.ENTER); run(0, 30)
check(msg.view == "read" and shows("From Beat") and shows("verified"), "message opened")
check(shows("Hoi! Are you on the hill today?"), "message text shown")
run(c.EXIT); run(0, 60)
check(msg.view == "list" and msg.unread == 0 and shows("  Beat"), "marked read")
check(not exited, "exit in a message returns to the list")

-- Write to Anna: New message, pick the peer, type "ok 2"
local function pick(item)
  local at
  for i, v in ipairs(Messages.WHEEL) do if v == item then at = i end end
  while msg.wheel ~= at do run(msg.wheel < at and c.NEXT or c.PREV) end
  run(c.ENTER)
end
run(c.PREV); run(c.PREV); run(c.ENTER)
check(msg.view == "peers" and shows("Announce this node") and shows("Anna"), "peer list")
-- Beat was heard last, so Anna is second
run(c.NEXT); run(c.NEXT); run(c.ENTER)
check(msg.view == "write" and msg.to.name == "Anna" and shows("To Anna"), "writing to Anna")
pick("o"); pick("k"); pick(" "); pick("2"); pick("x"); pick("\2")
check(msg.text == "ok 2", "typed text with a deletion (" .. msg.text .. ")")
check(shows("ok 2_"), "text shown with a cursor")
-- Page keys do not leave the page while writing
run(c.NEXT_PAGE)
check(app.page == 3 and msg.view == "write", "page keys ignored while writing")
pick("\1")
run(0, 60)
check(app.note == "Sent to Anna" and msg.view == "list", "sent (note: " .. tostring(app.note) .. ")")
-- The module reports later that the recipient confirmed it
run(0, 60)
check(app.note == "Delivered to Anna", "short message confirmed (note: " .. tostring(app.note) .. ")")
-- Or that no confirmation came
H.sim("C 0")
run(c.ENTER); run(c.NEXT); run(c.NEXT); run(c.ENTER)
check(msg.view == "write" and msg.to.name == "Anna", "writing to Anna again")
pick("n"); pick("\1"); run(0, 60)
check(app.note == "Sent to Anna", "second short message sent (note: " .. tostring(app.note) .. ")")
run(0, 60)
check(app.note == "No confirmation from Anna", "missing confirmation reported (note: " .. tostring(app.note) .. ")")
H.sim("C 1")

-- With the radio off the module refuses, and the text is kept
app.edit.on = false
run(c.NEXT_PAGE); run(c.NEXT_PAGE)
check(app.page == 2, "radio page")
run(c.ENTER); run(0, 100)
check(app.note == "Applied" and app.status.on == false, "radio switched off")
run(c.NEXT_PAGE)
run(c.ENTER)
check(msg.view == "peers", "peers")
run(c.ENTER); run(0, 40)
check(app.note == "The radio is off (see the Radio page)", "announce refused with the radio off")
run(c.NEXT); run(c.ENTER); pick("a"); pick("\1"); run(0, 60)
check(app.note == "The radio is off (see the Radio page)" and msg.view == "write" and msg.text == "a", "send refused, text kept")
run(c.EXIT)
check(msg.view == "list" and not exited, "exit leaves writing, not the tool")
app.edit.on = true
run(c.PREV_PAGE); run(c.ENTER); run(0, 100)
check(app.status.on == true, "radio back on")
run(c.NEXT_PAGE)

-- A message arrives from an unknown sender while the Status page is open
run(c.NEXT_PAGE)
check(app.page == 1, "status page")
H.sim("I c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3 " .. (("Who is this?"):gsub(".", function(ch) return string.format("%02X", ch:byte()) end)))
run(0, 80)
check(msg.unread == 1 and shows("(1 new)"), "new message announced in the title bar")
run(c.PREV_PAGE); run(0, 10)
check(shows("* c3c3c3c3..."), "unknown sender shown by address")
run(c.NEXT); run(c.NEXT); run(c.ENTER); run(0, 30)
check(msg.view == "read" and shows("sender not verified") and shows("Who is this?"), "unverified message is marked")
-- Reply: the module does not know this sender
run(c.ENTER)
check(msg.view == "write", "reply")
pick("h"); pick("\1"); run(0, 60)
check(app.note == "Recipient not reachable yet, try again later", "unknown recipient reported")
run(c.EXIT)

-- A silent module: the page says so, and recovers
H.sim("M 1000")
run(0, 400)
check(shows("Waiting for the module"), "silent module reported")
H.sim("M 0")
run(0, 400)
check(not shows("Waiting for the module") and shows("New message"), "recovers")

-- A long message goes over a link: accepted at once, outcome reported later
local anna
for _, p in ipairs(msg.peers) do if p.name == "Anna" then anna = p end end
check(anna ~= nil, "Anna is in the peer list")
local longText = string.rep("long message ", 46)          -- 598 bytes
local function writeLong()
  msg.view, msg.to, msg.text, msg.wheel = "write", anna, longText, 4
  run(0)
  check(shows("598/1000  long"), "long message marked while writing")
  pick("\1")
end
writeLong(); run(0, 30)
check(app.note == "Sending to Anna..." and msg.view == "list", "long message accepted (note: " .. tostring(app.note) .. ")")
writeLong(); run(0, 30)
check(app.note == "Busy with another transfer" and msg.view == "write" and msg.text == longText,
  "second long message refused meanwhile, text kept (note: " .. tostring(app.note) .. ")")
run(c.EXIT)
run(0, 200)
check(app.note == "Delivered to Anna", "delivery reported (note: " .. tostring(app.note) .. ")")
H.sim("F 0")
writeLong(); run(0, 30)
check(app.note == "Sending to Anna...", "next long message accepted after the first ended")
run(0, 200)
check(app.note == "Not delivered to Anna", "failure reported (note: " .. tostring(app.note) .. ")")

-- An outcome for a message this tool did not send (or has forgotten) still reads sensibly
msg:notify({ 0x02, 1, 200 })
check(app.note == "Delivered to recipient", "outcome with an unknown tag")
-- Only the last few sent messages are remembered
for tag = 1, Messages.SENT_KEPT + 3 do msg:remember(tag, "P" .. tag, false) end
check(msg.sent[1] == nil and msg.sent[3] == nil and msg.sent[4] ~= nil and #msg.sentTags == Messages.SENT_KEPT, "oldest sent messages forgotten")
msg:notify({ 0x02, 2, 4 })
check(app.note == "No confirmation from P4" and msg.sent[4] == nil, "outcome matched by tag")

-- ---- Messages left at a propagation node -------------------------------------------

msg.view, msg.focus = "list", 1
run(0, 60)
check(shows("[ Fetch from a node ]"), "no node chosen yet")
run(c.NEXT); run(c.ENTER); run(0, 20)
-- The node heard last comes first; it announced no name
check(msg.view == "nodes" and shows("[ Fetch messages ]") and shows("  d2d2d2d2...") and shows("  Hilltop"), "nodes heard are listed")
run(c.ENTER); run(0, 20)
check(app.note == "Choose a node first" and msg.view == "nodes", "no fetch without a node")
run(c.NEXT); run(c.NEXT); run(c.ENTER); run(0, 40)
check(app.note == "Fetching from Hilltop from now on", "node chosen (note: " .. tostring(app.note) .. ")")
check(shows("> Hilltop") and msg.nodes[1].name == "Hilltop" and msg.nodes[1].selected, "chosen node marked and listed first")
run(c.PREV); run(c.PREV); run(c.ENTER); run(0, 30)
check(app.note == "Fetching from Hilltop..." and msg.view == "list", "fetch started (note: " .. tostring(app.note) .. ")")
check(shows("[ Fetch from Hilltop ]"), "list names the chosen node")
local function fetchNow()
  msg.view, msg.focus = "list", 2
  run(c.ENTER); run(c.ENTER); run(0, 30)
end
fetchNow()
check(app.note == "Busy with another transfer" and msg.view == "nodes", "second fetch refused meanwhile (note: " .. tostring(app.note) .. ")")
run(c.EXIT)
check(msg.view == "list" and msg.focus == 2 and not exited, "exit returns to the list")
-- A long message cannot go out while fetching either
writeLong(); run(0, 30)
check(app.note == "Busy with another transfer" and msg.view == "write", "long message refused while fetching (note: " .. tostring(app.note) .. ")")
run(c.EXIT)
run(0, 120)
check(app.note == "Fetched 2", "fetch reported (note: " .. tostring(app.note) .. ")")
run(0, 40)
check(#msg.inbox == 4 and msg.unread == 2 and shows("* Anna"), "fetched messages are in the inbox")
run(c.NEXT); run(c.NEXT); run(c.ENTER); run(0, 30)
check(msg.view == "read" and shows("Left at the node 2") and shows("verified"), "fetched message opened")
run(c.EXIT)

-- More waiting than one fetch takes: the rest stays at the node
H.sim("P 0 6")
fetchNow(); run(0, 120)
check(app.note == "Fetched 4, 2 left at the node", "partial fetch reported (note: " .. tostring(app.note) .. ")")
run(0, 40)
check(#msg.inbox == 8, "inbox is full")
-- The list scrolls: the oldest message is off screen until the focus reaches it
check(not shows("  Beat"), "oldest message below the screen")
for _ = 1, 9 do run(c.NEXT) end
check(msg.focus == 10 and shows("  Beat") and shows("[ New message ]"), "list scrolled to the oldest message")
local rows = 0
for _, t in ipairs(screen) do if t.text:find("Anna", 1, true) or t.text:find("Beat", 1, true) or t.text:find("c3c3", 1, true) then rows = rows + 1 end end
check(rows == Messages.LIST_ROWS, "six inbox rows on screen (" .. rows .. ")")

-- Nothing there, a failed fetch, a node that refuses
H.sim("P 0 0")
fetchNow(); run(0, 120)
check(app.note == "Nothing waiting at the node", "empty node reported (note: " .. tostring(app.note) .. ")")
H.sim("P 1 0")
fetchNow(); run(0, 120)
check(app.note == "Fetch failed", "failed fetch reported (note: " .. tostring(app.note) .. ")")
H.sim("P 2 0")
fetchNow(); run(0, 120)
check(app.note == "The node refuses this module", "refusal reported (note: " .. tostring(app.note) .. ")")
msg:notify({ 0x03, 0, 0, 3 })
check(app.note == "3 at the node, too large to fetch", "messages too large reported")
msg.view, msg.focus = "list", 1

-- A module without start-up settings cannot announce, send or fetch
H.sim("T 0")
fetchNow()
check(app.note == Messages.NEEDS_STARTUP and msg.view == "nodes", "fetch needs standalone mode (note: " .. tostring(app.note) .. ")")
msg.view, msg.focus = "peers", 1
run(c.ENTER); run(0, 30)
check(app.note == Messages.NEEDS_STARTUP, "announce needs standalone mode (note: " .. tostring(app.note) .. ")")
msg.view, msg.to, msg.text, msg.wheel = "write", anna, "hi", 4
run(0); pick("\1"); run(0, 30)
check(app.note == Messages.NEEDS_STARTUP and msg.view == "write" and msg.text == "hi", "send needs standalone mode, text kept")
run(c.EXIT)
local pageWas = app.page
app.page = 1; run(0)
check(shows("Needs start-up settings"), "status page shows that messaging needs start-up settings")
app.hello = nil; app.helloAt = nil; run(0, 60)
check(app.hello and app.hello.caps & 0x04 == 0, "module reports no standalone mode at hello")
H.sim("T 1")
app.hello = nil; app.helloAt = nil; run(0, 60)
check(app.hello and app.hello.caps & 0x04 ~= 0, "module reports standalone mode at hello")
app.page = pageWas
msg.view, msg.focus = "list", 1

-- A second instance starts its Radio page from the module's settings
local app2 = App.new(M, M.new(H.io), lcd, c)
for _ = 1, 150 do H.run(function() app2:run(0) end) end
check(app2.edit.sf == 9 and app2.edit.txp == 24 and app2.edit.on == true and app2.edit.freq == 869525000, "radio page starts from the module's settings")

run(c.EXIT)
check(exited, "exit leaves the tool")

local q = H.sim("Q")
local sends, announces, lastHex, lastTime, saved, longSends, fetches, node = q:match("Q %d+ %d+ (%d+) (%d+) (%x+) (%d+) (%d+) (%d+) (%d+) (%d+)")
check(saved == "1", "module kept the start-up settings")
check(tonumber(sends) == 4 and tonumber(longSends) == 2 and tonumber(announces) == 0, "module sent two short and two long messages and no announce")
check(tonumber(fetches) == 5 and tonumber(node) == 0xD1, "module fetched five times from the chosen node")
check(lastHex == (longText:gsub(".", function(ch) return string.format("%02X", ch:byte()) end)), "module received the long text unchanged")
check(tonumber(lastTime) >= 1766500000, "message carries the radio's clock")
print(string.format("test_app: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
