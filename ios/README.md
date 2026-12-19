# Campvan for iPhone and CarPlay

A native SwiftUI client for the campvan-dash server. It shows the same live
readings, history charts, alarms and internet feeds as the web page, and adds
a CarPlay screen. It's meant for personal use through TestFlight, not the
public App Store.

The phone talks to the server only (`/ws` for live data, `/api/*` for the
rest), never to the van's monitor directly, so nothing changes on the server.

## What's in it

- **Dashboard**: battery, tanks, temperatures, barometer, current and voltage
  sensors. Tap any reading for its history (6 h to 30 d). *Arrange tiles*
  (the grid button) reorders and hides tiles, and picks what CarPlay shows.
- **Bluetooth battery**: a battery's own BMS (Enerdrive B-TEC and other
  Topband batteries), when the server's Bluetooth bridge reads it: charge,
  power, time left, temperature, charge cycles, health, and each cell's
  voltage. Also a CarPlay tile, and its own history.
- **Alarms**: active alarms with Snooze 5 m / 30 m / Dismiss, and the
  server's alarm rules, which you can edit.
- **Internet**: the router's feeds, and which one is primary.
- **First launch**: the app searches the Wi-Fi network for the server and
  lists what it finds; tap one to connect, or type the address. Settings →
  *Find on network* runs the same search later.
- **Settings**: the server address (for example `http://192.168.1.10:8080`),
  appearance (System, Light or Dark), keep the screen on (optionally only
  while charging, for a dashboard mount), link status, and "reconnect monitor".
- **CarPlay** (driving-task app): a "Van" tab of tiles (iOS 26 and later; a list
  before that), chosen and ordered on the phone. Touch a tile for its last 24
  hours as a chart, with low, high and average. Also an
  "Alarms" list, refreshed every 3 s. When a new alarm fires, an alert offers
  Snooze 30 m / Dismiss.

The phone sends alarm notifications only while the app is open or was used
recently. iOS doesn't let an app keep a socket open in the background. The
server keeps checking alarms whatever the phone does.

Finding the server uses two methods at once:

- **Bonjour**: the server announces `_campvan._tcp` (see `backend/discovery.py`).
  This needs the container's host networking, which `docker-compose.yml`
  already uses.
- **Subnet sweep**: the app asks every address on the phone's Wi-Fi network
  (up to a /24) for `/api/health` on port 8080. It takes about 5–10 s and
  works even where multicast is blocked. Servers from before the Bonjour
  change are found this way too.

Plain `http://` works for addresses on the local network: private IPs,
`.local` names and bare hostnames (`NSAllowsLocalNetworking`). On first
connect, iOS asks for Local Network permission.

## Without a server (direct mode)

"Use without a server" on the setup screen makes the app read the van's
monitor itself: it listens for the monitor's UDP broadcasts (port 43210) and
reads the sensor list over a short TCP exchange (port 5001), the same way the
companion server does. It gives live readings only: no history, alarm rules,
notifications or internet controls, and nothing while the app is closed.

The protocol code is a Swift port of `backend/simarine/` in
`CampvanDash/Direct/`. `CampvanDashTests` checks it against the Python decoder
using `tests/fixtures/pico_capture.json`. If the Python decoding changes,
regenerate the expected values with `make_expected.py` in that folder.

On a real iPhone, receiving broadcasts needs Apple's multicast networking
entitlement. Request it at
developer.apple.com/contact/request/networking-multicast. Once approved, add
`com.apple.developer.networking.multicast` = YES to the entitlements files in
`CampvanDash/Resources/`. The simulator doesn't need it.

## Project layout

The Xcode project is generated from `project.yml` with
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
After you change `project.yml`, or add or remove files, run:

    cd ios && xcodegen generate

Your own settings go in `Config/Local.xcconfig`, which git ignores:

    cp Config/Local.xcconfig.example Config/Local.xcconfig

Set `DEVELOPMENT_TEAM` (developer.apple.com → Account → Membership details)
and `BUNDLE_ID`, for example `com.yourname.campvandash`.

## Run in the simulator

Open `CampvanDash.xcodeproj`, pick an iPhone simulator, then Run. In the app,
set Settings → server to `http://localhost:8081` while the replay server runs
(the "campvan-dash (replay capture)" launch config).

CarPlay: up to Xcode 26, in Simulator.app choose I/O → External Displays →
CarPlay. Simulator builds always carry the CarPlay entitlement, so this works
before Apple approves it.

Xcode 27 replaced Simulator.app with Device Hub, and its Device → CarPlay
Simulator works only with a real iPhone on a USB cable (a known issue in the
Xcode 27 release notes). Without one, look at the CarPlay art instead:
`CarPlayGalleryTests` draws every kind of tile (normal readings, low,
charging, missing and offline) and the 24-hour charts at CarPlay's sizes:

    cd ios && TEST_RUNNER_CAMPVAN_PREVIEW_DIR=/tmp/carplay xcodebuild test \
      -project CampvanDash.xcodeproj -scheme CampvanDash \
      -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
      -only-testing:CampvanDashTests/CarPlayGalleryTests

It writes one PNG per tile and `gallery.png` with them all (also attached to
the test result in Xcode). `docs/carplay-tiles.png` is a copy.

## TestFlight (internal testing)

1. **Create the app record.** In App Store Connect choose Apps → + → New
   App: iOS, a name, your bundle ID (register it first under Certificates,
   Identifiers & Profiles → Identifiers if it isn't in the list), and any SKU.
   The name must be unique across the whole App Store, even if you never
   publish.
2. **Archive.** In Xcode set the run destination to *Any iOS Device*, then
   choose Product → Archive.
3. **Upload.** In the Organizer choose Distribute App → TestFlight Internal
   Only → Upload. Automatic signing creates the certificate and profile.
4. **Test.** In App Store Connect open TestFlight → Internal Testing, add a
   group, add yourself (and up to 100 team members), then install with the
   TestFlight app on the phone. Internal builds skip App Review.
5. **Next builds.** Bump `CURRENT_PROJECT_VERSION` in `Local.xcconfig` for
   every upload. TestFlight builds expire after 90 days.

Export compliance is already answered: `ITSAppUsesNonExemptEncryption` is
`NO`.

## CarPlay entitlement

CarPlay apps need an entitlement from Apple. Request it at
<https://developer.apple.com/contact/carplay/> and choose the **Driving
Task** category: the app shows vehicle-related status (house battery, tanks)
while driving. Approval takes days to weeks.

Until it's approved, device and TestFlight builds go out **without** CarPlay.
Signing would fail with the entitlement, because Apple has not yet added it to
your provisioning profile. Once it's approved:

1. Under Certificates, Identifiers & Profiles → Profiles, check that your app's
   profile includes the CarPlay capability. Automatic signing usually picks it
   up.
2. Add this line to `Config/Local.xcconfig`:

       APP_ENTITLEMENTS = CampvanDash/Resources/CampvanDash-CarPlay.entitlements

3. Archive and upload again. The app then shows up on the car's screen when
   the phone is connected.

Driving-task apps may only use Apple's templates (lists, grids, alerts), at
most two screens deep. That's why the CarPlay side is plain lists rather than
the phone's gauges.
