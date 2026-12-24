# LilyGO T-Beam 1W as a second node

A board definition for the LilyGO T-Beam 1W (868 MHz version) in the firmware fork, so that it
can serve as the second LXMF node on the bench: plugged into a computer running Sideband or
NomadNet, or standing alone with the on-device Reticulum stack.

**Nothing here has been verified on hardware.** Build: `pio run -e lilygo-t-beam-1w` in
`firmware/microReticulum_Firmware` (board `BOARD_TBEAM_1W`, id `0x4C`, provisioned as a
homebrew product like the Bandit Nano).

## Hardware

ESP32-S3-WROOM-1 (16 MB flash, 8 MB PSRAM), SX1262 with TCXO, and a PA/LNA module (XY16P35)
that LilyGO rates at up to 32 dBm; their chart shows 32.5 dBm at 868 MHz. SH1106 OLED, GNSS,
fan output, 7.4 V battery input. The GNSS, the SD card and the battery reading are not used by
this firmware.

LilyGO's own warnings: connect an antenna (or a dummy load) before transmitting, and the PA is
likely to be damaged if the RF switch is not in the right position before a transmission.

## Sources

| What | Source |
|---|---|
| Pins, power enable, LNA control, fan | LilyGO `utilities.h` (`T_BEAM_1W`) and the pin table in `docs/en/t_beam_1w_sx1262` of [LilyGo-LoRa-Series](https://github.com/Xinyuan-LilyGO/LilyGo-LoRa-Series/blob/master/docs/en/t_beam_1w_sx1262/t_beam_1w_sx1262.md) |
| Cross-check of every pin | Meshtastic `variants/esp32s3/t-beam-1w/variant.h`; MeshCore `variants/lilygo_tbeam_1w` |
| RF switch truth table, ramp time, output power table | The same LilyGO document |

| Signal | GPIO | Signal | GPIO |
|---|---|---|---|
| LoRa CS | 15 | LoRa SCK / MISO / MOSI | 13 / 12 / 11 |
| LoRa RESET | 3 | LoRa DIO1 | 1 |
| LoRa BUSY | 38 | Radio power enable (high = on) | 40 |
| LNA control (high = receive) | 21 | Fan | 41 |
| OLED SDA / SCL | 8 / 9 | LED (active high) | 18 |
| Button | 0 | | |

The sources disagree on one value: the TCXO supply set through DIO3 is 1.8 V in Meshtastic and
3.0 V in MeshCore. The firmware uses 1.8 V. If the radio does not start on hardware, this is
the first thing to change (`sx126x.cpp`, `enableTCXO`).

A community RNode fork (deuxyeux) lists this board too; its own comments say it was written
without a unit to test on, so it is not evidence beyond the sources above.

## What the firmware does for this board

- **Front end.** DIO2 switches the antenna to the PA. The LNA control pin is driven high for
  reception and low before every transmission and in sleep. The PA ramp time is 800 µs
  (LilyGO asks for a long ramp; Meshtastic uses the same value). A transmission that does not
  complete puts the radio back in standby, so the PA cannot stay keyed.
- **Power steps.** The PA's gain changes with the drive level, so the firmware offers fixed
  steps and reports the step in use:

  | Output | SX1262 setting | Basis |
  |---|---|---|
  | 3 dBm (2 mW) | -9 dBm | LilyGO's measurement |
  | 10 dBm (10 mW) | -5 dBm | LilyGO's measurement |
  | 14 dBm (25 mW) | 0 dBm | LilyGO's measurement |
  | 18 dBm (63 mW) | 5 dBm | LilyGO's measurement |
  | 20 dBm (100 mW) | 7 dBm | Estimate |
  | 24 dBm (250 mW) | 11 dBm | Estimate |
  | 27 dBm (500 mW) | 14 dBm | Estimate |

  LilyGO publishes no measurement between 5 dBm and the maximum. The estimates assume the
  13 dB gain measured at 5 dBm; from -5 dBm up the measured gain only falls (15, 14, 13 dB,
  about 10.5 dB at the maximum), so these steps should deliver the nominal power or less.
  Measure them before relying on them. An unset power selects the lowest step.
- **Rules, as for the Bandit Nano.** Nothing above 27 dBm; transmissions only with the whole
  channel inside 869.400 to 869.650 MHz; at most 10 % airtime over an hour, which the host can
  tighten but not loosen. Build options `TBEAM1W_*` in `Boards.h`.
- **Fan** on from the 24 dBm step.

## Not done, not known

- The received signal strength is not corrected for the LNA's gain (no figure for the
  module), so RSSI reads high by that gain.
- Display orientation is a guess.
- The steps from 20 dBm up are estimates, and LilyGO's figures are for their bench.
- `rnodeconf` does not know this board: provision it as a homebrew device, and do not use its
  firmware update or flashing functions on it.

## On the bench

The step-by-step checklist is `docs/08-tbeam-1w-first-session.md`.

Use the lowest step (3 dBm) for everything on one desk: with both radios on dummy loads the
signal is still far above what the receivers need. Flash over USB-C (native USB of the
ESP32-S3); if it does not enter the bootloader, hold the BOOT button while plugging in.
