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

## 5. First run: what the console should show

Watch the console (`mpremote … repl`, or Thonny) from a reset. Every line
starts with the seconds since boot, like `[12]`. Go stage by stage; if a
stage doesn't come, fix it before reading on.

| # | Stage | Expect (within) | If not |
|---|---|---|---|
| 1 | Start | `van telemetry esp32-xiao` (1 s) | A traceback here is a missing file or a typo in `config.py`: copy all five files again. |
| 2 | Wi-Fi | `Wi-Fi: connecting to <ssid>`, then `Wi-Fi up 192.168.x.x RSSI -55` (30 s) | It repeats every 35 s: wrong SSID or password, or out of range. The ESP32 only does 2.4 GHz. RSSI below about −80 is too weak to rely on. |
| 3 | Clock | `time from NTP` | `NTP failed: …` is fine with no internet: the board takes the time from the Pico's broadcasts instead. |
| 4 | Pico | `Pico heard at <pico-ip>`, then `Pico: N devices, M slots` (about 30 s) | Nothing heard: the board must be on the same network as the Pico (the UMR), and the Pico broadcasts on UDP 43210 (`PICO_UDP_PORT`). `Pico device list failed` is its TCP port 5001, which takes one client at a time: it retries, waiting up to a minute. |
| 5 | Server | `Server reachable` (about 30 s after Wi-Fi) | `Server unreachable, buffering: … HTTP 403` is the token: the same `SHADOW_TOKEN` on the board and in the container's `.env`, then restart the container. Any other error: check `SERVER_URL` (`http://`, the MeLE's address, port 8080, `/api/shadow`). Readings wait on flash meanwhile. |
| 6 | Battery | `Bluetooth on`, then once a minute `Battery: 77 % 13.20 V -6.10 A` | `Battery: not configured` means no `BMS_ADDRESS`, or aioble isn't installed (the `mip install aioble` step). `Battery read failed: …` now and then is the battery busy (the Enerdrive app or the bridge has it). Every minute: wrong address, out of range, or the bridge still reads every few seconds (`--interval 60`). |
| 7 | Steady | every 30 s `mem 61234 free, wifi/bt heap 35000, queue 0, sent 42, Pico fresh, gaps 0` | `queue` growing, `sent` not: not reaching the server (stage 5). `Pico silent`: stage 4. A `wifi/bt heap` falling towards 8000 ends in `Restarting: Wi-Fi/Bluetooth heap low` (the C3 does this; see below). |

Then, from the laptop, check the container is getting the same numbers. Give
it five minutes first (the container stores one sample a minute):

```bash
python3 tools/esp32_smoke.py --server http://<mele-address>:8080 --device esp32-xiao
```

It says whether the container has heard the board recently, then compares
each reading the board sent with the container's own over the same minutes:
the averages of the Pico's numbers should agree closely, the battery's
within a few per cent (the two read it at different moments). A single
minute can differ more when a load switches on or off: it's shown as the
worst minute, but only the averages decide. It ends in `PASS` or `FAIL` with the
reason. Add `--no-battery` for a board without `BMS_ADDRESS`.

Last, turn the watchdog on (`WATCHDOG = True`), copy `config.py` again,
reset, and leave it an hour: the console should keep printing the stage 7
line with `sent` rising and no `Restarting:` lines.

### Results so far

Fill in a row when a board has been through the stages above.

| Board | MicroPython | Stages 1–7 | Smoke test | Problems found |
|---|---|---|---|---|
| ESP32-C3 | 1.29 | all 7 (19 Dec; up 100 min, Pico fresh, no gaps, heap about 13 KB, battery read every minute) | 19 Dec: PASS, 33 readings compared: Pico values agree to within 0.1 A and 1 mV on average; battery SOC, voltage, temperature and cell voltages identical to the bridge's, current within 0.4 A | Bluetooth before Wi-Fi killed Wi-Fi within a minute; Bluetooth at the first battery connect crashed the controller (`emi.c 164`). Fixed in 062c347. The shared Wi-Fi/Bluetooth heap still runs low after battery reads; the board restarts itself (ba676b5). Battery reads timed out until the MeLE's bridge was set to `--interval 60` and its reads moved clear of the board's (see section 6). |
| XIAO ESP32S3 | | not run yet | | |
| Duinotech ESP32 | | not run yet | | |

## 6. Running side by side

- On the MeLE, slow the Windows bridge to once a minute so the two don't
  fight over the battery's single Bluetooth connection: `--interval 60`. The
  board takes its turn `BMS_OFFSET_S` (30 s) into each minute and listens
  for 6 s; the owner's Enerdrive app can still connect in between. A board
  that finds the battery busy logs it and tries the next minute.
- The bridge's reads fall wherever in the minute its task was started, so
  restart it on the minute (a second or two before :00) to keep it at
  about :00–:15, clear of the board's :30. Both then read every minute.
  Over days it drifts slowly; restart it again if the board starts logging
  `Battery read failed: TimeoutError()`.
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
