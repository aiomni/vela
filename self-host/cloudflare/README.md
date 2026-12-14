# Vela self-hosted internet access

Deploy this directory in your own Cloudflare account to connect Vela Connect to one paired Mac over WebRTC. The Worker and one SQLite-backed Durable Object per host handle registration, presence and signaling. Cloudflare Realtime TURN supplies short-lived ICE credentials. Both Macs make outbound connections. A Cloudflare account is required only for the operator.

[Chinese deployment guide](README.zh-CN.md)

## Deploy

1. Copy this directory anywhere. Install Node.js 22.23+, 24.22+ or 26.12+ in the corresponding supported major and Python 3.9+. In your Cloudflare account, choose a workers.dev subdomain and create a Realtime TURN key. Keep its key ID and TURN key API token. Use matching Vela and Vela Connect builds that support protocol 1.
2. Run the following commands from the copied directory. The setup script prompts for the TURN credentials and writes a new permissions-restricted JSON file outside the checkout. Back it up privately.

   ```sh
   npm ci
   npm test
   npx cf auth login
   python3 setup-secrets.py ~/.config/vela-cloudflare/secrets.json
   npm run deploy -- --dry-run
   npm run deploy -- --secrets-file "$HOME/.config/vela-cloudflare/secrets.json"
   ```

3. Open `https://vela-signaling.<your-subdomain>.workers.dev/version`. Release 1.0.0 returns `{"version":"1.0.0","protocol":1}`. To enroll one Mac, generate a fresh code locally. Paste the result only into Vela on the host. The enrollment master stays on the operator's machine and in Worker Secrets.

   ```sh
   python3 -c 'import json,sys; print(json.load(sys.stdin)["ENROLLMENT_SECRET"])' < ~/.config/vela-cloudflare/secrets.json | node enroll.js
   ```

4. In Vela Settings → Remote, enable remote control, configure its password or Mac account and grant the required macOS permissions. Choose **Configure cloud service…**, enter the HTTPS origin and the enrollment code, then wait for **Cloud service online**. Click **Test TURN** to verify this Mac can allocate a relay address.
5. On the same LAN, connect from Vela Connect using the host address and its configured password. Verify the certificate fingerprint against Vela Settings. With that desktop session connected, choose **Allow pairing for one minute** on the host. In Vela Connect, choose **Session settings → Pair for internet access**. The first release stores one paired Mac per controller and one controller per host.
6. From an external network, click **Connect to [Mac name]** in Vela Connect. Keep Vela running and the host awake. The macOS lock screen, capture permissions and the single-controller rule still apply. Disconnect the existing LAN session before testing from another controller.

## Authentication, release and operations

The public origin serves protocol routes under /v1. Host enrollment consumes a per-host HMAC code and persists only hashes of the host and viewer routing tokens. Repeating an enrollment with the original credentials is safe if the response was lost. The Worker accepts one current host WebSocket. It correlates bounded HTTP requests with socket responses. The source Mac authenticates every encrypted request with the key transferred over the pinned LAN connection (AES-256-GCM with direction, epoch, request ID and timestamp as associated data). Both Macs should synchronize their clocks. Device grants bind to the existing authentication configuration and certificate public key and expire after 30 days. A fresh pairing replaces the previous grant. Session expiry, password changes and host revocation remain authoritative.

The host requests TURN credentials after controller authentication, at peer creation. Current credentials last 24 hours; reconnecting negotiates fresh credentials. Screen data and input use WebRTC over the selected ICE path. A Worker outage interrupts signaling and heartbeats. The host releases a disconnected session through its watchdog. The host reconnects with backoff after sleep or a network change.

The version lives in package.json. The cf config declares the HostRoom export with SQLite storage, which lets cf plan the namespace migration on deployment. Migration 001 in migrations/ initializes each object's registration schema idempotently. For upgrades, retain the Worker name, class, binding and secrets file and repeat the test, dry-run and deploy steps. For rollback, redeploy the previous compatible version against the same namespace. Incompatible schemas require a separate migration plan.

**Revoke access.** Use **Disconnect all sessions** to invalidate remembered-device access. **Remove cloud connection…** stops the connector and removes its Keychain registration. Enroll again with a new code to re-enable it. To retire the deployment, first remove the connection on the host, then revoke the TURN key and remove the Worker and namespace in the account. Removing the namespace discards its registrations.

**Verify a deployment.** From a hotspot, verify the saved host opens a real desktop and accepts keyboard and mouse input. Confirm the session disconnects after host revocation. To force the viewer to use TURN, quit Vela Connect and launch `open /Applications/Vela.app/Contents/Applications/VelaConnect.app --args --cloud-relay-test` (adjust the path for your installation). Click the paired Mac and check for **Connected via TURN** and corresponding Realtime usage. A normal launch restores automatic ICE routing. Verify reconnect after changing networks and after host sleep/wake. Local tests use disposable registrations; they do not issue real TURN credentials or capture a desktop.

**Costs.** The SQLite namespace supports Workers Free. Daily Worker request quotas include the viewer's signaling polls. TURN egress counts toward the account's Realtime allowance. See [Workers pricing](https://developers.cloudflare.com/workers/platform/pricing/), [Durable Objects pricing](https://developers.cloudflare.com/durable-objects/platform/pricing/) and [Realtime pricing](https://developers.cloudflare.com/realtime/sfu/platform/pricing/).
