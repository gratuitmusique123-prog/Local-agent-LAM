# Sarah APNs relay (experimental, personal deployment)

This is **not** an official emergency system. No delivery or feed freshness guarantee. Use the official Home Front Command app and sirens for safety. Do not impersonate a government alert. The Oref web feed is undocumented for third-party use; confirm authorization, accessibility and reliability before enabling polling. Failures are unknown, never all-clear. Tests use fictional fixtures, never live push.

A permanently running HTTPS server is required, not periodic GitHub Actions. The server is single-installation; do not expose it as a multi-user public service.

Setup (server operator):
1. Enable Push Notifications for the existing Apple app identifier, regenerate compatible signing profiles; add aps-environment through Xcode signing (development for development profiles, production for TestFlight/distribution). Do not commit .p8 keys or device tokens.
2. Install dependencies from requirements.txt. Use Python 3.11+ and a private persistent state directory. Set SARAH_RELAY_SECRET (random 32+ characters), APNS_KEY_PATH (server-only .p8 path), APNS_TEAM_ID, APNS_KEY_ID, APNS_TOPIC (actual app bundle ID), APNS_ENV=production for TestFlight. Put service behind HTTPS with one worker, rate-limited inbound access. Run uvicorn relay:app --host 127.0.0.1 --port 8080.
3. Enroll the iPhone using POST /v1/device with bearer secret, JSON {"token":"<APNs device token>", "israel":false}. Enable israel only with explicit user opt-in. /v1/watch-start is authenticated and emits a normal branded notification, not a governmental warning. /v1/status distinguishes unavailable and not subscribed.
4. Only after feed permission and end-to-end testing set SARAH_ENABLE_OREF_FEED=1. The relay checks every 10 seconds when enrolled and subscribed. No promise of instant delivery. Never publish real fixture alerts. 
5. The iPhone must register for APNs using a signed build with appropriate capability and send its token over HTTPS; the Watch must have authenticated access to the same personal relay to call /v1/watch-start when WatchConnectivity cannot wake the phone. The existing app also has a local WatchConnectivity notification fallback. The relay is not yet deployed, and neither an APNs token nor a key is available in this repository.

No GitHub-hosted server, API key, entitlement approval or live push delivery is implied.
