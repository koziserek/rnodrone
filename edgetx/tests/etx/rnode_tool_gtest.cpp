// Runs the RNode tool inside EdgeTX's own native build (the "gtests-radio"
// binary of the V12 target): EdgeTX's Lua interpreter and API, its CRSF
// telemetry buffers and its screen drawing, against the module's real
// link service with a stand-in RNode behind it.
//
// This file is compiled as part of EdgeTX's tests; see run_in_edgetx.sh.
// RNODRONE_EDGETX_DIR must be defined as the path of this project's
// edgetx/ directory, which serves as the radio's SD card.

// "gtests.h" is included by the wrapper file that run_in_edgetx.sh writes
// into EdgeTX's tests directory, where that header lives.

#if defined(LUA) && defined(COLORLCD)

#include "edgetx.h"
#include "lua/lua_api.h"
#include "bitmapbuffer.h"
#include "telemetry/telemetry.h"
#include "pulses/pulses.h"
#include "location.h"

#include "../fake_module.h"

::testing::AssertionResult __luaExecStr(const char * str);
#define luaRun(code) ASSERT_TRUE(__luaExecStr(code))

static BayLinkService rnodeSvc;
static FakeRNode rnodeNode;
static uint32_t rnodeNowMs = 0;

// One radio period: a frame to the module, and its answer into the queue
// EdgeTX hands to Lua (as crossfire.cpp does for frames it does not know).
static void rnodePeriod(const uint8_t* frame, size_t n)
{
  fake_module_tick(&rnodeSvc, &rnodeNode);
  bool lineFree = false;
  for (size_t i = 0; i < n; i++) {
    if (baylink_service_rx(&rnodeSvc, frame[i])) lineFree = true;
  }
  if (lineFree) {
    uint8_t out[CRSF_FRAME_MAX];
    size_t m = baylink_service_next_tx(&rnodeSvc, rnodeNowMs, out);
    if (m > 0) pushTelemetryDataToQueues(out + 1, m - 2);
  }
  rnodeNowMs += 4;
}

// What happens between two runs of the script: 20 ms, five radio periods.
static void rnodePump()
{
  int done = 0;
  if (!outputTelemetryBuffer.isAvailable()) {
    // The frame the script pushed with crossfireTelemetryPush()
    rnodePeriod(outputTelemetryBuffer.data, outputTelemetryBuffer.size);
    outputTelemetryBuffer.reset();
    done = 1;
  }
  uint8_t ch[22] = {0}, f[CRSF_FRAME_MAX];
  size_t n = crsf_build(f, CRSF_SYNC, CRSF_TYPE_RC_CHANNELS, ch, 22);
  for (; done < 5; done++) rnodePeriod(f, n);
  g_tmr10ms += 2;
}

static ::testing::AssertionResult rnodeStep(const char* event, int times = 1)
{
  char code[96];
  for (int i = 0; i < times; i++) {
    snprintf(code, sizeof(code), "step(%s)", i == 0 ? event : "0");
    auto r = __luaExecStr(code);
    if (!r) return r;
    rnodePump();
  }
  return ::testing::AssertionSuccess();
}
#define STEP(...) ASSERT_TRUE(rnodeStep(__VA_ARGS__))

