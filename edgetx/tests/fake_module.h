// A stand-in for the RNode firmware behind the bay-link service, shared by
// the module simulator (baysim.cpp) and the test that runs the tool inside
// EdgeTX (etx/rnode_tool_gtest.cpp).
//
// Radio settings follow the firmware's KISS handlers. Messaging requests
// are served from the firmware's real inbox and peer list (LxmfStore.h);
// sending is recorded instead of going on air. Opcodes 0x60 (accepts any
// data, replies with its length) and 0x61 (replies with 900 bytes) exist
// only here, to test long transfers.

#ifndef FAKE_MODULE_H
#define FAKE_MODULE_H

#include "../../firmware/microReticulum_Firmware/BayLinkService.h"
#include "../../firmware/microReticulum_Firmware/LxmfStore.h"
#include <cstdlib>
#include <string>
#include <vector>

struct FakeRNode {
  uint32_t freq = 0, bw = 0; uint8_t txp = 0, sf = 0, cr = 5, radio_on = 0;
  int sends = 0, sinks = 0, announces = 0, saved = 0;
  std::string last_text; uint32_t last_time = 0;
  // A long message is on its way for some periods, then its outcome is notified
  int long_sends = 0, long_result = 1, long_left = -1;
  std::string name = "RNode";
};

static LxmfStore fake_store;

static inline size_t be32(uint8_t *o, uint32_t v) { o[0] = v >> 24; o[1] = v >> 16; o[2] = v >> 8; o[3] = v; return 4; }

static inline size_t fake_kiss_exec(void *ctx, const uint8_t *in, size_t in_len, uint8_t *out, size_t out_max) {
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

static inline uint8_t fake_request(void *ctx, uint8_t opcode, const uint8_t *in, size_t in_len, uint8_t *out, size_t out_max, size_t *out_len) {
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
      *out_len = lxmf_store_peers(&fake_store, out, out_max);
      return BAYLINK_OK;
    case BAYLINK_OP_MSG_SEND: {
      LxmfSendArgs a;
      if (!lxmf_parse_send(in, in_len, &a)) { return in_len > LXMF_SEND_HEADER ? BAYLINK_ERR_TOO_LARGE : BAYLINK_ERR_BAD_ARG; }
      if (!r->radio_on) { return BAYLINK_ERR_REFUSED; }
      bool known = false;
      for (int i = 0; i < LXMF_PEERS_MAX; i++) { if (fake_store.peers[i].used && memcmp(fake_store.peers[i].hash, a.destination, 16) == 0) { known = true; } }
      if (!known) { return BAYLINK_ERR_NOT_FOUND; }
      if (lxmf_send_is_long(&a)) {
        if (r->long_left >= 0) { return BAYLINK_ERR_BUSY; }
        r->long_sends++; r->long_left = 600;
      }
      r->sends++; r->last_text.assign((const char *)a.content, a.content_len); r->last_time = a.time;
      return BAYLINK_OK;
    }
    case BAYLINK_OP_MSG_LIST:
      *out_len = lxmf_store_list(&fake_store, out, out_max);
      return BAYLINK_OK;
    case BAYLINK_OP_MSG_GET:
      if (in_len != 1) { return BAYLINK_ERR_BAD_ARG; }
      *out_len = lxmf_store_get(&fake_store, in[0], out, out_max);
      return *out_len ? BAYLINK_OK : BAYLINK_ERR_NOT_FOUND;
    case BAYLINK_OP_MSG_DELETE:
      if (in_len != 1) { return BAYLINK_ERR_BAD_ARG; }
      return lxmf_store_delete(&fake_store, in[0]) ? BAYLINK_OK : BAYLINK_ERR_NOT_FOUND;
    default:
      return BAYLINK_ERR_UNKNOWN_OP;
  }
}

static inline std::vector<uint8_t> unhex(const char *h) {
  std::vector<uint8_t> v;
  for (size_t i = 0; h[i] && h[i + 1]; i += 2) { char b[3] = {h[i], h[i + 1], 0}; v.push_back((uint8_t)strtoul(b, NULL, 16)); }
  return v;
}

// Call once per radio period: reports the outcome of a long message when
// its time has come.
static inline void fake_module_tick(BayLinkService *svc, FakeRNode *r) {
  if (r->long_left < 0) { return; }
  if (r->long_left-- > 0) { return; }
  uint8_t note[2] = {LXMF_NOTIFY_SENT, (uint8_t)r->long_result};
  baylink_service_notify(svc, note, 2);
}

// Two peers heard, one message waiting
static inline void fake_module_seed() {
  lxmf_store_init(&fake_store);
  uint8_t h[16], mid[8] = {1};
  memset(h, 0xA1, 16); lxmf_store_peer_seen(&fake_store, h, (const uint8_t *)"Anna", 4);
  memset(h, 0xB2, 16); lxmf_store_peer_seen(&fake_store, h, (const uint8_t *)"Beat", 4);
  const char *first = "Hoi! Are you on the hill today?";
  lxmf_store_add(&fake_store, h, mid, 1766500000, LXMF_FLAG_VERIFIED, (const uint8_t *)first, strlen(first));
}

#endif
