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

The Messages page sends and receives short LXMF messages (up to 287 bytes of text); see
`docs/05-radio-bay-link.md` for its limits.

Not run on a radio or in the EdgeTX simulator yet.

## Tests

```
nix shell nixpkgs#lua5_3 -c edgetx/tests/run_tests.sh
```

The tests run the Lua code under Lua 5.3 (EdgeTX's version) against `tests/baysim`, which
wraps the module's real link service from `firmware/`. They need a C++ compiler. Desktop Lua
uses 64-bit numbers where EdgeTX uses 32-bit ones, so number-width problems would not show up
here.

## Later

An EdgeTX fork (`hrs/v12` target) for native features such as USB keyboard input.
