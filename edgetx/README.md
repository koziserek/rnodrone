# edgetx/

Phase 2: HelloRadio V12 side. See `docs/03-phase2-edgetx-v12.md` and `docs/05-radio-bay-link.md`.

## Lua tool (stock EdgeTX)

| File | Purpose |
|---|---|
| `SCRIPTS/TOOLS/RNode.lua` | Entry script; appears as "RNode" in the radio's Tools menu |
| `SCRIPTS/TOOLS/rnode/baylink.lua` | Link to the module: CRSF fragments, requests with retry, KISS helpers |
| `SCRIPTS/TOOLS/rnode/app.lua` | Pages: status and radio settings |
| `SCRIPTS/TOOLS/rnode/messages.lua` | Messages page: inbox, reading, recipients, writing with the rotary encoder |

To install, copy the contents of `SCRIPTS/TOOLS/` to `/SCRIPTS/TOOLS/` on the radio's SD card
and set the model's external module to CRSF.

The Radio page only offers settings inside the Swiss 869.400 to 869.650 MHz sub-band, the
module's three permitted power steps (100, 250, 500 mW), and starts at 100 mW with the radio
off. The module firmware enforces the same limits on its own. The page can also save the
applied settings as the module's start-up settings; the module then turns its radio on by
itself at power-up, so the antenna must always be attached.

The Messages page sends and receives short LXMF messages (up to 1000 bytes of text; above 287 bytes the module
delivers over a link), shows whether the recipient confirmed each message, and fetches messages
left at a propagation node chosen from those heard. Sending, announcing and fetching need the
module to have start-up settings saved and to have been restarted since; see
`docs/05-radio-bay-link.md` for this and the other limits.

Not run on a radio yet. It has run inside EdgeTX's native build for the V12 (see Tests).

EdgeTX's Lua differs from desktop Lua in ways that matter when editing the tool: numbers are
32-bit, and strings have no methods, so write `string.sub(text, 1, 2)`, never `text:sub(1, 2)`.

## Tests

Host tests, under Lua 5.3 against `tests/baysim`, which wraps the module's real link service
from `firmware/` with a stand-in RNode (`tests/fake_module.h`). They need a C++ compiler:

```
nix shell nixpkgs#lua5_3 -c edgetx/tests/run_tests.sh
```

Set `LUA` to run them with another interpreter. They also pass under a Lua built with
`-DLUA_32BITS`, which is how EdgeTX configures its numbers. The runner refuses string method
calls in the tool's files.

The whole chain: `tests/chain/run.sh` runs the tool against the module's real link service and
messaging code (the program in `firmware/microReticulum_Firmware/tests/interop`) and the Python
reference implementation of Reticulum and LXMF, joined over UDP on this computer. A script
presses the tool's keys and reads its screen: announce, write a short and a long message,
read and answer one, choose a propagation node and fetch from it. It needs PlatformIO, Lua 5.3
and a Python with the `rns` and `lxmf` packages. There is no RNode command parser in that
program, so the Radio page is not part of it.

Inside EdgeTX: `tests/etx/run_in_edgetx.sh <EdgeTX source> <EdgeTX build dir>` adds one test
to EdgeTX's own native test binary (`gtests-radio`, V12 target) and runs it. The tool is
loaded from this directory as the SD card and driven through key events with EdgeTX's real
Lua interpreter and API, CRSF telemetry buffers and screen drawing, against the module's link
service. It covers the no-module message, the status page, applying radio settings, reading a
message, sending a short and a long one with their delivery notes, and choosing a propagation
node and fetching from it. Checked against EdgeTX `68d4858` (2026-12-20).

What that run does not cover: the Tools menu and the window a tool really runs in, key
delivery from the hardware, EdgeTX's CRSF serial driver, and how the pages look.

## Later

An EdgeTX fork (`hrs/v12` target) for native features such as USB keyboard input.
