# Copy to config.py (kept out of git) and fill in. Upload both config.py
# and the other .py files to the board (see esp32/README.md).

WIFI_SSID = "your-van-wifi"
WIFI_PASSWORD = "..."

DEVICE_ID = "esp32-xiao"          # one per board; shows in the container as esp32.<id>.*

# The Pico: leave PICO_IP empty to use whichever Pico broadcasts first.
PICO_IP = ""
PICO_UDP_PORT = 43210
PICO_TCP_PORT = 5001

# The Enerdrive battery's Bluetooth address, from the container's battery
# screen or `bms-bridge.exe --scan`. Empty = don't read the battery.
BMS_ADDRESS = ""                  # e.g. "11:22:33:44:55:66"
BMS_ID = "main"                   # same id the MeLE's bridge uses, for comparing
BMS_EVERY_S = 60                  # connect, listen, disconnect once a minute
BMS_LISTEN_S = 6                  # ~2 readings (one every ~2.8 s)
BMS_OFFSET_S = 30                 # start this far into the minute: the MeLE's
                                  # bridge and the owner's app get the rest

# Where readings go: the MeLE container's /api/shadow (run side by side).
# SHADOW_TOKEN must match the container's .env.
SERVER_URL = "http://<mele-address>:8080/api/shadow"
SHADOW_TOKEN = "..."

SAMPLE_EVERY_S = 10               # one reading of every Pico metric
SEND_BATCH = 5                    # records per POST when backfilling (main.py caps it at 5)

# Reset the board if the program hangs. Leave False while trying things out
# in Thonny (once on it can't be stopped: the board resets 2 min after you
# press Stop); True once it lives in the van.
WATCHDOG = False
