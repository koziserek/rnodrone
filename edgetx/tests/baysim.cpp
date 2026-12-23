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
//   I <hex source hash> <hex text>   a message arrives over the air
//   Q          print "Q requests repeats sends announces <hex of last sent
//              text> <its time> <start-up settings saved>" and exit
//
// Messaging requests are served from the firmware's real inbox and peer
// list (LxmfStore.h); sending is recorded instead of going on air. Opcodes
// 0x60 (accepts any data, replies with its length) and 0x61 (replies with
// 900 bytes) exist only here, to test long transfers.

#include "../../firmware/microReticulum_Firmware/BayLinkService.h"
#include "../../firmware/microReticulum_Firmware/LxmfStore.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

struct FakeRNode {
  uint32_t freq = 0, bw = 0; uint8_t txp = 0, sf = 0, cr = 5, radio_on = 0;
  int sends = 0, sinks = 0, announces = 0, saved = 0;
  std::string last_text; uint32_t last_time = 0;
  std::string name = "RNode";
};

static LxmfStore store;

static size_t be32(uint8_t *o, uint32_t v) { o[0] = v >> 24; o[1] = v >> 16; o[2] = v >> 8; o[3] = v; return 4; }

static size_t fake_kiss_exec(void *ctx, const uint8_t *in, size_t in_len, uint8_t *out, size_t out_max) {
  FakeRNode *r = (FakeRNode *)ctx;
  size_t pos = 0, n = 0, len; uint8_t cmd; uint8_t d[16], o[4];
  while (baylink_kiss_next(in, in_len, &pos, &cmd, d, sizeof(d), &len)) {
    if ((cmd == 0x01 || cmd == 0x02) && len == 4) {
      uint32_t v = (uint32_t)d[0] << 24 | (uint32_t)d[1] << 16 | (uint32_t)d[2] << 8 | d[3];
      uint32_t *t = cmd == 0x01 ? &r->freq : &r->bw;
      if (v != 0) { *t = v; }
      be32(o, *t); n += baylink_kiss_build(out + n, out_max - n, cmd, o, 4);
    } else if (cmd == 0x03 && len == 1) {
      if (d[0] != 0xFF) { r->txp = d[0] >= 27 ? 27 : (d[0] >= 24 ? 24 : 20); }
      n += baylink_kiss_build(out + n, out_max - n, cmd, &r->txp, 1);
    } else if (cmd == 0x04 && len == 1) {
      if (d[0] != 0xFF) { r->sf = d[0]; }
      n += baylink_kiss_build(out + n, out_max - n, cmd, &r->sf, 1);
    } else if (cmd == 0x05 && len == 1) {
      if (d[0] != 0xFF) { r->cr = d[0]; }
      n += baylink_kiss_build(out + n, out_max - n, cmd, &r->cr, 1);
    } else if (cmd == 0x06 && len == 1) {
      if (d[0] != 0xFF) { r->radio_on = d[0]; }
      n += baylink_kiss_build(out + n, out_max - n, cmd, &r->radio_on, 1);
    } else if (cmd == 0x53) {
      // Like the firmware: saved only while the radio is on, and no reply
      if (r->radio_on) { r->saved = 1; }
    } else if (cmd == 0x54) {
      r->saved = 0;
    } else if (cmd == 0x23) {
      uint8_t rssi = 157 - 92;   // RNode reports RSSI + 157
      n += baylink_kiss_build(out + n, out_max - n, cmd, &rssi, 1);
    } else if (cmd == 0x50) {
      uint8_t v[2] = {1, 0x56};
      n += baylink_kiss_build(out + n, out_max - n, cmd, v, 2);
    }
  }
  return n;
}

