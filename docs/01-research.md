# Research: what to build on

Checked on 2026-12-22 against the upstream repositories (commit dates in brackets).

## Summary

- **Python is not an option on either device.** The Python code is the reference *Reticulum
  stack* (RNS), which needs CPython on a host. RNode *firmware* has always been C++ (Arduino).
  Neither the Bandit's ESP32 nor the V12's STM32H750 can run RNS.
- **Use C++: `attermann/microReticulum_Firmware`** as the base. It is a fork of the official RNode
  firmware that behaves as a normal RNode by default and can also run a Reticulum stack on the
  ESP32 itself. Phase 2 needs that, because the radio cannot host a stack.
- **Rust is a credible later alternative, Go is not.** No Rust project ships RNode firmware for
  the classic ESP32 today; it would be a from-scratch firmware.

## Firmware candidates

| Project | Language | State | Fit |
|---|---|---|---|
| `markqvist/RNode_Firmware` [2026-09] | C++ / Arduino, Makefile + arduino-cli | Reference modem firmware; has a `genericesp32` SX1276 target | Works as a plain modem only |
| `liberatedsystems/RNode_Firmware_CE` [2026-02] | C++ / Arduino | Community fork, multi-radio boards | Plain modem only, less active |
| `attermann/microReticulum_Firmware` [2026-11] | C++ / PlatformIO | RNode firmware plus embedded microReticulum stack, `generic-esp32` env, web console, provisioning | **Recommended** |
| Meshtastic `radiomaster_900_bandit_nano` | C++ | Supported Meshtastic variant | Not Reticulum, but the proven hardware reference for this module |

The on-device stack (`attermann/microReticulum` [2026-11]) lists Transport, Link, Resource,
IFAC and a NomadNet example as done; Ratchets and Channel/Buffer are open. I did not find an LXMF
implementation in it, so LXMF message packing would be our own work (the format is small:
msgpack plus an Ed25519 signature).

## Rust

| Project | Notes |
|---|---|
| `evelant/rete` [2026-04] | `no_std`, Embassy; examples for ESP32-S3, ESP32-C6, RP2040; has `rete-iface-lora` and `rete-lxmf-core`. Pre-release, and its own gap analysis lists missing pieces. No classic-ESP32 example. |
| `leviculum` (Codeberg) | Claims embedded to desktop coverage; not inspected. |
| Beechat `Reticulum-rs`, `Rusticulum` | Host-side stacks that talk *to* an RNode. Not firmware. |

A Rust build would need the Xtensa toolchain (`espup`), `esp-hal`, an SX1276 driver (`lora-phy`),
and a re-implementation of the RNode KISS protocol if `rnodeconf` and Sideband compatibility
matter. It gains memory safety and a cleaner async design, but loses the working RNode feature
set (display, EEPROM provisioning, firmware hash checks, BLE). Worth revisiting once the
hardware port is proven in C++.

## Go

`Reticulum-Go` (Quad4) and `go-reticulum` are host-side stacks. TinyGo support for the classic
ESP32 is too limited for this firmware. Go is only relevant for a companion tool on a PC.

## Sources

- https://github.com/markqvist/RNode_Firmware
- https://github.com/liberatedsystems/RNode_Firmware_CE
- https://github.com/attermann/microReticulum_Firmware
- https://github.com/attermann/microReticulum
- https://github.com/meshtastic/firmware (variants/esp32/radiomaster_900_bandit_nano)
- https://github.com/ExpressLRS/targets (TX/Radiomaster Bandit Micro.json, targets.json)
- https://github.com/evelant/rete
- https://codeberg.org/nilu96/leviculum
- https://github.com/jrl290/Rusticulum
- https://pkg.go.dev/git.quad4.io/Networks/Reticulum-Go
- https://github.com/EdgeTX/edgetx (radio/src/targets/hrs/v12)
- https://fosdem.org/2026/events/attachments/9NCWUR-reticulum_community_meetup_implementations_migration_and_future/slides/262533/reticulum_dimz1j8.pdf
