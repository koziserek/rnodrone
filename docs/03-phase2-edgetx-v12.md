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

Possible in principle, with two unknowns that need the hardware:

1. **Power and role.** The radio must act as USB host and the keyboard needs 5 V. Whether the
   V12's USB-C port can source VBUS is not visible in the firmware; if not, a powered hub or
   OTG Y-cable is required.
2. **Software.** A host stack (ST USBH or TinyUSB host with the HID class) must be added to
   EdgeTX for the H750 and switched in place of the device stack. The HAL host controller driver
   is already vendored; nothing uses it.

Alternative with less risk: a Bluetooth LE keyboard paired to the Bandit's ESP32, which has
BLE. Text entry then never touches EdgeTX.
