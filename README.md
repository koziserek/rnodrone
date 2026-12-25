# rnodrone

Reticulum on RC hardware: turn a RadioMaster Bandit Nano (900 MHz ELRS module) into an RNode,
then drive it from a HelloRadio V12 running EdgeTX.

## Phases

1. **RNode build for the Bandit Nano** (`firmware/`): port RNode firmware to the module's
   ESP32 + SX1276 + 1 W PA. Plan: `docs/02-phase1-bandit-rnode.md`.
2. **EdgeTX integration on the HelloRadio V12** (`edgetx/`): configuration and LXMF messaging
   from the radio, optionally with a USB HID keyboard. Plan: `docs/03-phase2-edgetx-v12.md`.

## Documents

| File | Content |
|---|---|
| `docs/01-research.md` | Which firmware and stack to build on (C++ vs Rust vs Go vs Python), with sources |
| `docs/02-phase1-bandit-rnode.md` | Bandit Nano pin map, porting tasks, risks |
| `docs/03-phase2-edgetx-v12.md` | V12 hardware facts, radio-to-module link, UI and keyboard options |
| `docs/04-flash-layout-review.md` | Flash budget, what depends on the layout, options |
| `docs/05-radio-bay-link.md` | Protocol between the radio and the module over the bay pin |
| `docs/06-first-hardware-session.md` | Checklist for the first session with the module and the radio |

## Status

The Bandit Nano firmware compiles, including the radio-bay link. Its power, band and airtime
rules, the link, the LXMF message format and the EdgeTX Lua tool (status, radio settings,
messages) pass host-side tests, the tool against the module's real link code; the tool has
also run inside EdgeTX's native build for the V12. Messaging is
limited to short messages (up to 1000 bytes of text out; single packets, link deliveries and
fetching from a propagation node in). The module's messaging code exchanges messages with the
Python reference implementation when both run on a computer; it has not run on the module.
Nothing has been flashed or tested on hardware yet; `docs/06-first-hardware-session.md` is the checklist for that.

## Safety

- Never transmit without an antenna: the module has a 1 W PA.
- Target is 868 MHz in Switzerland, using the sub-band that allows 500 mW ERP at 10 % duty
  cycle. See "Operating band" in `docs/02-phase1-bandit-rnode.md`. The 1 W step must stay
  disabled.
- Keep a backup of the stock ELRS firmware before flashing.

## Licence

Copyright (C) 2026 oxef.

This project is free software: you can redistribute it and/or modify it under the terms of the
GNU General Public License as published by the Free Software Foundation, either version 3 of
the License, or (at your option) any later version. It comes with no warranty. The full text is
in `LICENSE`.

The firmware in `firmware/microReticulum_Firmware` is a separate repository with its own
licence file (also GPL version 3).
