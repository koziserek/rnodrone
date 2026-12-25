# First hardware session: T-Beam 1W

A checklist for the first session with the LilyGO T-Beam 1W (868 MHz). The board definition has
never run on hardware (`docs/07-tbeam-1w.md`), so every step is also a test. Stop at the first
step that does not behave as described.

**Before the board is powered:** an antenna or a 50 ohm dummy load rated for at least 2 W must
be on the antenna connector, every time. LilyGO warns that transmitting without one easily
damages the RF module. All first transmissions use the lowest step, 3 dBm (2 mW).
The LoRa connector is SMA according to CNX Software's description of the board (one source,
not checked on the board), unlike the Bandit Nano's RP-SMA.

## 0. Tools

- `esptool` (v4 or later), `rnodeconf` (part of the `rns` Python package), PlatformIO.
- A USB-C data cable. The board's USB-C port is the ESP32-S3's own USB.
- For the radio tests: the Bandit Nano, or any other Reticulum radio on 869.525 MHz.

## 1. Identify the board (no changes made)

1. Attach the dummy load. Connect USB-C. Note the serial port name.
2. `esptool --port PORT flash_id`
   - Expected: chip `ESP32-S3`, flash size 16 MB.
   - If the flash size is not 16 MB, stop: the build assumes it.
   - If esptool cannot connect, hold the BOOT button while plugging in the cable, then retry.
3. Check the band on the board's label or module: it must be the 868 MHz version (the module is
   marked for 830 to 950 MHz). The 433 MHz version cannot be used with this firmware's rules.

## 2. Back up the factory firmware

`esptool --port PORT read_flash 0 0x1000000 tbeam1w-factory-backup.bin`

This reads 16 MB and takes several minutes. Writing the file back with
`write_flash 0 tbeam1w-factory-backup.bin` restores the board.

## 3. Build

In `firmware/microReticulum_Firmware`:

`pio run -e radiomaster-bandit-nano -e lilygo-t-beam-1w`

Build both boards in one command: building one alone removes the other's files. The T-Beam's
files are in `.pio/build/lilygo-t-beam-1w/`.

## 4. Flash

```
esptool --chip esp32s3 --port PORT --baud 460800 write_flash \
  0x0      bootloader.bin \
  0x8000   partitions.bin \
  0xe000   ~/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin \
  0x10000  rnode_firmware_tbeam_1w.bin
```

Note the bootloader address: `0x0` on the ESP32-S3, not `0x1000` as on the Bandit Nano.

No console image is flashed, and console mode should not be used on this board: with this
layout the web console and the Reticulum store share one partition, and entering console mode
erases the store. Do not use `rnodeconf --autoinstall` or `--update` either; `rnodeconf` does
not know this board.

## 5. First boot (no radio activity yet)

Press the reset button, or unplug and plug in again. Check, in this order:

- [ ] The serial port reappears and shows boot messages, with no reset loop.
- [ ] The OLED shows the RNode screen. Note whether it is the right way up; the orientation in
      the firmware is a guess.
- [ ] The LED on GPIO 18 is off when idle.
- [ ] The fan output is off.
- [ ] The radio module does not get warm.
- [ ] **The firmware finds the radio.** If the display or `rnodeconf PORT --info` reports a
      hardware or radio failure, the likeliest cause is the oscillator supply voltage, on
      which the sources disagree. In `sx126x.cpp`, function `enableTCXO`, change the
      `BOARD_TBEAM_1W` line from `MODE_TCXO_1_8V_6X` to `MODE_TCXO_3_0V_6X`, rebuild, and
      flash only the last file of step 4 (`0x10000 rnode_firmware_tbeam_1w.bin`).

## 6. Provision

The board reports as a homebrew RNode with board ID `0x4C`.

```
rnodeconf PORT --rom --platform esp32 --product f0 --model ff --hwrev 1
rnodeconf PORT --info
```

`rnodeconf` then expects the firmware hash to be set (`--firmware-hash`). The exact sequence for
a homebrew board has not been tried with this firmware; follow what `rnodeconf --info` reports
as missing. This is the same procedure as for the Bandit Nano, so whatever is learned on one
board applies to the other.

## 7. Receive test (no transmission)

Configure a Reticulum `RNodeInterface` on the computer: frequency 869525000, bandwidth 125000,
spreading factor 8, coding rate 5, **txpower 3**. Start `rnsd` and watch for packets from the
other radio.

- [ ] Reticulum accepts the interface. It rejects it if the reported TX power differs from the
      configured one, so use exactly one of the steps: 3, 10, 14, 18, 20, 24 or 27.
- [ ] Packets from the other radio are received. The reported signal strength will read high,
      because the firmware does not correct for the board's receive preamplifier.

## 8. Transmit tests (dummy load attached)

At 3 dBm first, with both radios on dummy loads on the same desk.

- [ ] An announce from this node is received by the other radio.
- [ ] The LED lights during transmission and goes out afterwards.
- [ ] Reception still works after transmitting. If the board receives before its first
      transmission but not after, the preamplifier control is wrong; stop and report it.
- [ ] The radio module is not hot after a few transmissions.
- [ ] Set the frequency to 868.100 MHz: the board must refuse to transmit (error reported to
      the host) and still receive.
- [ ] Requesting 30 dBm selects 27 dBm, and Reticulum then reports a TX power mismatch. Do
      this only with a load rated for 2 W or more, and expect the fan output to switch on.

Only with a power meter or spectrum analyser and a suitable attenuator:

- [ ] Measure the steps. 3, 10, 14 and 18 dBm are LilyGO's figures; 20, 24 and 27 dBm are
      estimates that should read at or below the nominal value. **Do not use the steps above
      18 dBm on an antenna until they are measured**: if one reads above 27 dBm, the board
      would exceed the 500 mW limit.
- [ ] The fan output is on at 24 dBm and above.

The 10 % airtime limit is over one hour and is not practical to test by hand; the logic is
covered by the host tests.

## 9. As the second node for the Bandit Nano and the V12

With the steps above passed, run Sideband or NomadNet on the computer over this board's
`RNodeInterface` (txpower 3) and continue with section 11 of
`docs/06-first-hardware-session.md`: this board is the "second LXMF node" there.

- [ ] After a restart the board keeps its provisioning.
