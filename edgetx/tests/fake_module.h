// A stand-in for the RNode firmware behind the bay-link service, shared by
// the module simulator (baysim.cpp) and the test that runs the tool inside
// EdgeTX (etx/rnode_tool_gtest.cpp).
//
// Radio settings follow the firmware's KISS handlers. Messaging requests
// are served from the firmware's real inbox, peer list and propagation
// node list (LxmfStore.h, LxmfPropagation.h); sending and fetching are
// recorded instead of going on air, and their outcomes are notified after
// a while, as the firmware does. Opcodes 0x60 (accepts any
// data, replies with its length) and 0x61 (replies with 900 bytes) exist
// only here, to test long transfers.

#ifndef FAKE_MODULE_H
#define FAKE_MODULE_H

#include "../../firmware/microReticulum_Firmware/BayLinkService.h"
#include "../../firmware/microReticulum_Firmware/LxmfStore.h"
#include "../../firmware/microReticulum_Firmware/LxmfSend.h"
#include "../../firmware/microReticulum_Firmware/LxmfPropagation.h"
#include <cstdlib>
#include <string>
#include <vector>

struct FakeRNode {
  uint32_t freq = 0, bw = 0; uint8_t txp = 0, sf = 0, cr = 5, radio_on = 0;
  int sends = 0, sinks = 0, announces = 0, saved = 0;
  std::string last_text; uint32_t last_time = 0;
  // A long message is on its way for some periods, then its outcome is notified
  int long_sends = 0, long_result = 1, long_left = -1;
  // A short message is confirmed (or not) after some periods
  int short_result = LXMF_SENT_DELIVERED;
  uint8_t tag_counter = 0, long_tag = 0;
  // Fetching from the propagation node: outcome, and messages waiting there
  int fetches = 0, fetch_outcome = LXMF_SYNC_DONE, fetch_waiting = 2, fetch_left = -1, fetched_total = 0;
  // Notifications on their way: periods left, then the bytes
  struct Note { int left; uint8_t data[4]; uint8_t len; };
  std::vector<Note> notes;
  std::string name = "RNode";
  // Standalone mode (start-up settings in effect); without it the firmware
  // refuses to announce, send and fetch
  bool standalone = true;
};

static LxmfStore fake_store;
static LxmfPnodes fake_pnodes;

static inline void fake_note(FakeRNode *r, int after, uint8_t a, uint8_t b, int c = -1, int d = -1) {
  FakeRNode::Note n = {after, {a, b, (uint8_t)(c < 0 ? 0 : c), (uint8_t)(d < 0 ? 0 : d)}, (uint8_t)(d >= 0 ? 4 : (c >= 0 ? 3 : 2))};
  r->notes.push_back(n);
}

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

static inline uint8_t fake_live_caps(void *ctx) {
  return ((FakeRNode *)ctx)->standalone ? BAYLINK_CAP_STANDALONE : 0;
}

static inline uint8_t fake_request(void *ctx, uint8_t opcode, const uint8_t *in, size_t in_len, uint8_t *out, size_t out_max, size_t *out_len) {
  FakeRNode *r = (FakeRNode *)ctx;
  if (!r->standalone && (opcode == BAYLINK_OP_ANNOUNCE || opcode == BAYLINK_OP_MSG_SEND || opcode == BAYLINK_OP_MSG_FETCH)) {
    return BAYLINK_ERR_NO_TRANSPORT;
  }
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
        if (r->long_left >= 0 || r->fetch_left >= 0) { return BAYLINK_ERR_BUSY; }
        r->long_sends++; r->long_left = 600;
        r->long_tag = lxmf_send_next_tag(&r->tag_counter);
        out[0] = r->long_tag;
      } else {
        out[0] = lxmf_send_next_tag(&r->tag_counter);
        fake_note(r, 500, LXMF_NOTIFY_SENT, (uint8_t)r->short_result, out[0]);
      }
      *out_len = 1;
      r->sends++; r->last_text.assign((const char *)a.content, a.content_len); r->last_time = a.time;
      return BAYLINK_OK;
    }
    case BAYLINK_OP_PN_LIST:
      *out_len = lxmf_pn_list(&fake_pnodes, out, out_max);
      return *out_len ? BAYLINK_OK : BAYLINK_ERR_TOO_LARGE;
    case BAYLINK_OP_PN_SET:
      if (in_len != 0 && in_len != LXMF_HASH_LEN) { return BAYLINK_ERR_BAD_ARG; }
      lxmf_pn_select(&fake_pnodes, in_len ? in : NULL);
      return BAYLINK_OK;
    case BAYLINK_OP_MSG_FETCH:
      if (in_len != 0 || !fake_pnodes.has_selected) { return BAYLINK_ERR_BAD_ARG; }
      if (!r->radio_on) { return BAYLINK_ERR_REFUSED; }
      if (r->fetch_left >= 0 || r->long_left >= 0) { return BAYLINK_ERR_BUSY; }
      r->fetches++; r->fetch_left = 600;
      return BAYLINK_OK;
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

