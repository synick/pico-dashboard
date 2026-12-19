# ESP32 prototype (MicroPython)

A small board that reads the Pico and the Enerdrive battery itself, so it may
one day replace the MeLE container. For now it runs **side by side** with
the container and sends everything it reads to it (`/api/shadow`), where it
is stored as `esp32.<device>.*` next to the container's own readings, so
`tools/compare_shadow.py` can show whether the two agree. The UMR feed
switching and the web dashboard stay on the MeLE.

| File | |
|---|---|
| `main.py` | Wi-Fi, Pico UDP listener, Pico device list (TCP 5001), battery poll, sending + backfill, watchdog |
| `simarine.py` | Pico protocol, ported from `backend/simarine/` (tests check it gives the same numbers) |
| `topband.py` | Enerdrive B-TEC (Topband BMS) readings, ported from `backend/bms.py` |
| `buffer.py` | Readings kept on flash while the server can't be reached |
| `config.example.py` | Copy to `config.py` (git ignores it) and fill in |

## 1. Tools on the Mac

esptool is already installed (`/opt/homebrew/bin/esptool`). Add Thonny (an
editor with a MicroPython console) and mpremote (copies files from the
command line):

```bash
brew install --cask thonny
```

```bash
brew install mpremote
```

If Homebrew doesn't have mpremote, `python3 -m pip install --user mpremote` does the same.

## 2. Plug in the boards, find their ports

```bash
ls /dev/cu.*
```

- **Seeed XIAO ESP32S3** (USB-C): the S3 does USB itself, no driver needed.
  It shows up as `/dev/cu.usbmodem…`. For the first flash put it in its
  bootloader: hold **BOOT**, plug it in (or press **RESET**), let go.
- **Duinotech ESP32** (micro USB): it has a USB-serial chip. Look at the chip
  next to the USB socket: CP2102 shows up as `/dev/cu.usbserial-…` or
  `/dev/cu.SLAB_USBtoUART`, CH340 as `/dev/cu.usbserial-…` or
  `/dev/cu.wchusbserial…`. Recent macOS has drivers for both built in. If
  nothing new appears: try another cable first (many micro-USB cables only
  charge), then install the chip maker's driver (Silicon Labs "CP210x VCP"
  or WCH "CH34x"), allow it in System Settings → Privacy & Security, and
  replug. If flashing stalls at "Connecting…", hold **BOOT** (IO0) until it
  starts.
- **ESP32-C3 boards** (USB-C, e.g. a XIAO ESP32C3 or a "C3 SuperMini"): most
  use the C3's own USB port (USB serial/JTAG on GPIO 18/19), so no driver is
  needed and it shows up as `/dev/cu.usbmodem…`. Boards with a separate
  USB-serial chip show up as `/dev/cu.usbserial-…` instead, as above. For the
  first flash, or if flashing stalls at "Connecting…", put it in its
  bootloader: hold **BOOT** (GPIO 9), plug it in (or press **RESET**), let go.
  The C3 has too little RAM to run Wi-Fi, Bluetooth, the Pico's broadcasts
  and MicroPython comfortably together: `main.py` restarts it when the shared
  Wi-Fi/Bluetooth heap runs low (see the comments near the top of `main.py`).

## 3. Flash MicroPython

Download the latest **stable .bin** for each board from micropython.org:

- XIAO ESP32S3: <https://micropython.org/download/ESP32_GENERIC_S3/>, the
  **SPIRAM_OCT** variant (the XIAO has 8 MB octal PSRAM)
- Duinotech ESP32: <https://micropython.org/download/ESP32_GENERIC/> (the
  plain build; the SPIRAM one only if the board has PSRAM)
- ESP32-C3: <https://micropython.org/download/ESP32_GENERIC_C3/> (one build
  for all C3 boards with 4 MB flash or more, chip revision 3 or newer; tested
  here with v1.29.0)

Then, with the port from step 2 (note the different start address):

```bash
esptool --chip esp32s3 --port /dev/cu.usbmodemXXXX erase_flash
```

```bash
esptool --chip esp32s3 --port /dev/cu.usbmodemXXXX write_flash -z 0x0 ESP32_GENERIC_S3-SPIRAM_OCT-xxxx.bin
```

```bash
esptool --chip esp32 --port /dev/cu.usbserial-XXXX erase_flash
```

