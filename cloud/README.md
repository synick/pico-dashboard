# campvan-dash cloud

Remote access to the van from anywhere, sold as a subscription in the iPhone app:

| Tier | Gets |
|---|---|
| Bronze | Live readings and the last reading while the van is offline. Nothing stored. |
| Silver | Bronze, plus 7 days of history in the cloud |
| Gold | 30 days of history, plus a push alert when the van hasn't checked in for 2 hours (the threshold can be changed), and another when it's back |

**Status:** first cut. Runs on a laptop in Docker and passes `e2e.py`. Not
deployed anywhere yet. Sign in with Apple, StoreKit and push notifications
are stand-ins (see *Not done yet*).

## How it fits together

```
van: pico-dash container (backend/uplink.py) ──MQTT/TLS, client cert──▶ Mosquitto ──▶ api (ingest) ──▶ Postgres
phone: iPhone app ──HTTPS, access token──▶ api (/v1/...)
```

- **The van** keeps one MQTT connection open (port 8883). Its client
  certificate is its identity: the broker uses the certificate's CN
  (`dev_<16 hex>`) as the username, and `mosquitto/acl` only lets that
  username publish to `d/<CN>/up` and `d/<CN>/status`, and read
  `d/<CN>/cmd`. It sends one reading a minute, and every second for 2
  minutes after the app asks for its latest reading. Readings are queued
  while it's offline (up to a day) and sent as a batch when it reconnects.
- **The phone** never talks MQTT. It calls the API with an access token.
  The account comes from the token and never from the request, and every
  query filters on it. Someone else's device gets the same 404 as a device
  that doesn't exist.
- Topics and message formats: `cloudapi/payload.py`.

## Pairing a van after purchase

1. The app buys a subscription, then asks for a claim code: `POST /v1/claims`.
   The code is 8 characters (`XXXX-XXXX`), works once, and expires after 5 minutes.
   Only a keyed hash of it is stored.
2. On the van's Wi-Fi, the app gives the code to the van:
   `POST http://<van>:8080/api/cloud/pair {"code": "..."}`.
3. The van makes its own key (EC P-256), then sends a certificate request
   with the code to `POST /v1/provision`. The private key never leaves the
   van and never passes through the phone.
4. The cloud signs the certificate with the device CA. The CN is the device
   id the cloud assigns, whatever the request asked for. The cloud returns
   the certificate, the root CA and the broker address. The van keeps them
   in `DATA_DIR/cloud/`, with the key readable only by its owner.

## Run it on the laptop

```bash
.venv/bin/python cloud/ca.py init
```

```bash
WATCHDOG_S=2 docker compose -f cloud/docker-compose.yml up -d --build
```

```bash
.venv/bin/python cloud/e2e.py
```

`e2e.py` pairs two vans to two accounts with the real uplink code. It checks:
- each account sees only its own van
- one van's certificate can't publish to or listen on another van's topics
- tier limits, live mode and unpairing work
- the Gold offline and back-online alerts are sent

Without `WATCHDOG_S=2` everything passes except the offline alert, which takes longer.

To point the van server at it: set `CLOUD_URL=http://localhost:8000` in
`.env`, then pair with a code from `/v1/claims`.

## Certificates (`ca.py`)

| Folder | What | Where it goes |
|---|---|---|
| `secrets/root/` | root CA key and certificate | **nowhere**. Keep it off servers, and copy it somewhere safe |
| `secrets/ca/` | intermediate (signs vans), the ingest service's client certificate, root.pem | api `/ca` |
| `secrets/broker/` | broker certificate chain and key, client CA bundle | mosquitto |
| `secrets/cloud.env` | JWT secret, claim pepper, Postgres password | api, db |

Git ignores all of `secrets/`. When the broker gets a real hostname, run
`ca.py server --host mqtt.example.com` to re-issue its certificate. AWS IoT
Core accepts your own CA, so vans paired here can later move there without
pairing again. Only the broker's DNS name changes.

## A test server on a VPS (`tools/vps.py`)

A server that exists only while you test, billed by the hour:

```bash
.venv/bin/python tools/vps.py plan
```

```bash
.venv/bin/python tools/vps.py up
```

```bash
.venv/bin/python tools/vps.py e2e
```

```bash
.venv/bin/python tools/vps.py down
```

- `up` creates a Vultr server (Sydney, 1 vCPU / 2 GB, Debian 13 by default),
  installs Docker with cloud-init, opens 22/80/443/8883 in its own firewall
  group, and deploys this folder with Caddy in front of the API. It asks
  before creating anything.
- The API is served at `https://<a-b-c-d>.sslip.io`, a name that resolves to
  the server's address, so Caddy gets a Let's Encrypt certificate without any
  DNS set-up. The broker uses the same name on 8883, and `ca.py server`
  re-issues its certificate for that name on each deploy.
- `deploy` pushes changes to a running server. `status` shows what's running
  and roughly what it has cost. `ssh` opens a shell.
- `down` destroys it. Powered-off servers are still billed, so `down` is the
  only way to stop the charges.
- It only creates, lists, deploys to or destroys servers that are both
  labelled and tagged `campvan-test`. Anything else on the account is left alone.
- The API key comes from `VULTR_API_KEY` or the macOS Keychain item
  `vultr-api` (see the top of `tools/vps.py`), and is never printed.
- The test server runs with `CLOUD_DEV=1`. The dev endpoints need the
  `X-Dev-Key` header (`CLOUD_DEV_KEY` in `secrets/cloud.env`), so strangers
  can't create accounts or subscriptions on it. The root CA key stays on the laptop.

## Not done yet

- **Sign in with Apple** in place of `/v1/dev/token`.
- **StoreKit 2** in place of `/v1/dev/subscription`: check signed transactions
  with the App Store Server API, and handle App Store Server Notifications V2
  for renewals, lapses and refunds.
- **Push (APNs)** in place of the log line in `app.py:push()`.
- **Revocation at the broker.** An unpaired van can still connect, but the
  ingest service drops everything it sends. A CRL in Mosquitto would close
  that gap.
- **Certificate renewal** before the 825 days are up.
- **A live WebSocket** for the app. Polling `/latest` works for now.
- **The local server has no authentication** (see the main README), so
  anyone on the van's network could pair it to their own account. This
  matches the rest of the local API's trust model, but pairing deserves a
  confirmation on the van's own screen.
- **ESP32 as the gateway** (see `esp32/README.md`): it can reuse this topic
  layout and the claim flow.
