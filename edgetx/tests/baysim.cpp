// Module simulator for the Lua link tests: the real module-side service
// (BayLinkService.h) behind a line-based interface.
//
// Reads commands on the file named by argv[1], writes replies to argv[2]:
//
//   S <now_ms> <periods> <hex payload | ->   one script run: the radio sends
//        the Lua frame (if any) and then RC channel frames, `periods` radio
//        periods of 4 ms in total. Reply: "R" followed by every frame the
//        module sent, each as hex of <type><payload> (what EdgeTX's
//        crossfireTelemetryPop returns), or "R -".
//   D <n>      lose the n-th next frame from the module (0 = the next one)
//   M <n>      lose the next n frames from the module (a silent module)
//   F <0|1>    outcome of long messages from now on: not delivered or delivered
//   C <0|1>    short messages from now on: not confirmed or confirmed
//   T <0|1>    the module is not, or is, in standalone mode
//   P <outcome> <n>   fetching from the propagation node from now on: its
//              outcome (0 done, 1 failed, 2 refused) and the messages waiting there
//   I <hex source hash> <hex text>   a message arrives over the air
//   Q          print "Q requests repeats sends announces <hex of last sent
//              text> <its time> <start-up settings saved> <long messages> <fetches>
//              <first byte of the chosen propagation node, or 0>" and exit
//
// The module behind the service is the stand-in in fake_module.h.

#include "fake_module.h"
#include <cstdio>

static BayLinkService svc;
static FakeRNode node;
static int drop_in = -1;
static int mute = 0;

static void period(const uint8_t *frame, size_t n, uint32_t now, std::string &reply) {
  fake_module_tick(&svc, &node);
  bool free_line = false;
  for (size_t i = 0; i < n; i++) { if (baylink_service_rx(&svc, frame[i])) { free_line = true; } }
  if (!free_line) { return; }
  uint8_t out[CRSF_FRAME_MAX];
  size_t m = baylink_service_next_tx(&svc, now, out);
  if (m == 0) { return; }
  if (mute > 0) { mute--; return; }
  if (drop_in == 0) { drop_in = -1; return; }
  if (drop_in > 0) { drop_in--; }
  // EdgeTX hands Lua the frame without address, length and CRC
  reply += ' ';
  char hex[3];
  for (size_t i = 2; i + 1 < m; i++) { snprintf(hex, sizeof(hex), "%02X", out[i]); reply += hex; }
}

int main(int argc, char **argv) {
  if (argc != 3) { fprintf(stderr, "usage: baysim <command file> <reply file>\n"); return 2; }
  FILE *in = fopen(argv[1], "r");
  FILE *out = fopen(argv[2], "w");
  if (!in || !out) { perror("open"); return 2; }
  BayLinkHost host = {&node, fake_kiss_exec, fake_request, fake_live_caps};
  baylink_service_init(&svc, &host, "RNode", 1, 86);

  fake_module_seed();
  uint32_t injected = 0;

  char line[1024];
  while (fgets(line, sizeof(line), in)) {
    if (line[0] == 'Q') {
      fprintf(out, "Q %u %u %d %d ", svc.requests, svc.repeats, node.sends + node.sinks, node.announces);
      if (node.last_text.empty()) { fprintf(out, "-"); }
      for (unsigned char ch : node.last_text) { fprintf(out, "%02X", ch); }
      fprintf(out, " %u %d %d %d %d\n", node.last_time, node.saved, node.long_sends, node.fetches,
              fake_pnodes.has_selected ? fake_pnodes.selected[0] : 0); fflush(out); break;
    }
    if (line[0] == 'I') {
      char hs[64] = "", ht[900] = "";
      if (sscanf(line + 1, "%63s %899s", hs, ht) == 2) {
        std::vector<uint8_t> src = unhex(hs), text = unhex(ht);
        src.resize(16, 0);
        uint8_t mid[8] = {0xEE, (uint8_t)(++injected), 0, 0, 0, 0, 0, 0};
        lxmf_store_add(&fake_store, src.data(), mid, 1766500100 + injected, LXMF_FLAG_UNKNOWN, text.data(), text.size());
        fake_note(&node, 0, LXMF_NOTIFY_MESSAGE, (uint8_t)lxmf_store_unread(&fake_store));
      }
      fprintf(out, "OK\n"); fflush(out); continue;
    }
    if (line[0] == 'F') { node.long_result = atoi(line + 1); fprintf(out, "OK\n"); fflush(out); continue; }
    if (line[0] == 'C') { node.short_result = atoi(line + 1) ? LXMF_SENT_DELIVERED : LXMF_SENT_UNCONFIRMED; fprintf(out, "OK\n"); fflush(out); continue; }
    if (line[0] == 'T') { node.standalone = atoi(line + 1) != 0; fprintf(out, "OK\n"); fflush(out); continue; }
    if (line[0] == 'P') {
      int outcome = 0, waiting = 0;
      if (sscanf(line + 1, "%d %d", &outcome, &waiting) == 2) { node.fetch_outcome = outcome; node.fetch_waiting = waiting; }
      fprintf(out, "OK\n"); fflush(out); continue;
    }
    if (line[0] == 'M') { mute = atoi(line + 1); fprintf(out, "OK\n"); fflush(out); continue; }
    if (line[0] == 'D') { drop_in = atoi(line + 1); fprintf(out, "OK\n"); fflush(out); continue; }
    if (line[0] != 'S') { continue; }
    unsigned long now; int periods; char hex[512] = "";
    if (sscanf(line + 1, "%lu %d %511s", &now, &periods, hex) < 2) { continue; }
    std::string reply = "R";
    int done = 0;
    if (hex[0] && hex[0] != '-') {
      // The frame as EdgeTX builds it from crossfireTelemetryPush
      std::vector<uint8_t> p = unhex(hex);
      if (p.size() >= 1) {
        uint8_t f[CRSF_FRAME_MAX + 8];
        size_t n = crsf_build(f, CRSF_ADDR_MODULE, p[0], p.data() + 1, p.size() - 1);
        if (n > 0) { period(f, n, (uint32_t)now, reply); now += 4; done = 1; }
      }
    }
    uint8_t ch[22] = {0}, f[CRSF_FRAME_MAX];
    size_t n = crsf_build(f, CRSF_SYNC, CRSF_TYPE_RC_CHANNELS, ch, 22);
    for (; done < periods; done++) { period(f, n, (uint32_t)now, reply); now += 4; }
    if (reply.size() == 1) { reply += " -"; }
    fprintf(out, "%s\n", reply.c_str()); fflush(out);
  }
  return 0;
}
