-- Shared by the Lua tests: a stand-in for EdgeTX in front of the module
-- simulator (tests/baysim). One frame slot towards the module per script
-- run, a queue of frames from the module, and a clock.

local H = { now = 0, outSlot = nil, inQueue = {}, pushBusyEvery = 0, pushCount = 0, noModule = false, maxQueue = 0 }

function H.open(cmdPath, replyPath)
  H.cmd = assert(io.open(cmdPath, "w"))
  H.reply = assert(io.open(replyPath, "r"))
end

function H.sim(line)
  H.cmd:write(line, "\n"); H.cmd:flush()
  return H.reply:read("l")
end

local function hex(t)
  local s = {}
  for i = 1, #t do s[i] = string.format("%02X", t[i]) end
  return table.concat(s)
end

H.io = {
  now = function() return H.now end,
  time = function() return 1766500000 + H.now // 1000 end,
  push = function(command, bytes)
    if H.noModule then return nil end
    H.pushCount = H.pushCount + 1
    if H.outSlot or (H.pushBusyEvery > 0 and H.pushCount % H.pushBusyEvery == 0) then return false end
    local p = { command }
    for i = 1, #bytes do p[#p + 1] = bytes[i] end
    H.outSlot = p
    return true
  end,
  pop = function()
    local f = table.remove(H.inQueue, 1)
    if not f then return nil end
    local data = {}
    for i = 2, #f do data[#data + 1] = f[i] end
    return f[1], data
  end,
}

-- One script run of 20 ms (five radio periods): `fn` is the script body.
function H.run(fn)
  fn()
  local line = H.sim(string.format("S %d 5 %s", H.now, H.outSlot and hex(H.outSlot) or "-"))
  H.outSlot = nil
  for h in line:gmatch("%x+") do
    local f = {}
    for i = 1, #h, 2 do f[#f + 1] = tonumber(h:sub(i, i + 1), 16) end
    H.inQueue[#H.inQueue + 1] = f
  end
  if #H.inQueue > H.maxQueue then H.maxQueue = #H.inQueue end
  H.now = H.now + 20
end

return H
