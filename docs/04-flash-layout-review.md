# Flash layout review

Reviewed 2026-12-23 from source code and the compiled image. Nothing here has been observed on
hardware. The flash size (4 MB) is still an assumption until `esptool flash_id` is run on the
module.

## Decision (2026-12-23)

Assume 4 MB of flash and drop the bundled Python packages. Implemented in the
`radiomaster-bandit-nano` environment, not yet tested on hardware:

| Partition | Offset | Size | Use |
|---|---|---|---|
| `app0` | `0x010000` | 2560 KB | Firmware code (79 % used, 533 KB free) |
| `spiffs` | `0x290000` | 384 KB | Reticulum store (LittleFS) |
| `console` | `0x2F0000` | 1024 KB | Web console site (SPIFFS) |

- The console image is rebuilt from the upstream one by `Console/repack_no_packages.py`: every
  page, the manual and all images are kept, the five packages are removed, and their seven
  download links point to a short page with the `pip install` command. The result is read back
  and compared. It needs at least 960 KB, so the 1024 KB partition has 64 KB to spare.
- The console and the Reticulum store no longer share a partition, which removes the
  mutual-erase conflict described below.
- Still to confirm on hardware: the real flash size, and that 384 KB is enough for the
  Reticulum store (the path table is configured for 192 KB; other stored data is unmeasured).

**Hazard:** `rnodeconf`'s install, update and console-flashing functions write the console image
at `0x210000`, which is now inside the code partition and would corrupt the firmware. On this
module use `rnodeconf` only for provisioning, and flash with `pio` / `esptool`.

The rest of this document is the review that led to the decision.

## Conclusion

Moving the boundary is safe for the firmware itself, but it cannot be done without touching the
web console: with 4 MB of flash, the current code, the full console site and Reticulum storage
do not fit together. No layout change has been made.

## The budget

| Item | Size |
|---|---|
| Flash (assumed) | 4096 KB |
| Fixed overhead (bootloader, partition table, settings, crash dump) | 128 KB |
| Available for code, console site and Reticulum storage | 3968 KB |

What the three users of that space need:

| User | Needs | Notes |
|---|---|---|
| Firmware code | 2027 KB today | 99 % of the current 2048 KB code partition |
| Web console site | about 1840 KB | The shipped image is 1920 KB and nearly full |
| Reticulum storage | 250 KB or more | Path table alone is configured for 8 x 24 KB |
| **Total** | **about 4120 KB** | More than the 3968 KB available |

The console site is large because it bundles the Reticulum manual (HTML, PDF, EPUB) and
installable copies of `rns`, `lxmf`, `nomadnet` and `rnsh`, so that an RNode can bootstrap other
machines without internet access.

## What fills the console image

Unpacked from the shipped `Release/console_image.bin` (202 files, 1607 KB of content; the
filesystem adds about 15 % because of the many small files):

| Content | Size | Can it shrink? |
|---|---|---|
| Python packages (`rns` 440, `nomadnet` 163, firmware source 109, `lxmf` 61, `rnsh` 45) | 818 KB | No: already compressed archives |
| Text: manual 295 KB, site pages and scripts | 532 KB | Barely: already gzip at maximum; a stronger compressor measured 7 % smaller, and browsers do not accept Brotli over plain HTTP |
| Images: PNG 151 KB, WebP 105 KB | 257 KB | PNG to WebP might save about 100 KB; removing all images saves 257 KB |

Compression and images together free at most about 300 KB. Fitting a 1024 KB console partition
needs about 720 KB removed, so it cannot be done without dropping packages. Dropping the
`rns` and `nomadnet` packages plus converting the PNGs comes to about 700 KB, which is marginal;
dropping all packages (818 KB) fits with every page, the manual and all images intact.

## What fills the firmware image

From the linker map of the `radiomaster-bandit-nano` build:

| Component | Size |
|---|---|
| Bluetooth (classic, Bluedroid) | 707 KB |
| WiFi and radio PHY | 319 KB |
| microReticulum | 301 KB |
| C/C++ runtime | 132 KB |
| Network stack and web server | 130 KB |
| Firmware sources | 87 KB |
| mbedTLS | 40 KB |
| Everything else (drivers, RTOS, filesystems) | about 310 KB |

## What depends on the current layout

1. **`rnodeconf` uses fixed addresses.** It writes the console image at `0x210000`, and its
   "extract firmware from device" feature reads exactly 2 MB of code from `0x10000`. With a
   different boundary, `rnodeconf` can still provision the module (EEPROM, firmware hash), but
   flashing and extraction must be done with our own commands.
2. **The firmware's Makefile** builds the console image at a fixed 1,966,080 bytes and flashes
   it at `0x210000`.
3. **Firmware hash validation is not affected.** The firmware hashes its own running code
   partition, wherever it is.
4. **Settings (EEPROM emulation) are not affected.** They live in the separate settings
   partition.
5. **Changing the layout erases Reticulum storage** (identity, path table). Irrelevant on a new
   module, relevant for later changes.

## An existing conflict in the upstream firmware

Found while reviewing; it applies to every 4 MB ESP32 board in this firmware, not only ours.

The console and Reticulum storage use the *same* partition with *different* filesystems:

- `Console.h` mounts it as SPIFFS with format-on-failure.
- Reticulum storage (microStore) mounts it as LittleFS with format-on-failure.

By reading the code, each one erases the other's data when it starts: booting normally wipes the
console site, and entering console mode wipes the Reticulum identity and path table. This is
unverified on hardware. If it is confirmed, the console site does not survive normal use today,
which weakens the case for reserving 1.9 MB for it.

## Options

| Option | Code space | Console site | Reticulum storage | Cost |
|---|---|---|---|---|
| A. Keep the layout | 2048 KB (21 KB free) | Full, but shares its partition as above | Shares | No room for phase 2 code |
| B. Code 3072 KB, one shared 896 KB partition | about 1045 KB free | Must shrink to under about 600 KB | 250 KB or more | Console loses the bundled manual and packages |
| C. Code 2560 KB, storage 384 KB, console 1024 KB (separate partitions) | about 530 KB free | Must shrink to under 1 MB | Own partition, conflict fixed | Console loses some bundled content |
| D. Larger flash chip | As needed | Full | Own partition | Only if the module has more than 4 MB, or the chip is replaced |

Options B and C keep the console feature itself (configuration pages, guides) but drop part of
its offline library. Option A keeps everything and blocks phase 2. There is no option on 4 MB
that keeps every byte of the console site and also adds room for code.

## Recommendation

1. Read the real flash size when the hardware arrives. If it is 8 MB or more, option D makes the
   question disappear.
2. If it is 4 MB, choose C: separate partitions fix the storage conflict, and 530 KB is enough
   for the radio-bay link and LXMF. Which console content to drop is a decision for the owner;
   the installable Python packages are the largest single block.
3. Before either, confirm the storage conflict on hardware, since it changes how much the
   console's offline library is worth keeping.
