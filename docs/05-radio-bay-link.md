# Radio-bay link

How the HelloRadio V12 (stock EdgeTX) and the Bandit Nano exchange configuration and messages.
Status: framing and message transport are implemented and tested on the host
(`BayLink.h`, `tests/test_bay_link.cpp` in the firmware submodule). The serial driver on the
module, the request handlers and the Lua tool are not written yet. Nothing is tested on hardware.

## Why CRSF

EdgeTX already speaks CRSF to an external module on the bay's S.Port pin, the only bay signal
the Bandit's ESP32 uses (GPIO13). Lua scripts can send and receive arbitrary CRSF frames
(`crossfireTelemetryPush` / `crossfireTelemetryPop`), which is how the ELRS configuration script
works. Using it means no EdgeTX changes for configuration and messaging.

Facts taken from the EdgeTX source:

| Item | Value |
|---|---|
| Serial format | 8N1, half duplex on one wire, 400 kbaud by default (115200 to 5.25 M selectable) |
| Radio to module | One frame per period (4 ms at 400 kbaud): RC channels, or one Lua frame instead |
| Largest frame from Lua | 64 bytes including address, length, type and CRC |
| Largest frame to Lua | 64 bytes (CRSF limit) |
| Unknown frame types | Passed to Lua unchanged |
| Module detection | Radio sends a device ping (`0x28`); a device-info reply (`0x29`) sets the module name |

## Layers

1. **CRSF frame:** `[address] [len] [type] [payload] [crc8]`, CRC-8/DVB-S2 over type and payload.
2. **Bay-link fragment:** CRSF type `0x72` with the extended header, so EdgeTX hands it to Lua:

   `[dest] [origin] [opcode] [txn] [frag] [data, up to 55 bytes]`

   `frag` has bit 7 set on the last fragment and the fragment index in bits 0 to 6.
3. **Message:** opcode, transaction id and up to 1024 bytes of data, in up to 19 fragments.

The radio sends requests. The module answers with `opcode | 0x80`, the same transaction id and
a status byte first. The module may also send notifications (`0x7F`) at any time, for example
when a message arrives.

## Operations

Every response starts with a status byte (0 = OK); the layouts below are what follows it.
Multi-byte numbers are big-endian. A hash is a 16-byte LXMF address.