static uint8_t fake_request(void *ctx, uint8_t opcode, const uint8_t *in, size_t in_len, uint8_t *out, size_t out_max, size_t *out_len) {
  FakeRNode *r = (FakeRNode *)ctx;
  switch (opcode) {
    case 0x60:   // test only
      r->sinks++;
      out[0] = (uint8_t)r->sinks; out[1] = (uint8_t)(in_len >> 8); out[2] = (uint8_t)in_len;
      *out_len = 3;
      return BAYLINK_OK;
    case 0x61: { // test only
      size_t n = 900 < out_max ? 900 : out_max;
      for (size_t i = 0; i < n; i++) { out[i] = (uint8_t)('a' + i % 26); }
      *out_len = n;
      return BAYLINK_OK;
    }
    case BAYLINK_OP_GET_IDENT:
      memset(out, 0x42, 16); memcpy(out + 16, r->name.data(), r->name.size());
      *out_len = 16 + r->name.size();
      return BAYLINK_OK;
    case BAYLINK_OP_SET_NAME:
      if (in_len == 0 || in_len > LXMF_NAME_MAX) { return BAYLINK_ERR_BAD_ARG; }
      r->name.assign((const char *)in, in_len);
      return BAYLINK_OK;
    case BAYLINK_OP_ANNOUNCE:
      if (!r->radio_on) { return BAYLINK_ERR_REFUSED; }
      r->announces++;
      return BAYLINK_OK;
    case BAYLINK_OP_PEER_LIST:
      *out_len = lxmf_store_peers(&store, out, out_max);
      return BAYLINK_OK;
    case BAYLINK_OP_MSG_SEND: {
      LxmfSendArgs a;
      if (!lxmf_parse_send(in, in_len, &a)) { return in_len > LXMF_SEND_HEADER ? BAYLINK_ERR_TOO_LARGE : BAYLINK_ERR_BAD_ARG; }
      if (!r->radio_on) { return BAYLINK_ERR_REFUSED; }
      bool known = false;
      for (int i = 0; i < LXMF_PEERS_MAX; i++) { if (store.peers[i].used && memcmp(store.peers[i].hash, a.destination, 16) == 0) { known = true; } }
      if (!known) { return BAYLINK_ERR_NOT_FOUND; }
      r->sends++; r->last_text.assign((const char *)a.content, a.content_len); r->last_time = a.time;
      return BAYLINK_OK;
    }
    case BAYLINK_OP_MSG_LIST:
      *out_len = lxmf_store_list(&store, out, out_max);
      return BAYLINK_OK;
    case BAYLINK_OP_MSG_GET:
      if (in_len != 1) { return BAYLINK_ERR_BAD_ARG; }
      *out_len = lxmf_store_get(&store, in[0], out, out_max);
      return *out_len ? BAYLINK_OK : BAYLINK_ERR_NOT_FOUND;
    case BAYLINK_OP_MSG_DELETE:
      if (in_len != 1) { return BAYLINK_ERR_BAD_ARG; }
      return lxmf_store_delete(&store, in[0]) ? BAYLINK_OK : BAYLINK_ERR_NOT_FOUND;
    default:
      return BAYLINK_ERR_UNKNOWN_OP;
  }
}

static std::vector<uint8_t> unhex(const char *h) {
  std::vector<uint8_t> v;
  for (size_t i = 0; h[i] && h[i + 1]; i += 2) { char b[3] = {h[i], h[i + 1], 0}; v.push_back((uint8_t)strtoul(b, NULL, 16)); }
  return v;
}

static BayLinkService svc;
static FakeRNode node;
static int drop_in = -1;
static int mute = 0;

static void period(const uint8_t *frame, size_t n, uint32_t now, std::string &reply) {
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
  BayLinkHost host = {&node, fake_kiss_exec, fake_request};
  baylink_service_init(&svc, &host, "RNode", 1, 86);

  // Two peers heard, one message waiting
  lxmf_store_init(&store);
  uint8_t h[16], mid[8] = {1};
  memset(h, 0xA1, 16); lxmf_store_peer_seen(&store, h, (const uint8_t *)"Anna", 4);
  memset(h, 0xB2, 16); lxmf_store_peer_seen(&store, h, (const uint8_t *)"Beat", 4);
  const char *first = "Hoi! Are you on the hill today?";
  lxmf_store_add(&store, h, mid, 1766500000, LXMF_FLAG_VERIFIED, (const uint8_t *)first, strlen(first));
  uint32_t injected = 0;

  char line[1024];
  while (fgets(line, sizeof(line), in)) {
    if (line[0] == 'Q') {
      fprintf(out, "Q %u %u %d %d ", svc.requests, svc.repeats, node.sends + node.sinks, node.announces);
      if (node.last_text.empty()) { fprintf(out, "-"); }
      for (unsigned char ch : node.last_text) { fprintf(out, "%02X", ch); }
      fprintf(out, " %u %d\n", node.last_time, node.saved); fflush(out); break;
    }
    if (line[0] == 'I') {
      char hs[64] = "", ht[900] = "";
      if (sscanf(line + 1, "%63s %899s", hs, ht) == 2) {
        std::vector<uint8_t> src = unhex(hs), text = unhex(ht);
        src.resize(16, 0);
        uint8_t mid[8] = {0xEE, (uint8_t)(++injected), 0, 0, 0, 0, 0, 0};
        lxmf_store_add(&store, src.data(), mid, 1766500100 + injected, LXMF_FLAG_UNKNOWN, text.data(), text.size());
        uint8_t note[2] = {LXMF_NOTIFY_MESSAGE, (uint8_t)lxmf_store_unread(&store)};
        baylink_service_notify(&svc, note, 2);
      }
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
