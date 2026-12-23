-- TNS|RNode|TNE
-- EdgeTX tool for an RNode module (RadioMaster Bandit Nano with the rnodrone
-- firmware) in the external module bay. The model's external module must be
-- set to CRSF. Not yet tested on a radio.

local app

local function init()
  local base = "/SCRIPTS/TOOLS/rnode/"
  local baylink = assert(loadScript(base .. "baylink.lua"))()
  local App = assert(loadScript(base .. "app.lua"))()
  local Messages = assert(loadScript(base .. "messages.lua"))()
  local io = {
    push = function(command, bytes) return crossfireTelemetryPush(command, bytes) end,
    pop = function() return crossfireTelemetryPop() end,
    now = function() return getTime() * 10 end,   -- getTime() counts 10 ms ticks
    time = function() return getRtcTime() end,    -- the radio's clock, seconds since 1970
  }
  app = App.new(baylink, baylink.new(io), lcd, {
    NEXT = EVT_VIRTUAL_NEXT, PREV = EVT_VIRTUAL_PREV,
    ENTER = EVT_VIRTUAL_ENTER, EXIT = EVT_VIRTUAL_EXIT,
    NEXT_PAGE = EVT_VIRTUAL_NEXT_PAGE, PREV_PAGE = EVT_VIRTUAL_PREV_PAGE,
    W = LCD_W, H = LCD_H,
    BOLD = BOLD, SMLSIZE = SMLSIZE, INVERS = INVERS, RIGHT = RIGHT,
    TEXT = COLOR_THEME_SECONDARY1, DIM = COLOR_THEME_DISABLED,
    WARN = COLOR_THEME_WARNING, BAR = COLOR_THEME_SECONDARY1, BAR_TEXT = COLOR_THEME_PRIMARY2,
    BG = COLOR_THEME_SECONDARY3,
  }, Messages)
end

local function run(event)
  return app:run(event)
end

return { init = init, run = run }