| Opcode | Name | Request | Response |
|---|---|---|---|
| `0x01` | HELLO | none | protocol version, firmware major, minor, capabilities (bit 0 KISS tunnel, bit 1 messaging, bit 2 standalone mode, read at each HELLO), max message length (2) |
| `0x10` | KISS | KISS byte stream | KISS byte stream (see below) |
| `0x30` | GET_IDENT | none | this node's hash, display name |
| `0x31` | SET_NAME | name, 1 to 24 bytes | none |
| `0x32` | ANNOUNCE | none | none |
| `0x40` | PEER_LIST | none | count, then per peer, most recently heard first: hash, name length, name |
| `0x44` | PN_LIST | none | count, then per propagation node: flags (`0x01` chosen, `0x02` heard since power-up), hash, name length, name. The chosen node comes first, the others most recently heard first |
| `0x45` | PN_SET | hash of the node to fetch from, or nothing for none | none |
| `0x50` | MSG_SEND | destination hash, time (4, seconds since 1970, from the radio's clock), text (1 to 1000 bytes) | the message's tag (1 to 255). Text of up to 287 bytes is sent at once as a single packet. Longer text is delivered over a link: `OK` means the attempt has started, `BUSY` that another long message or a fetch is still running. The outcome follows as a notification with the same tag |
| `0x51` | MSG_LIST | none | count, then per message, newest first: id, flags, sender hash, time (4), length (2) |
| `0x52` | MSG_GET | id | flags, sender hash, time (4), text; marks the message read |
| `0x53` | MSG_DELETE | id | none |
| `0x54` | MSG_FETCH | none | none. Starts a fetch from the chosen propagation node: `OK` means it has started, `BAD_ARG` that no node is chosen, `NOT_FOUND` that the node is not reachable yet, `BUSY` that a fetch or a long message is still running. The outcome follows as a notification |
| `0x7F` | NOTIFY | (module to radio) | type `0x01` new message, followed by the number of unread messages; type `0x02` outcome of a sent message, followed by the outcome (1 confirmed by the recipient, 0 long message not delivered, 2 short message not confirmed in time) and the message's tag; type `0x03` a fetch ended, followed by the outcome (0 done, 1 failed, 2 refused by the node), the number of messages fetched and the number left at the node |

The module queues notifications and hands them to the link one at a time, so two that arise
together both arrive.

Message flags: `0x01` signature verified, `0x02` sender unknown so the signature could not be
checked, `0x04` read, `0x08` text cut short.

Status codes used by messaging: 7 (no transport) for ANNOUNCE, MSG_SEND and MSG_FETCH while the
module is not in standalone mode, 3 (busy) while the Reticulum stack is not up, 4 (too large),
5 (not found) for an unknown message id or a recipient the module has not heard an announce
from (it then asks the network for a path, so a later attempt may succeed), 6 (refused) when
the radio is off.

## KISS tunnel

Radio settings and status are not redefined. A `KISS` request carries a KISS byte stream
exactly as a host computer would send it to an RNode over USB (for example `C0 01 33 D3 E6 08 C0`
to set 869.525 MHz), and the response carries the KISS frames the firmware produced in reply.
The module feeds the request into its existing command parser, so frequency, bandwidth,
spreading factor, coding rate, TX power, radio state, airtime limits and the statistics commands
all work through handlers that already exist. The band, power and airtime rules apply as usual,
because they sit below the command parser.

Only an allowlist of commands passes the tunnel (`baylink_kiss_allowed` in `BayLink.h`): radio
parameters, radio on/off, the airtime limits and read-only status and identification. Commands
that write the EEPROM, reset the module, update firmware, change Bluetooth or WiFi settings or
inject raw packets are dropped, so a script on the radio cannot unprovision or brick the module.

Not carried in this version: packets received over the air. They are consumed by the Reticulum
stack on the module, not forwarded to the radio.

## Behaviour on the wire

- The module only transmits in the gap after a frame from the radio, as ELRS does. One frame
  per gap.
- A lost or out-of-order fragment discards the message; the sender repeats the whole message.
  A new fragment 0 always starts over.
- The module answers the device ping with a device-info frame named `RNode`, so the radio does
  not treat it as an ELRS module.
- RC channel frames are received and ignored.

## Implementation

| Part | File | State |
|---|---|---|
| Framing, fragments, KISS helpers, allowlist | `firmware/microReticulum_Firmware/BayLink.h` | Host-tested |
| Module-side service (ping reply, requests, repeats, pacing, notifications) | `BayLinkService.h` | Host-tested against a simulated radio |
| ESP32 serial port and firmware hook | `BayLinkPort.h` | Compiles; not run on hardware |
| Radio-side link library | `edgetx/SCRIPTS/TOOLS/rnode/baylink.lua` | Host-tested against the module-side service |
| Tool pages (status, radio settings, messages) | `edgetx/SCRIPTS/TOOLS/rnode/app.lua`, `messages.lua`, `RNode.lua` | Host-tested with a fake screen, and run inside EdgeTX's native V12 build (`edgetx/README.md`); not run on a radio |

How the module side fits the firmware:

- A task owns UART1 on GPIO13. It answers in the gap after a frame from the radio, at most one
  frame every 50 ms, which keeps EdgeTX's 256-byte Lua queue from overflowing.
- Requests are executed by the main loop, because it owns the radio state. A tunnelled request
  is fed to the firmware's normal command parser, and what the firmware would have written to
  the host port is captured as the reply.
- The module answers EdgeTX's CRSF ping as a device named "RNode", so the radio sees a module.
- The line settings (baud rate and polarity) are searched until valid frames arrive, starting
  with 400 kbaud, normal polarity.
- A request repeated with the same transaction id is answered from the stored reply and is not
  executed twice, so a lost reply cannot send a message twice.

## Messaging

The module runs an LXMF delivery destination (`lxmf.delivery`) on its on-device Reticulum
stack, using the node's stored identity, so its address survives restarts. The tool's Messages
page lists the inbox, shows a message, lists the peers heard, and lets the user write a message
with the rotary encoder.

| Part | File | State |
|---|---|---|
| LXMF message format | `LxmfCodec.h` | Host-tested against vectors made with the reference encoder (LXMF 0.9.6) |
| Inbox, peer list, request layouts | `LxmfStore.h` | Host-tested |
| Bookkeeping of a long outgoing message, message tags, notification queue | `LxmfSend.h` | Host-tested |
| Propagation node list, fetch requests and responses, bookkeeping of a fetch | `LxmfPropagation.h` | Host-tested, the encodings against vectors made with the reference encoder |
| Glue to the Reticulum stack | `LxmfNode.h` | Runs on a computer against the Python reference (rns 1.1.9, lxmf 0.9.6) over a local UDP link: `firmware/microReticulum_Firmware/tests/interop`, 99 checks. Also run with the tool in front, keys to screen: `edgetx/tests/chain`, 32 checks. Not run on the module |
| Messages page | `edgetx/SCRIPTS/TOOLS/rnode/messages.lua` | Host-tested against the simulated module, and run inside EdgeTX's native V12 build |

What the run against the reference covers: announces both ways, messages both ways as a
single packet, as a packet over a link and as a resource over a link, delivery notifications,
fetching from the reference as a propagation node, and what is kept over a restart. What it
does not cover: the radio and its timing, the module's flash file system, the bay link, the
ESP32's memory limits, and other clients such as Sideband or NomadNet.

That run found three things:

- **The module must be in standalone mode to send, announce or fetch.** The firmware runs the
  Reticulum stack with transport only when start-up settings are saved (its "TNC mode"), and
  without transport the stack opens neither its store of known identities nor its path table.
  It then cannot look up a recipient, and a peer's announce does not make it a peer. The module
  answers these three operations with status 7, and the tool says "Save start-up settings and
  restart the module first". The tool's Status page shows it up front: "Messaging: Ready" or
  "Needs start-up settings". So: apply the radio settings, save them as start-up settings, and
  power-cycle the module before using the Messages page.
- **A library fault that broke fetching.** microReticulum (at `5dd9af9`) drops the answer to a
  request when it arrives as a single packet and is not a byte string; a propagation node
  answers with a list. `patches/patch_microreticulum.py` in the firmware directory patches the
  fetched library before the Bandit Nano build, and stops the build if the library has changed
  so that the patch no longer fits. Not reported upstream yet.

- **The on-device stack never gives up on a link.** microReticulum's link watchdog is not
  implemented: a link request that gets no answer stays pending, no keep-alives are sent, and
  a link whose other end vanished is never closed. The module therefore gives up on its own
  links itself: after 45 s if the link has not come up (`LXMF_LINK_SETUP_MS`), after 3 minutes
  for a long message and 5 minutes for a fetch. Still open: a link a peer opened to the
  module stays in memory if that peer disappears without closing it. The reference closes its
  links, so this needs a peer that vanishes mid-delivery, but nothing bounds it yet.

Limits of this version:

- **Sending:** up to 287 bytes of text as a single packet. Longer text, up to 1000 bytes,
  goes over a link the module opens to the recipient, as one packet on the link or as an
  uncompressed resource; one such message at a time.
- **Delivery confirmation:** the module reports "delivered" when the recipient's proof
  arrives. For a long message it reports "not delivered" if the link fails or nothing is
  confirmed within 3 minutes. For a short message it reports "no confirmation" when the
  stack's wait for the proof runs out; the message may still have arrived, because the proof
  can get lost too. How long that wait is on a LoRa link has not been measured. The tool
  matches outcomes to messages by tag and remembers the last 8 sent.
- **A message is not left at a propagation node** when its recipient cannot be reached.
- **Receiving:** single packets, and messages a sender delivers over a link it opens to this
  node ("direct" delivery; which method Sideband and NomadNet pick by default is not checked), either as one packet
  on the link or as a resource of up to 2048 bytes. The inbox keeps the first 320 bytes of
  text and marks the message as cut.
- **No decompression.** The on-device stack cannot unpack bz2, and a resource the sender
  compressed fails. This node's announce therefore carries an empty list of supported
  functions, which LXMF 0.9.6 reads as "do not compress"
  (`compression_support_from_app_data`). A sender that ignores the list, or has not heard the
  announce, compresses long messages and they do not arrive. Messages short enough for one
  link packet (roughly 300 bytes of text) are never compressed.
- **Fetching from a propagation node:** on request only (Messages page, "Fetch from ..."),
  from a node the user chooses among the last 4 heard announcing as a serving
  `lxmf.propagation` node. The choice is kept in a file of its own in the Reticulum store.
  One fetch opens a link to the node, identifies the module to it, asks for the
  list of waiting messages, asks for the 4 smallest with a 2 kB transfer limit, and tells the
  node which arrived so that it deletes them. More waiting messages need another fetch. A
  message of more than about 1.9 kB is never fetched and stays at the node until it expires
  there. The protocol follows LXMF 0.9.6 (`LXMRouter.request_messages_from_propagation_node`
  and `message_get_request`). Not checked: that a node's answer always arrives uncompressed
  when it is too long for one packet. The reference sends an answer compressed only when
  that makes it smaller, which encrypted messages and message ids should not allow; in the
  run against the reference all answers arrived.
- **No stamps.** A recipient that requires a stamp cost will reject messages from this node.
- **No ratchets** in the on-device stack (listed as open in microReticulum).
- **Small inbox.** 8 messages and 16 peers. When the inbox is full, the oldest read message is
  replaced first.
- **Saving.** The inbox, the peer list and the display name are written to one file in the
  Reticulum store (`lxmf_store`, at most 3.6 KB) 5 seconds after a change and at most every
  30 seconds; changes made just before power-off can be lost. A damaged file gives an empty
  inbox and the default name. The image format is host-tested; reading and writing the file
  on the module is compile-checked only.
- **Signatures.** A message from a sender whose announce the module has heard is checked and
  dropped if the signature is wrong. A message from an unknown sender is kept and shown as
  "sender not verified".
- **Clock.** The module has no clock; outgoing messages carry the radio's clock, which EdgeTX
  keeps in local time, so the timestamp is off by the UTC offset.
- **Text.** The tool shows printable ASCII; other characters appear as `?`.
- **Start-up settings.** Without saved settings the radio is off after every power-up until
  the tool's Radio page turns it on. The Radio page can save the applied settings as the
  module's start-up settings (RNode's "TNC mode") or clear them. With saved settings the
  module switches its radio on by itself at power-up and routes for other nodes (transport),
  so it can transmit as soon as it has power: the antenna must then always be attached. The
  firmware gives no reply to these two commands, so the tool cannot confirm them.

## Open points for the hardware session

- **Signal polarity.** EdgeTX uses normal polarity; ELRS modules detect inverted lines
  automatically. Which one the V12's bay pin presents must be measured. The module tries both.
- **Host port and bay at the same time.** A tunnelled request waits while a command is arriving
  on USB, but both share the parser's state; using a computer and the radio to configure the
  module at the same moment is untested.
- **Request during a LoRa transmission.** The main loop is busy while a packet is on air, so a
  request can wait up to the packet's airtime; the tool repeats after 1.5 s.
- **Turnaround timing** on the single wire at 400 kbaud with the ESP32's UART.
- **Throughput.** One Lua frame per period is the upper bound; the real rate depends on how
  often EdgeTX runs the Lua script (expect a few frames per second, so a full-length message
  takes several seconds).
- **Coexistence** with the model's normal external-module setting: the model must have the
  external module set to CRSF for the link to run at all.
