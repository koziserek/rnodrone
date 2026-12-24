# firmware/

Phase 1: RNode firmware for the RadioMaster Bandit Nano.

`microReticulum_Firmware/` is a git submodule of `attermann/microReticulum_Firmware`, on the local
branch `bandit-nano`. The branch adds the board `BOARD_BANDIT_NANO` and the PlatformIO environment
`radiomaster-bandit-nano`. It also adds `BOARD_TBEAM_1W` (environment `lilygo-t-beam-1w`), a LilyGO T-Beam 1W to use as
the second node on the bench, with the same power, band and airtime rules; see
`docs/07-tbeam-1w.md`. The submodule still points at the upstream URL: to push the branch,
fork the repository and change the submodule URL.

## Build

```
cd firmware/microReticulum_Firmware
nix shell nixpkgs#platformio-core -c pio run -e radiomaster-bandit-nano
```

## Flash layout

4 MB assumed: 2560 KB code, 384 KB Reticulum store, 1024 KB web console
(`partitions_bandit_nano.csv`; reasons in `docs/04-flash-layout-review.md`).

Console image without the bundled Python packages:

```
cd firmware/microReticulum_Firmware
python3 Console/repack_no_packages.py Release/console_image.bin console_bandit_nano.bin 0x100000
```

It is flashed at `0x2F0000`. Do not use `rnodeconf` to install, update or flash the console on
this module: it writes at the stock address, which is now inside the code partition. Use
`rnodeconf` for provisioning only.

## Tests

The power, band and airtime rules (`BanditNano.h`), the radio-bay link framing (`BayLink.h`),
the module-side link service (`BayLinkService.h`, driven by a simulated radio), the LXMF
message format (`LxmfCodec.h`) and the inbox (`LxmfStore.h`) have no hardware dependencies and
are covered by host tests:

```
firmware/microReticulum_Firmware/tests/run_bandit_tests.sh
```

## What the board definition does

| Area | Behaviour |
|---|---|
| Radio | SX1276 on SPI 18/19/23, CS 4, reset 5, DIO0 22 |
| TX power | Four calibrated steps (20, 24, 27, 30 dBm) using the ELRS DAC and RFO values; a request selects the highest step at or below it, and the real value is reported back |
| Power ceiling | `BANDIT_MAX_TXP_DBM`, default 27 (500 mW) |
| PA keying | GPIO33 high only while a packet is on air, with a 10 s abort |
| Transmit guard | Packets are dropped unless the whole channel is inside 869.400 to 869.650 MHz (`BANDIT_TX_FREQ_MIN` / `MAX`, `BANDIT_TX_GUARD=0` disables) |
| Airtime | 10 % long-term (1 hour) ceiling that the host can lower but not raise (`BANDIT_LT_AIRTIME_PCT`); checked per packet, so a packet that would exceed it is dropped |
| Fan | On from the 250 mW step |
| Display, LED | SSD1306 on I2C 14/12, landscape; LED on GPIO15, active low |
| Backpack | ESP8285 held disabled (GPIO25 low) |

An unset TX power selects the lowest step. Host configuration must use a TX power of exactly 20, 24 or 27 dBm; Reticulum reports a radio
state mismatch if the firmware answers with a different value than it asked for.

The radio-bay link (`docs/05-radio-bay-link.md`) is compiled in: the module answers the radio's
CRSF ping, carries RNode settings commands and serves LXMF messaging (sends single packets and, for longer text, over a link, and reports delivery; receives
single packets and link deliveries, fetches from a propagation node on request, inbox saved to flash). None of it has run on hardware. The messaging code passes a run against the Python reference
implementation on a computer (`microReticulum_Firmware/tests/interop`); it needs the module in standalone mode
(start-up settings saved), and the build patches one fault in the fetched microReticulum library
(`microReticulum_Firmware/patches/patch_microreticulum.py`).

Not done: joystick input, TCXO register (left off, as in ELRS).

## Status

Compiles (2026-12-23): RAM 29.4 %, flash 79.5 % of the 2560 KB code partition (524 KB free). Not yet flashed or tested on hardware. First power-up must be into a dummy load or antenna.