```bash
esptool --chip esp32 --port /dev/cu.usbserial-XXXX write_flash -z 0x1000 ESP32_GENERIC-xxxx.bin
```

```bash
esptool --chip esp32c3 --port /dev/cu.usbmodemXXXX erase_flash
```

```bash
esptool --chip esp32c3 --port /dev/cu.usbmodemXXXX --baud 460800 write_flash -z 0x0 ESP32_GENERIC_C3-xxxx.bin
```

The S3 and C3 start at `0x0`, the classic ESP32 at `0x1000`. If the C3's
write fails partway, leave out `--baud 460800` to use the slower default.
(Newer esptool versions also accept `erase-flash` / `write-flash`.) Press
**RESET** after flashing. Thonny: Tools → Options → Interpreter →
"MicroPython (ESP32)", pick the port; the console should show `>>>`.

## 4. Configure and copy the program

```bash
cp esp32/config.example.py esp32/config.py     # then fill it in
```

- `WIFI_SSID` / `WIFI_PASSWORD`: the van's Wi-Fi (the UMR, same as the Pico).
- `DEVICE_ID`: one per board, e.g. `xiao` and `duinotech`.
- `BMS_ADDRESS`: the battery's Bluetooth address (the battery screen in the
  dashboard, or `bms-bridge.exe --scan`). `BMS_ID` the same id the MeLE's
  bridge uses (the part after `bms.` in its metrics), so the two line up.
- `SERVER_URL`: the MeLE's address, `http://<mele-address>:8080/api/shadow`.
- `SHADOW_TOKEN`: any long random string; put the same in the container's
  `.env` as `SHADOW_TOKEN=` and restart it (`docker compose up -d`). The
  endpoint refuses everything until it's set.

Copy it all over, add aioble (MicroPython's Bluetooth library) and start:

```bash
mpremote connect /dev/cu.usbmodemXXXX mip install aioble
```

```bash
cd esp32 && mpremote connect /dev/cu.usbmodemXXXX cp simarine.py topband.py buffer.py config.py main.py : + reset
```

```bash
mpremote connect /dev/cu.usbmodemXXXX repl
```

The console prints a line every 30 s: free memory, queue, readings sent,
whether the Pico is heard, and how many Pico gaps the board saw itself.
(Thonny works too: open the files and use File → Save copy… → MicroPython
device.)

Leave `WATCHDOG = False` while trying things out: an ESP32 watchdog can't
be stopped once started, so the board would reset two minutes after you
press Stop. Turn it on once the board lives in the van.

## 5. Running side by side

- On the MeLE, slow the Windows bridge to once a minute so the two don't
  fight over the battery's single Bluetooth connection: `--interval 60`. The
  board takes its turn `BMS_OFFSET_S` (30 s) into each minute and listens
  for 6 s; the owner's Enerdrive app can still connect in between. A board
  that finds the battery busy logs it and tries the next minute.
- Compare, after a day or so (on the MeLE):

  ```bash
  docker exec pico-dash python tools/compare_shadow.py /data/history.db --hours 24
  ```

  Per metric: how much of the time both had a reading (coverage), and the
  mean and largest difference over 5-minute averages. Pico values should
  match exactly (same packets, same decode); battery values will differ a
  little because the two read at different moments.
- The board's own Pico gap count is a cross-check for the dropout log: if the
  board keeps hearing the Pico while the container logs a gap, the problem
  is on the MeLE's side, not the Pico's.

## What's not done yet

- Only the ESP32-C3 has run it so far (MicroPython 1.29): Wi-Fi, the Pico's
  broadcasts, battery reads over Bluetooth and sending to the container all
  worked together from a cold boot, once Bluetooth came on after Wi-Fi. Its
  RAM is the limit: after a battery read the shared Wi-Fi/Bluetooth heap can
  still run low, and the board then restarts itself (readings waiting on
  flash survive). The XIAO ESP32S3 and the Duinotech ESP32 still need a first
  run. The parsers are also tested on the Mac against the container
  (`tests/test_esp32_port.py`).
- The ESP32 only sends to the MeLE (plain HTTP on the van network). The cloud
  relay (MQTT over TLS) comes later.
- Barometer history (the Pico's 0xC1 frames), alarms and the dashboard stay
  on the MeLE.
