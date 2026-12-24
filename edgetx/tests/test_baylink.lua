-- Host tests for the radio-side link library, run against the real
-- module-side service through tests/baysim. Usage: see run_tests.sh.

local root, cmdPath, replyPath = arg[1], arg[2], arg[3]
local M = dofile(root .. "/SCRIPTS/TOOLS/rnode/baylink.lua")

local checks, failures = 0, 0
local function check(cond, what)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL: " .. what .. "  (" .. debug.traceback("", 2):match("test_baylink.lua:%d+") .. ")")
  end
end
local function same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

-- ---- Pure functions --------------------------------------------------------

check(same(M.be32(869525000), { 0x33, 0xD3, 0xE6, 0x08 }), "be32")
check(M.u32({ 0x33, 0xD3, 0xE6, 0x08 }) == 869525000, "u32")
check(M.u32({ 1, 2, 3 }) == nil, "u32 short")
check(math.type(M.u32(M.be32(869525000))) == "integer", "frequency stays an integer")

check(same(M.kissBuild(M.CMD_FREQUENCY, M.be32(869525000)), { 0xC0, 0x01, 0x33, 0xD3, 0xE6, 0x08, 0xC0 }), "kiss build")
local esc = M.kissBuild(0x25, { 0xC0, 0xDB, 0x00 })
check(same(esc, { 0xC0, 0x25, 0xDB, 0xDC, 0xDB, 0xDD, 0x00, 0xC0 }), "kiss escape")
local parsed = M.kissParse(esc)
check(#parsed == 1 and parsed[1].cmd == 0x25 and same(parsed[1].data, { 0xC0, 0xDB, 0x00 }), "kiss unescape")
local stream = {}
M.kissBuild(0x01, M.be32(869525000), stream); M.kissBuild(0x03, { 27 }, stream); M.kissBuild(0x06, {}, stream)
parsed = M.kissParse(stream)
check(#parsed == 3 and parsed[2].cmd == 0x03 and parsed[2].data[1] == 27 and #parsed[3].data == 0, "kiss stream")
parsed = M.kissParse({ 0x11, 0xC0, 0x03, 0x1B, 0xC0, 0xC0, 0x04, 0xDB, 0x99, 0xC0, 0x05, 0x07, 0xC0, 0x06, 0x01 })
check(#parsed == 2 and parsed[1].cmd == 0x03 and parsed[2].cmd == 0x05, "kiss noise and bad escape")
-- A reply stream starts after the status byte
parsed = M.kissParse({ 0x00, 0xC0, 0x03, 0x1B, 0xC0 }, 2)
check(#parsed == 1 and parsed[1].data[1] == 27, "kiss parse from offset")

check(M.fragmentCount(0) == 1 and M.fragmentCount(55) == 1 and M.fragmentCount(56) == 2, "fragment count")
check(M.fragmentCount(1024) == 19 and M.fragmentCount(1025) == 0, "fragment count limits")
local d = {}; for i = 1, 120 do d[i] = i end
local f0, f1, f2 = M.fragment(0x50, 7, d, 0), M.fragment(0x50, 7, d, 1), M.fragment(0x50, 7, d, 2)
check(#f0 == 60 and f0[1] == 0xEE and f0[2] == 0xEA and f0[3] == 0x50 and f0[4] == 7 and f0[5] == 0, "fragment 0")
check(#f1 == 60 and f1[5] == 1 and f1[6] == 56, "fragment 1")
check(#f2 == 15 and f2[5] == 0x82 and f2[#f2] == 120, "last fragment")
check(M.fragment(0x50, 7, d, 3) == nil and M.fragment(0x50, 7, d, -1) == nil, "fragment range")
-- EdgeTX refuses Lua frames over 64 bytes: address, length, type, payload, CRC
check(#f0 + 4 <= 64, "fragment fits EdgeTX's output buffer")
check(#M.fragment(0x01, 1, {}, 0) == 5, "empty request")

-- ---- Against the module simulator -------------------------------------------

local H = dofile(root .. "/tests/harness.lua")
H.open(cmdPath, replyPath)
local sim, io_ = H.sim, H.io
local function run(link) H.run(function() link:poll() end) end

local function call(link, opcode, data, maxRuns)
  local result = { done = false }
  check(link:request(opcode, data, function(status, rdata) result.done = true; result.status = status; result.data = rdata end), "request accepted")
  for _ = 1, maxRuns or 2000 do
    if result.done then break end
    run(link)
  end
  return result
end

local link = M.new(io_)

-- HELLO
local r = call(link, M.OP_HELLO)
check(r.done and r.status == M.OK, "hello answered")
check(r.data[1] == 1 and r.data[4] == 0x07 and ((r.data[5] << 8) | r.data[6]) == 1024, "hello content")
check(link:alive(), "module heard")

-- Configure the radio through the KISS tunnel, as the tool does
local req = {}
M.kissBuild(M.CMD_FREQUENCY, M.be32(869525000), req)
M.kissBuild(M.CMD_BANDWIDTH, M.be32(125000), req)
M.kissBuild(M.CMD_TXPOWER, { 30 }, req)
M.kissBuild(M.CMD_SF, { 8 }, req)
M.kissBuild(M.CMD_CR, { 5 }, req)
M.kissBuild(M.CMD_RADIO_STATE, { 1 }, req)
r = call(link, M.OP_KISS, req)
check(r.done and r.status == M.OK, "kiss answered")
local got = {}
for _, f in ipairs(M.kissParse(r.data)) do got[f.cmd] = f.data end
check(M.u32(got[M.CMD_FREQUENCY]) == 869525000, "frequency echoed")
check(M.u32(got[M.CMD_BANDWIDTH]) == 125000, "bandwidth echoed")
check(got[M.CMD_TXPOWER][1] == 27, "module reports the power step it selected")
check(got[M.CMD_SF][1] == 8 and got[M.CMD_CR][1] == 5 and got[M.CMD_RADIO_STATE][1] == 1, "sf, cr, state")

-- A request while one is in progress is refused
check(link:request(M.OP_HELLO, {}, nil), "start")
check(not link:request(M.OP_HELLO, {}, nil), "second request refused")
for _ = 1, 50 do run(link) end
check(not link:busy(), "first request completed")
check(not link:request(M.OP_MSG_SEND, (function() local t = {}; for i = 1, 1025 do t[i] = 0 end; return t end)(), nil), "too long refused")

-- A long message to the module, with the radio's frame slot busy now and then
H.pushBusyEvery = 3
local msg = {}; for i = 1, 16 do msg[i] = 0xAB end
for i = 1, 600 do msg[#msg + 1] = 65 + i % 26 end
r = call(link, 0x60, msg)
H.pushBusyEvery = 0
check(r.done and r.status == M.OK, "long message delivered")
check(r.data[1] == 1 and ((r.data[2] << 8) | r.data[3]) == #msg, "module received all " .. #msg .. " bytes")

-- A long reply from the module
H.maxQueue = 0
r = call(link, 0x61, { 1 })
check(r.done and r.status == M.OK and #r.data == 900, "long reply reassembled")
local ok = true
for i = 1, 900 do if r.data[i] ~= 97 + (i - 1) % 26 then ok = false end end
check(ok, "long reply content")
check(H.maxQueue <= 4, "module pacing fits EdgeTX's Lua queue (max " .. H.maxQueue .. " frames per run)")

-- Errors come back as status codes
r = call(link, 0x66)
check(r.done and r.status == M.ERR_UNKNOWN_OP and #r.data == 0, "unknown opcode")
r = call(link, M.OP_MSG_SEND, { 1, 2, 3 })
check(r.status == M.ERR_BAD_ARG, "bad argument")
local tooLong = {}; for i = 1, 20 + 1001 do tooLong[i] = 65 end
r = call(link, M.OP_MSG_SEND, tooLong)
check(r.status == M.ERR_TOO_LARGE, "message longer than the long limit refused")

-- A lost reply: the tool repeats the request and the module does not act twice
local retriesBefore = link.stats.retries
sim("D 0")
r = call(link, 0x60, msg)
check(r.done and r.status == M.OK, "delivered after a lost reply")
check(link.stats.retries == retriesBefore + 1, "one retry")
check(r.data[1] == 2, "message counted once by the module")

-- A fragment lost in the middle of a long reply
sim("D 4")
r = call(link, 0x61, { 1 })
check(r.done and r.status == M.OK and #r.data == 900, "long reply after a lost fragment")

-- The module goes silent: the request fails after the attempts are used up
local t0 = H.now
sim("M " .. M.MAX_ATTEMPTS)
r = call(link, M.OP_HELLO)
check(r.done and r.status == nil, "failure reported")
check(link.stats.failures == 1, "failure counted")
check(H.now - t0 >= M.MAX_ATTEMPTS * M.REPLY_TIMEOUT_MS, "all attempts used")
r = call(link, M.OP_HELLO)
check(r.done and r.status == M.OK, "works again afterwards")

-- EdgeTX reports that no CRSF module is configured
H.noModule = true
r = call(link, M.OP_HELLO, {}, 5)
check(r.done and r.status == nil and link.noModule, "no module reported")
H.noModule = false
r = call(link, M.OP_HELLO)
check(r.status == M.OK and not link.noModule, "recovers when the module is configured")

local q = sim("Q")
local requests, repeats, sends = q:match("Q (%d+) (%d+) (%d+)")
check(tonumber(sends) == 2, "module sent exactly two messages (got " .. tostring(sends) .. ")")
check(tonumber(repeats) >= 2, "module answered repeats from its stored reply")

print(string.format("test_baylink: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
