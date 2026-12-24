-- The RNode tool, operated by commands on standard input: for
-- chain_test.py, which presses the keys and reads the screen. The module
-- behind it is whatever answers the two files of tests/harness.lua.
--
--   key <NEXT|PREV|ENTER|EXIT|NEXT_PAGE|PREV_PAGE>   one script run with that key
--   run <n>          n script runs without a key (20 ms each on the tool's clock)
--   focus <row>      turn the wheel until that row has the focus
--   type <text>      in the write view: enter the text with the wheel
--   send             in the write view: choose [send]
--   screen           every text on the screen, one "T <text>" line each
-- Each command is answered by "ok <page> <view> <focus>", after the screen
-- lines if any, or by "err <reason>".

local root, cmdPath, replyPath = arg[1], arg[2], arg[3]
local M = dofile(root .. "/SCRIPTS/TOOLS/rnode/baylink.lua")
local App = dofile(root .. "/SCRIPTS/TOOLS/rnode/app.lua")
local Messages = dofile(root .. "/SCRIPTS/TOOLS/rnode/messages.lua")
local H = dofile(root .. "/tests/harness.lua")
H.open(cmdPath, replyPath)

local screen = {}
local lcd = {
  clear = function() screen = {} end,
  drawText = function(x, y, text) screen[#screen + 1] = tostring(text) end,
  drawFilledRectangle = function() end,
}
local c = {
  NEXT = 101, PREV = 102, ENTER = 103, EXIT = 104, NEXT_PAGE = 105, PREV_PAGE = 106,
  W = 320, H = 240, BOLD = 0x100, SMLSIZE = 0x200, INVERS = 0x400, RIGHT = 0x800,
  TEXT = 0x10000, DIM = 0x20000, WARN = 0x30000, BAR = 0x40000, BAR_TEXT = 0x50000, BG = 0x60000,
}
local app = App.new(M, M.new(H.io), lcd, c, Messages)
local msg = app.messages

local function run(event, times)
  for i = 1, times or 1 do
    H.run(function() app:run(i == 1 and event or 0) end)
  end
end

local function pick(item)
  local at
  for i, v in ipairs(Messages.WHEEL) do if v == item then at = i end end
  if not at then return false end
  while msg.wheel ~= at do run(msg.wheel < at and c.NEXT or c.PREV) end
  run(c.ENTER)
  return true
end

local function answer(err)
  if err then io.write("err ", err, "\n")
  else io.write(string.format("ok %d %s %d\n", app.page, msg.view, msg.focus)) end
  io.flush()
end

for line in io.lines() do
  local cmd, rest = line:match("^(%S+)%s?(.*)$")
  if cmd == "key" then
    if c[rest] then run(c[rest]); answer() else answer("no such key") end
  elseif cmd == "run" then
    run(0, tonumber(rest) or 1); answer()
  elseif cmd == "focus" then
    local row, guard = tonumber(rest), 0
    while row and msg.focus ~= row and guard < 40 do
      run(msg.focus < row and c.NEXT or c.PREV); guard = guard + 1
    end
    answer(msg.focus ~= row and "row not reached" or nil)
  elseif cmd == "type" then
    local err
    if msg.view ~= "write" then err = "not writing" end
    for ch in rest:gmatch(".") do
      if not err and not pick(ch) then err = "not on the wheel: " .. ch end
    end
    answer(err)
  elseif cmd == "send" then
    if msg.view == "write" then pick("\1"); answer() else answer("not writing") end
  elseif cmd == "screen" then
    run(0)
    for _, t in ipairs(screen) do io.write("T ", (t:gsub("\n", " ")), "\n") end
    answer()
  elseif cmd == "quit" then
    H.cmd:write("Q\n"); H.cmd:flush()
    break
  else
    answer("unknown command")
  end
end