TEST(RNodeTool, runsInEdgeTX)
{
  simuFatfsSetPaths(RNODRONE_EDGETX_DIR, nullptr);

  // The module, with two peers, two propagation nodes and one message waiting
  BayLinkHost host = {&rnodeNode, fake_kiss_exec, fake_request, fake_live_caps};
  baylink_service_init(&rnodeSvc, &host, "RNode", 1, 86);
  fake_module_seed();

  // A screen to draw on, as the standalone script window provides
  BitmapBuffer* screen = new BitmapBuffer(BMP_RGB565, LCD_W, LCD_H);
  luaLcdBuffer = screen;
  luaLcdAllowed = true;
  g_rtcTime = 1766500000;
  outputTelemetryBuffer.reset();

  // EdgeTX interrupts mixer and function scripts that run for longer than
  // 50 ms by yielding from a hook, which cannot be done from this test's
  // plain calls. A tool runs in its own Lua state without that hook, so
  // take it off here for the duration of the test.
  extern lua_State* lsScripts;
  ASSERT_TRUE(__luaExecStr("rc = 0"));
  lua_Hook savedHook = lua_gethook(lsScripts);
  int savedMask = lua_gethookmask(lsScripts), savedCount = lua_gethookcount(lsScripts);
  lua_sethook(lsScripts, nullptr, 0, 0);

  // Load the tool the way the Tools menu does, and record what it draws
  luaRun(
    "seen = {} "
    "local real = lcd "
    "lcd = setmetatable({ drawText = function(x, y, t, f) seen[#seen + 1] = tostring(t); return real.drawText(x, y, t, f) end }, { __index = real }) "
    "tool = assert(loadScript('/SCRIPTS/TOOLS/RNode.lua'))() "
    "function step(ev) seen = {}; rc = tool.run(ev) end "
    "function shows(p) for _, t in ipairs(seen) do if string.find(t, p, 1, true) then return true end end return false end "
    "function need(p) if not shows(p) then error('not on screen: ' .. p .. ' | ' .. table.concat(seen, ' | ')) end end "
    "tool.init()");

  // Without a CRSF module configured, the tool says so
  moduleState[EXTERNAL_MODULE].protocol = PROTOCOL_CHANNELS_NONE;
  moduleState[INTERNAL_MODULE].protocol = PROTOCOL_CHANNELS_NONE;
  STEP("0", 3);
  luaRun("need('No CRSF module')");

  // With the external module set to CRSF: status page
  moduleState[EXTERNAL_MODULE].protocol = PROTOCOL_CHANNELS_CROSSFIRE;
  STEP("0", 150);
  luaRun("need('Firmware') need('1.86') need('Off')");
  EXPECT_GT(rnodeSvc.requests, 0u);

  // Radio page: defaults are the lowest power step and 869.525 MHz
  STEP("EVT_VIRTUAL_NEXT_PAGE");
  luaRun("need('869.5250 MHz') need('20 dBm (100 mW)') need('[ Apply ]')");

  // Turn the radio on: sixth row, edit, turn, accept; then Apply
  STEP("EVT_VIRTUAL_NEXT", 1);
  for (int i = 0; i < 4; i++) STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 100);
  luaRun("need('Applied')");
  EXPECT_EQ(rnodeNode.freq, 869525000u);
  EXPECT_EQ(rnodeNode.bw, 125000u);
  EXPECT_EQ(rnodeNode.sf, 8);
  EXPECT_EQ(rnodeNode.txp, 20);
  EXPECT_EQ(rnodeNode.radio_on, 1);

  // Messages page: the waiting message, then read it
  STEP("EVT_VIRTUAL_NEXT_PAGE");
  STEP("0", 80);
  luaRun("need('[ New message ]') need('[ Fetch from a node ]') need('* Beat')");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 40);
  luaRun("need('From Beat') need('Hoi! Are you on the hill today?')");
  STEP("EVT_VIRTUAL_EXIT");

  // Write "a" to Anna and send it
  STEP("EVT_VIRTUAL_PREV");
  STEP("EVT_VIRTUAL_PREV");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 2);
  luaRun("need('[ Announce this node ]') need('Anna')");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 2);
  luaRun("need('To Anna')");
  STEP("EVT_VIRTUAL_ENTER");                             // the wheel starts at "a"
  for (int i = 0; i < 3; i++) STEP("EVT_VIRTUAL_PREV");  // back to [send]
  luaRun("need('[send]') need('a_')");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 80);
  luaRun("need('Sent to Anna')");
  EXPECT_EQ(rnodeNode.sends, 1);
  EXPECT_EQ(rnodeNode.last_text, "a");
  EXPECT_EQ(rnodeNode.last_time, 1766500000u);          // the radio's clock
  // The module reports later that Anna confirmed it
  STEP("0", 40);
  luaRun("need('Delivered to Anna')");

  // A long message: 288 characters, one more than fits a single packet
  STEP("EVT_VIRTUAL_ENTER");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  luaRun("need('To Anna')");
  for (int i = 0; i < 288; i++) STEP("EVT_VIRTUAL_ENTER");
  luaRun("need('288/1000  long')");
  for (int i = 0; i < 3; i++) STEP("EVT_VIRTUAL_PREV");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 40);
  luaRun("need('Sending to Anna...')");
  EXPECT_EQ(rnodeNode.long_sends, 1);
  EXPECT_EQ(rnodeNode.last_text, std::string(288, 'a'));
  STEP("0", 120);
  luaRun("need('Delivered to Anna')");

  // Fetch from a propagation node: choose Hilltop, then fetch
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 20);
  luaRun("need('[ Fetch messages ]') need('Hilltop')");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_NEXT");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 40);
  luaRun("need('> Hilltop')");
  STEP("EVT_VIRTUAL_PREV");
  STEP("EVT_VIRTUAL_PREV");
  STEP("EVT_VIRTUAL_ENTER");
  STEP("0", 30);
  luaRun("need('[ Fetch from Hilltop ]') need('Fetching from Hilltop...')");
  STEP("0", 120);
  luaRun("need('Fetched 2')");
  EXPECT_EQ(rnodeNode.fetches, 1);
  STEP("0", 40);
  luaRun("need('* Anna')");

  // EXIT in the list leaves the tool
  STEP("EVT_VIRTUAL_EXIT");
  luaRun("assert(rc ~= 0, 'tool did not exit')");

  luaRun("lcd = nil tool = nil step = nil shows = nil need = nil seen = nil");
  lua_sethook(lsScripts, savedHook, savedMask, savedCount);
  luaLcdAllowed = false;
  luaLcdBuffer = nullptr;
  delete screen;
  moduleState[EXTERNAL_MODULE].protocol = PROTOCOL_CHANNELS_NONE;
  outputTelemetryBuffer.reset();
  simuFatfsSetPaths(TESTS_PATH, nullptr);
}

#endif
