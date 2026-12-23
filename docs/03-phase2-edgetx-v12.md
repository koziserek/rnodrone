# Phase 2: HelloRadio V12 and EdgeTX

## Facts from the EdgeTX tree

- The V12 is an upstream target: `radio/src/targets/hrs/v12`, board `helloradio-h750`
  (STM32H750, 320x240 colour LCD, no touch, rotary encoder, SDRAM, QSPI flash, UF2 firmware).
- External module bay: S.Port pin on USART1 (PA9, half duplex), PPM/serial on USART6 (PC6/PC7).
  EdgeTX runs external CRSF over the S.Port pin, which is the only bay signal the Bandit's ESP32
  uses (GPIO13).
- An internal 3-pin UART4 header (PH13/PH14) is exposed as an AUX serial port, which Lua can use
  (`serialWrite` / `serialRead`, port mode "LUA").
- USB: device stack only (CDC, mass storage, HID joystick). There is no USB host class stack in
  the tree. The USB-C data lines pass through a switch shared with a charger MCU (`USB_GPIO_SEL`).

## Where the Reticulum stack runs

The radio cannot host RNS, so the stack runs on the Bandit's ESP32 (microReticulum) and the radio
is a thin terminal. The module exposes a small message-level protocol: get/set radio parameters,
identity and announce, send message, poll inbox.

## Stage 2a: no EdgeTX changes

Make the firmware answer as a CRSF device on GPIO13. EdgeTX already polls an external CRSF
module, and Lua can exchange arbitrary CRSF frames with it (`crossfireTelemetryPush` /
`crossfireTelemetryPop`), the mechanism the ELRS Lua script uses. A Lua tool on the SD card then
provides:

- radio configuration (frequency, bandwidth, SF, CR, power),
- status (RSSI, SNR, airtime, announces heard),
- a simple LXMF inbox and compose screen using the on-screen keyboard.

CRSF frames carry about 60 bytes, so messages are chunked. Stock firmware keeps the radio
updatable and flyable.

## Stage 2b: EdgeTX fork

Only needed for what Lua cannot do: a native messaging screen, notifications while flying, and
keyboard input.

## USB HID keyboard

Checked against both firmwares on 2026-12-23.

**Bandit Nano: not through its USB-C port.** The classic ESP32 has no USB controller; the port
is a USB-to-serial bridge and can only be a device. A bit-banged low-speed USB host exists for
this chip, but it needs two spare GPIOs wired to a USB socket, so a hardware modification. A
Bluetooth LE keyboard needs no hardware change.

**HelloRadio V12: possible in firmware, with one hardware unknown.**

- The USB data lines are on PA11/PA12, the STM32H750's full-speed OTG controller, which can act
  as host. VBUS is sensed on PB12.
- EdgeTX contains only the device stack. ST's host controller driver is in the tree but switched
  off (`HAL_HCD_MODULE_ENABLED` is commented out), and there is no host class stack.
- Work needed in an EdgeTX fork: enable the host controller driver, add a host stack with the
  HID class (ST USB Host library or TinyUSB), add a "keyboard" choice next to the existing USB
  modes, and feed key presses into the text-entry widget and to Lua.
- **Power is the unknown.** A host must supply 5 V to the keyboard. The firmware shows a charger
  and a switch that routes the data lines either to the H750 or to a separate charging
  controller, but nothing that drives 5 V out of the port. Unless the hardware turns out to
  support that, the keyboard needs external power: a powered hub or a Y-cable that injects 5 V.

To test on the hardware: whether the port outputs 5 V in any state, and whether the data switch
passes host-mode traffic.
