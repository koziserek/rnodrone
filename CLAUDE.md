# rnodrone

Reticulum RNode firmware for the RadioMaster Bandit Nano (ESP32 + SX1276 + 1 W PA), and EdgeTX
integration for the HelloRadio V12 (STM32H750). Plans and hardware facts live in `docs/`.

- `firmware/`: phase 1, fork of `attermann/microReticulum_Firmware` (C++, PlatformIO).
- `edgetx/`: phase 2, Lua tool first, EdgeTX fork (`hrs/v12` target) later.

## Rules

- The module has a 1 W PA: never suggest transmitting without an antenna or dummy load, and
  default to the lowest power step in test configurations.
- Operating band is 868 MHz in Switzerland: the 500 mW ERP, 10 % duty cycle sub-band
  (869.400 to 869.650 MHz, see `docs/02-phase1-bandit-rnode.md`). Defaults and examples use
  869.525 MHz, at most 500 mW, never 915 MHz.
- Pin numbers and PA values come from the ELRS layout and Meshtastic variant cited in
  `docs/02-phase1-bandit-rnode.md`; do not change them without a source. The same holds for
  the LilyGO T-Beam 1W (second node for bench tests), whose sources are in
  `docs/07-tbeam-1w.md`.
- Nothing here has been verified on hardware until a doc says so. Mark unverified claims.
