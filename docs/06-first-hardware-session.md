# First hardware session

A checklist for the first session with the Bandit Nano and the V12. Nothing in this project has
run on hardware, so every step below is also a test. Stop at the first step that does not
behave as described.

**Before anything transmits:** an antenna or a 50 ohm dummy load rated for at least 1 W must be
on the module's antenna connector. The first transmissions use the 100 mW step.
The connector is RP-SMA according to RadioMaster's Bandit Nano manual (not checked on the
module), so a plain SMA load needs an RP-SMA male to SMA female adapter.

## 0. Tools

- `esptool` (v4 or later), `rnodeconf` (part of the `rns` Python package), PlatformIO.
- This project's build: `firmware/README.md`.
- A second Reticulum radio on 869.525 MHz for the receive and transmit tests, if available.

## 1. Identify the module (no changes made)

1. Connect the module's USB-C port. Note the serial port name.
2. `esptool --port PORT flash_id`
   - Expected: chip `ESP32-D0WDQ6`, flash size 4 MB.
   - **If the flash size is not 4 MB, stop.** The partition table assumes 4 MB; see
     `docs/04-flash-layout-review.md`.
   - If esptool cannot connect, the module may need its boot button held while plugging in.
     That the USB-C port reaches the ESP32's serial port with automatic reset is assumed from
     ELRS and Meshtastic, not confirmed.

## 2. Back up the ELRS firmware

`esptool --port PORT read_flash 0 0x400000 bandit-elrs-backup.bin`

Keep this file. Writing it back with `write_flash 0 bandit-elrs-backup.bin` restores the module.

## 3. Build and prepare the images

1. Build the firmware (`firmware/README.md`). The files are in
   `firmware/microReticulum_Firmware/.pio/build/radiomaster-bandit-nano/`.
2. Build the console image without the Python packages:
   `python3 Console/repack_no_packages.py Release/console_image.bin console_bandit.bin 0x100000`

## 4. Flash

```
esptool --chip esp32 --port PORT --baud 460800 write_flash \
  0x1000   bootloader.bin \
  0x8000   partitions.bin \
  0xe000   ~/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin \
  0x10000  rnode_firmware_bandit_nano.bin \
  0x2F0000 console_bandit.bin
```

Do not use `rnodeconf --autoinstall`, `--update` or its console flashing on this module: they
write the console image at the stock address, which is inside this layout's code partition.

## 5. First boot (no radio activity yet)

Check, in this order:

- [ ] The serial port shows boot messages at 115200 baud and no reset loop.
- [ ] The OLED shows the RNode screen, the right way up. If it is upside down, note it; the
      rotation is a provisioning setting.
- [ ] The LED is off when idle (it is active-low; if it is on when idle, the polarity is wrong).
- [ ] The fan is off.
- [ ] The module does not get warm. The PA must be unpowered when idle.

## 6. Provision

The module reports as a homebrew RNode with board ID `0x4B`.

```
rnodeconf PORT --rom --platform esp32 --product f0 --model ff --hwrev 1
rnodeconf PORT --info
```

`rnodeconf` then expects the firmware hash to be set (`--firmware-hash`). The exact sequence for
a homebrew board has not been tried with this firmware; follow what `rnodeconf --info` reports
as missing.

## 7. Receive test (no transmission)

Configure a Reticulum `RNodeInterface` on the computer: frequency 869525000, bandwidth 125000,
spreading factor 8, coding rate 5, **txpower 20**. Start `rnsd` and watch for packets from the
second radio. Reception is not limited by the band guard.

- [ ] Reticulum accepts the interface (it rejects it if the reported TX power differs from the
      configured one, so use exactly 20, 24 or 27).
- [ ] Packets from the other radio are received, with a plausible RSSI.

## 8. Transmit tests (antenna or dummy load attached)

At 20 dBm (100 mW) first.

- [ ] An announce from this node is received by the second radio.
- [ ] The LED lights during transmission and goes out afterwards.
- [ ] The module is not hot after a few transmissions.
- [ ] Set the frequency to 868.100 MHz: the module must refuse to transmit (error reported to
      the host) and still receive.