// Call once per radio period: ends the long message and the fetch when
// their time has come, and hands the link the notifications that are due,
// one at a time.
static inline void fake_module_tick(BayLinkService *svc, FakeRNode *r) {
  if (r->long_left >= 0 && r->long_left-- == 0) {
    fake_note(r, 0, LXMF_NOTIFY_SENT, (uint8_t)(r->long_result ? LXMF_SENT_DELIVERED : LXMF_SENT_FAILED), r->long_tag);
  }
  if (r->fetch_left >= 0 && r->fetch_left-- == 0) {
    int fetched = 0;
    if (r->fetch_outcome == LXMF_SYNC_DONE) {
      // Like the firmware: a few per fetch, the rest stay at the node
      uint8_t from[16]; memset(from, 0xA1, 16);
      while (fetched < LXMF_PN_WANT_MAX && r->fetch_waiting > 0) {
        std::string text = "Left at the node " + std::to_string(++r->fetched_total);
        uint8_t mid[8] = {0xF0, (uint8_t)r->fetched_total, 0, 0, 0, 0, 0, 0};
        lxmf_store_add(&fake_store, from, mid, 1766400000 + r->fetched_total, LXMF_FLAG_VERIFIED, (const uint8_t *)text.data(), text.size());
        fetched++; r->fetch_waiting--;
      }
      if (fetched > 0) { fake_note(r, 0, LXMF_NOTIFY_MESSAGE, (uint8_t)lxmf_store_unread(&fake_store)); }
      fake_note(r, 0, LXMF_NOTIFY_SYNC, LXMF_SYNC_DONE, fetched, r->fetch_waiting);
    } else {
      fake_note(r, 0, LXMF_NOTIFY_SYNC, (uint8_t)r->fetch_outcome, 0, 0);
    }
  }
  bool handed = false;
  for (size_t i = 0; i < r->notes.size(); i++) {
    if (r->notes[i].left > 0) { r->notes[i].left--; continue; }
    if (handed) { continue; }
    if (baylink_service_notify(svc, r->notes[i].data, r->notes[i].len)) { r->notes.erase(r->notes.begin() + i); i--; }
    handed = true;
  }
}

// Two peers and two propagation nodes heard, none chosen, one message waiting
static inline void fake_module_seed() {
  lxmf_store_init(&fake_store);
  lxmf_pn_init(&fake_pnodes);
  uint8_t pn[16];
  memset(pn, 0xD1, 16); lxmf_pn_seen(&fake_pnodes, pn, (const uint8_t *)"Hilltop", 7);
  memset(pn, 0xD2, 16); lxmf_pn_seen(&fake_pnodes, pn, NULL, 0);
  uint8_t h[16], mid[8] = {1};
  memset(h, 0xA1, 16); lxmf_store_peer_seen(&fake_store, h, (const uint8_t *)"Anna", 4);
  memset(h, 0xB2, 16); lxmf_store_peer_seen(&fake_store, h, (const uint8_t *)"Beat", 4);
  const char *first = "Hoi! Are you on the hill today?";
  lxmf_store_add(&fake_store, h, mid, 1766500000, LXMF_FLAG_VERIFIED, (const uint8_t *)first, strlen(first));
}

#endif
