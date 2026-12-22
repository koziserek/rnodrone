# Phase 1: RNode firmware on the Bandit Nano

## Hardware

ESP32-D0WDQ6 (classic ESP32, Xtensa, 4 MB flash layout in ELRS), SX1276, Skyworks SKY66122 PA,
ESP8285 "backpack", 0.96" OLED, 5-way joystick, fan.

Pin map, from the ELRS layout (`TX/Radiomaster Bandit Micro.json` plus the Nano overlay) and the
Meshtastic variant; the two agree.

| Function | GPIO | Notes |
|---|---|---|
| SX1276 SCK / MISO / MOSI | 18 / 19 / 23 | |
| SX1276 NSS / RST | 4 / 5 | |
| SX1276 DIO0 / DIO1 | 22 / 21 | RNode needs DIO0 |
| PA TX enable | 33 | High while transmitting |
| PA level (DAC) | 26 | `dacWrite`; lower value = more power |
| Fan enable | 2 | ELRS turns it on from 250 mW |
| LED | 15 | Inverted |
| OLED SDA / SCL | 14 / 12 | SSD1306-class, mounted flipped |
| Joystick (ADC) | 39 | Up 3227, down 0, left 1961, right 2668, OK 1290, idle 4095 |
| Radio link (module bay S.Port) | 13 | One wire, half duplex, RX and TX on the same pin |
| Backpack UART RX / TX | 16 / 17 | ESP8285; boot 32, enable 25 |

Power table (Nano):

| Output | DAC value on GPIO26 | SX1276 power (RFO) |
|---|---|---|
| 100 mW | 168 | 2 |
| 250 mW | 148 | 6 |
| 500 mW | 128 | 9 |
| 1000 mW | 90 | 12 |

The SX1276 drives the PA from the **RFO_HF** pin, not PA_BOOST. The "SX1276 power" column is
the raw OutputPower field of RegPaConfig with MaxPower = 0, which is what ELRS writes
(output = value - 4.2 dBm). RNode's own RFO code sets MaxPower = 7 (output = value dBm), which
would drive the PA about 4 dB harder than calibrated, so the board definition writes the ELRS
register value directly.

## Operating band

Target: 868 MHz hardware, operated in Switzerland in the sub-band that allows 500 mW ERP with a
10 % duty cycle. In the harmonised European SRD plan this is 869.400 to 869.650 MHz; confirm the
exact limits against the current OFCOM interface regulation before transmitting (unverified here).

Consequences for the build:

- Default frequency 869.525 MHz (band centre). The band is 250 kHz wide, so LoRa bandwidth is
  at most 250 kHz, and 125 kHz leaves margin at the edges.
- Usable power steps are 100, 250 and 500 mW. The 1000 mW step is compiled out or capped.
- The limit is ERP, so antenna gain counts: 500 mW conducted is only compliant with an antenna
  of roughly dipole gain (2.15 dBi) or less. Use a lower step with a higher-gain antenna.
- Enforce 10 % airtime in firmware, not only in host configuration, so the limit also holds when
  the on-device stack is transmitting in phase 2.
- Outside this sub-band the usual limit is 25 mW ERP, below the module's lowest step, so the
  firmware should refuse to transmit on other 868 MHz frequencies.

## Porting tasks

Status: tasks 1 to 5 are implemented on the `bandit-nano` branch of the submodule (see
`firmware/README.md`); 6 and 7 need the hardware.

1. Fork `attermann/microReticulum_Firmware`, add `[env:radiomaster-bandit-nano]` extending
   `generic-esp32`.
2. Add a `BOARD_BANDIT_NANO` block in `Boards.h` with the pins above.
3. TX power: map requested dBm to the (DAC, RFO) pairs above, use `PA_OUTPUT_RFO_PIN`, cap the
   SX1276 level at 12 (Meshtastic's `RF95_MAX_POWER`). Report the real output power to the host.
4. Drive GPIO33 around every transmission and the fan above a power threshold.
5. Display on I2C 14/12 with flip; LED inversion.
6. Flash over the module's USB-C with esptool, then provision with `rnodeconf` (EEPROM and
   firmware hash).
7. Test against a second known-good RNode: RSSI and SNR both ways, then power steps into a dummy
   load.

## Risks and open questions

- **PA bring-up.** An early Meshtastic attempt failed with ELRS's values until the port was
  reworked; the merged variant is the reference to follow.
- **TCXO.** RadioMaster advertises a TCXO, but the ELRS SX127x driver never sets the TCXO register
  and the layout has no TCXO pin. Start with `HAS_TCXO false`.
- **USB path.** The USB-C port is assumed to reach the ESP32's UART0, as Meshtastic and ELRS
  "uart" flashing imply. Confirm on the device; otherwise flash over the bay pin.
- **Minimum power is about 100 mW**, so only the 500 mW sub-band is usable (see "Operating
  band").
- **Local toolchain.** PlatformIO is not installed on this machine (`pio`, `esptool` and
  `rnodeconf` are all missing).