- [ ] If a power meter is available: measure 100 mW, then 250 mW (24 dBm) and 500 mW (27 dBm).
      The fan must run at 24 dBm and above. The calibration values come from ELRS and are not
      verified with this firmware's modem settings.
- [ ] Requesting 30 dBm selects 27 dBm, and Reticulum then reports a TX power mismatch.

The 10 % airtime limit is over one hour and is not practical to test by hand; the logic is
covered by the host tests.

## 9. Reticulum storage

- [ ] After a restart the module keeps its identity (the Reticulum store is a separate 384 KB
      partition).
- [ ] Enter console mode and leave it again: the identity must still be there. With the stock
      layout this would have erased it.
- [ ] Note the free space in the store after a day of use; 384 KB is an estimate.

## 10. Radio bay (module in the V12)

Power the module from the bay with the antenna attached; the radio stays off unless the tool
turns it on.

1. Copy `edgetx/SCRIPTS/TOOLS/` to the radio's SD card. Set the model's external module to CRSF.
2. Open Tools, RNode.

- [ ] EdgeTX shows the external module as present.
- [ ] The tool's Status page shows the firmware version within a few seconds. If it stays on
      "Waiting for the module", the line settings are not found: check the bay pin with a logic
      analyser for polarity and baud rate (`docs/05-radio-bay-link.md`).
- [ ] The Radio page applies settings and reports "Applied".
- [ ] Apply settings twice in a row, and open and close the tool several times: the link must
      keep answering.
- [ ] "Save as start-up settings", then power-cycle the module: the Status page shows the
      radio on with the saved settings and "Messaging: Ready". "Clear start-up settings" and
      another power cycle: the radio is off and the page shows "Messaging: Needs start-up
      settings".
- [ ] Sticks and switches stay responsive while the tool is open.

## 11. Messaging

With a second LXMF node in range, for example Sideband or NomadNet on a computer with its own
RNode. Messaging needs the module in standalone mode: on the Radio page apply the settings,
choose "Save as start-up settings", and power-cycle the module (antenna attached).

- [ ] Before that, with no start-up settings saved: "Announce this node" answers "Save
      start-up settings and restart the module first".

- [ ] Messages page, New message, Announce this node: the other node lists this node as "RNode".
- [ ] The other node's announce makes it appear in the tool's recipient list.
- [ ] A short message from the tool arrives at the other node, with a valid signature.
- [ ] A short message from the other node arrives in the tool's inbox as "verified". Note
      which delivery method the other client used (single packet or link).
- [ ] A message of about 600 characters from the other node, sent after it has heard this
      node's announce, arrives cut to 320 bytes. If it does not arrive, the sender probably
      compressed it (`docs/05-radio-bay-link.md`, Messaging).
- [ ] A message of more than 287 characters from the tool (easiest with a test text set in
      `messages.lua`): the tool shows "Sending to ...", then "Delivered to ..." and the text
      arrives complete at the other node. Note how long it takes.
- [ ] The same with the other node switched off: "Not delivered to ..." within 3 minutes.
- [ ] A short message from the tool: "Sent to ...", then "Delivered to ...". Note how long the
      confirmation takes. With the other node switched off: "No confirmation from ...", and
      note after how long.
- [ ] Fetching from a propagation node (for example `lxmd` run as a propagation node on the
      computer): its announce makes it appear under "Fetch from a node". Choose it. Have
      another node send this node a message with the "propagated" method while the module's
      radio is off, then turn the radio on and fetch: "Fetched 1", and the message is in the
      inbox as "verified". A second fetch: "Nothing waiting at the node".
- [ ] The chosen node is still chosen after a power cycle.
- [ ] The module's address is the same after a power cycle.
- [ ] A received message, the recipient list and a changed display name are still there after
      a power cycle made at least 40 seconds after the last change.

## 12. V12 USB (for the keyboard question)

- [ ] With the radio on and nothing connected, measure the voltage on the USB-C port's VBUS
      pin. Any state in which the radio outputs 5 V would allow a keyboard without a powered
      hub (`docs/03-phase2-edgetx-v12.md`).
