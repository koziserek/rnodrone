# firmware/

Phase 1: RNode firmware for the RadioMaster Bandit Nano.

`microReticulum_Firmware/` is a git submodule of `attermann/microReticulum_Firmware`, on the local
branch `bandit-nano`. The branch adds the board `BOARD_BANDIT_NANO` and the PlatformIO environment
`radiomaster-bandit-nano`. The submodule still points at the upstream URL: to push the branch,
fork the repository and change the submodule URL.

## Build

```
cd firmware/microReticulum_Firmware
nix shell nixpkgs#platformio-core -c pio run -e radiomaster-bandit-nano
```

## What the board definition does

| Area | Behaviour |
|---|---|
| Radio | SX1276 on SPI 18/19/23, CS 4, reset 5, DIO0 22 |
| TX power | Four calibrated steps (20, 24, 27, 30 dBm) using the ELRS DAC and RFO values; a request selects the highest step at or below it, and the real value is reported back |
| Power ceiling | `BANDIT_MAX_TXP_DBM`, default 27 (500 mW) |
| PA keying | GPIO33 high only while a packet is on air, with a 10 s abort |
| Transmit guard | Packets are dropped unless the whole channel is inside 869.400 to 869.650 MHz (`BANDIT_TX_FREQ_MIN` / `MAX`, `BANDIT_TX_GUARD=0` disables) |
| Airtime | 10 % long-term (1 hour) ceiling that the host can lower but not raise (`BANDIT_LT_AIRTIME_PCT`) |
| Fan | On from the 250 mW step |
| Display, LED | SSD1306 on I2C 14/12, landscape; LED on GPIO15, active low |
| Backpack | ESP8285 held disabled (GPIO25 low) |

Host configuration must use a TX power of exactly 20, 24 or 27 dBm; Reticulum reports a radio
state mismatch if the firmware answers with a different value than it asked for.

Not done: joystick input, radio-bay (CRSF) link, TCXO register (left off, as in ELRS).

## Status

Compiles (2026-12-22): RAM 26.8 %, flash 99.0 % of the 2 MB application partition, so about
20 KB is free. Not yet flashed or tested on hardware. First power-up must be into a dummy load or antenna.
