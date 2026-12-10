Claude wrote or updated this file from the sources that it names. Where it says that a thing is absent, closed or not set, it speaks of those sources alone.

# Threat model: Orbhoarder

## system
Orbhoarder is a Path of Exile toolkit for a group of friends. It is made of awakened-poe-trade/ (an Electron overlay fork, "the app"), PathOfBuilding/ (a PoB fork) and pathofbuilding-poe2/ (a PoB PoE2 fork) [CLAUDE.md:3]. The app's main process runs an HTTP and WebSocket server. Its own windows load from that server, and the renderer talks to main through `/events` [awakened-poe-trade/main/src/server.ts:21, 190-199]. The server also runs a CORS proxy at `/proxy/<host>/...` to GGG sites, poe.ninja and poeprices.info [awakened-poe-trade/main/src/proxy.ts:18-25, 117-200].
Whom it trusts: paired phones that hold the remote key, GitHub releases and the PoB fork pins, and data from poe.ninja, GGG and the wikis. There is no Orbhoarder-run server or homelab hosting: everything runs on each friend's PC, and the only third parties are GitHub, GGG, poe.ninja, poeprices.info and the wikis. Updates come from Deathloom/awakened-poe-trade GitHub releases [awakened-poe-trade/main/electron-builder.yml:3-9]. The PoB (PoE1) copy is pinned to one fork commit (`POB_PIN`, main/src/pob/pob-pin.ts) and its files are checked against that commit's manifest SHA-1 [awakened-poe-trade/SECURITY-BASELINE.md:6.5]. The PoE2 copy is pinned the same way (`POB2_PIN` plus the `POB2_HELPER` files and hashes, main/src/pob/pob2-pin.ts). A push to a PoB fork reaches players only after a PR in awakened-poe-trade moves the pin; fork master is released only on the owner's go.
Build: electron-builder makes an NSIS installer for Windows, an AppImage for Linux and a dmg for macOS. The installer turns off the runAsNode, NODE_OPTIONS and inspect fuses [awakened-poe-trade/main/electron-builder.yml:20-23, 50-62]. Windows builds are not code-signed [awakened-poe-trade/SECURITY-BASELINE.md:70].

## adversaries
- Local processes and browser pages on the PC can reach the system. The server listens on 127.0.0.1:47284 by default [awakened-poe-trade/main/src/server.ts:55, 277-278]. A browser page can try ws://127.0.0.1:<port>/events or use DNS rebinding [awakened-poe-trade/main/src/request-guard.ts:3-6].
- Devices on the same LAN can reach the system. When "Phone or other devices" is on, the server listens on 0.0.0.0 [awakened-poe-trade/main/src/server.ts:285-288]. A `--listen=host:port` argument can also set the host [awakened-poe-trade/main/src/server.ts:280-284].
- Operators of the third-party hosts the proxy forwards to, and anyone who can read their logs [awakened-poe-trade/main/src/proxy.ts:18-25].
- Anyone on the same LAN or Wi-Fi who can sniff traffic: the phone link is plain HTTP and carries the key in the pairing URL and cookie. ACCEPTED RISK (owner decision): home/friend LANs only, key needed, phone cannot change settings or send game input.
- Anyone who can tamper with the trusted upstreams: GitHub releases, the PoB forks, poe.ninja and the wikis.
- A malicious or compromised build-sync repo or friend's build file (PoB Build Sync pulls builds from GitHub repos; builds must stay data, never run).
Entry points:
- HTTP static files [server.ts:71-105]
- `/config` [server.ts:261-271]
- `/uploads/` GET and POST [awakened-poe-trade/main/src/host-files/file-uploads.ts:23-76]
- `/proxy/` [proxy.ts:117]
- WebSocket `/events` and `/events?client=hud` [server.ts:190-199, 224-246]
- also referenced, not read: `/live-data/` and `/wiki-data/` [server.ts:73]

## assets
Trust boundaries in code:
- Each request and WebSocket upgrade passes a Host, Origin and Sec-Fetch-Site guard before any route sees it [server.ts:29-53; request-guard.ts:63-94].
- A non-loopback socket address or a non-loopback Host header needs the remote key when the server listens wide [request-guard.ts:57-79].
- Other devices may send only the events allow-listed for them [request-guard.ts:118-211; server.ts:232-235].
- Paths are confined to the app folder and the uploads folder [request-guard.ts:97-108; file-uploads.ts:27].
Assets:
- The phone remote-access key [awakened-poe-trade/main/src/remote-key.ts; SECURITY-BASELINE.md:41]. 
- The GitHub sign-in token: PoB's Build Sync uses a GitHub App ("POE Builds sync") with the OAuth device flow, no client secret. Kept in Windows Credential Manager and shared by PoB and the overlay's headless SyncServer.lua [PathOfBuilding/src/Modules/BuildSyncAuth.lua; SECURITY-BASELINE.md:3.2]. 
- The GGG OAuth token inside PoB (PKCE, client_id `pob`, redirect to a localhost listener on ports 49082-49084 during sign-in) [PathOfBuilding/src/Classes/PoEAPI.lua; src/LaunchServer.lua]. It is upstream PoB's own character import, used only inside PoB on the user's click. The Orbhoarder overlay never calls character or stash endpoints (project rule).
- The game log and the price-check item text [request-guard.ts:144, 172-175]
- The user's PoB builds and friends' builds [request-guard.ts:126-143]
- The ability to post to GitHub as the user [CLAUDE-SECURITY-20261206-143156/CLAUDE-SECURITY-RESULTS.md:25]
- The integrity of updates and of the PoB pin [SECURITY-BASELINE.md:66-69]

## out-of-scope
What follows reports the repository's own statements and exempts nothing from the audit.
- A link swapped in between the check and the write of a loot filter is accepted as a risk. It needs a local attacker who can already write to Documents [SECURITY-BASELINE.md:51].
- Windows code signing is not done [SECURITY-BASELINE.md:70].
- Moderate advisories in build-only tooling (eslint, minimatch in electron-builder) are accepted [SECURITY-BASELINE.md:84-87].
- The poe.ninja economy-endpoints rule is still in progress [SECURITY-BASELINE.md:59].

## production
- awakened-poe-trade/: the Orbhoarder Electron app (main/, renderer/, ipc/, CI workflows) [CLAUDE.md:3]
- PathOfBuilding/: PoB fork (Lua, runs in PoB's LuaJIT runtime). Fork additions: Build Sync (Modules/BuildSync*.lua, GitHub device flow, https-only requests), SyncServer.lua and ImpactServer.lua (headless stdin/stdout JSON helpers for the overlay, no network listener), secure-random PKCE (Modules/SecureRandom.lua). Fork release gated by fork-release.yml, smoke test fork-smoke.yml.
- pathofbuilding-poe2/ (GitHub: PathOfBuilding-PoE2): the same for PoE2. Pinned from the app by POB2_PIN and the POB2_HELPER hashes.
- Both forks track upstream (PathOfBuildingCommunity) by fetch only. Upstream code is large and mostly out of scope; audit fork-added files and the paths that read friends' builds, import codes and sign-in.

## facts
- Languages: TypeScript (Electron main process; Vue renderer per SECURITY-BASELINE.md:20). The PoB forks are Lua [CLAUDE.md, awakened-poe-trade/CLAUDE.md].
- Routes are defined as listeners on one `http` server: server.ts:72, 261; file-uploads.ts:23, 44; proxy.ts:117. WebSocket messages are dispatched at server.ts:224-245.
- CSP on .html: `script-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'` [server.ts:57, 84]. Styles, images and connections are left open [SECURITY-BASELINE.md:20].
- Session: the remote key is accepted as `?key=` (16-128 chars) or as the cookie `orbhoarder_key` [request-guard.ts:36-44]. A key in the URL sets the cookie with `HttpOnly; SameSite=Strict; Max-Age=31536000`, without `Secure` [server.ts:48-50]. Keys are compared in constant time [request-guard.ts:47-52].
- The key is 24 random bytes in base64url [remote-key.ts:43]. It is stored with safeStorage where available, otherwise as a plain file with mode 0600 [remote-key.ts:18-33; SECURITY-BASELINE.md:41].
- The pairing URL holds the key in plain HTTP: `http://<lan-ip>:<port>/?desktop&key=<key>` [awakened-poe-trade/main/src/tools.ts:84]. The server listens on plain HTTP.
- The key is stripped from the address bar after pairing with `history.replaceState` (renderer/src/main.ts:17), and app pages send `Referrer-Policy: no-referrer` (server.ts:86). Fixed on dev in PR "Don't forward the phone link key to third-party sites through /proxy/" (commit ca52319).
- A request with no Origin is accepted after the Host, key and Sec-Fetch-Site checks [request-guard.ts:86]. Remote access is off unless `apt-data/remote-access.json` holds `enabled: true` [awakened-poe-trade/main/src/remote-access.ts:15-19]. When the server listens on loopback only, no key is required from loopback connections [server.ts:32-33; request-guard.ts:73-79].
- Proxy:
  - Forwards only an allow-list of request headers (accept, accept-language, cache-control, content-type, if-modified-since, if-none-match, pragma, x-requested-with) [main/src/proxy-headers.ts; proxy.ts:136]. Cookie, Referer and Authorization are never forwarded, so the remote key cannot reach third parties (earlier scan finding F1, fixed).
  - Uses `useSessionCookies: true` and `referrerPolicy: 'no-referrer-when-downgrade'` [proxy.ts:142-143].
  - Lets only PROXY_HOSTS through [proxy.ts:119-122].
  - On non-cached responses, passes all response headers (including set-cookie) back to the client [proxy.ts:188-193]. Cached poe.ninja copies drop set-cookie [proxy.ts:86].
- `/uploads/` POST accepts only image extensions and up to about 16 MB. Files are named by MD5 [file-uploads.ts:44-76]. No per-device check was found in that file. HTTP routes are gated only by the server.ts:29-53 guard.
- Serialization: WebSocket messages are JSON.parse'd. Malformed ones are dropped, and only `CLIENT->MAIN::` and `OVERLAY->MAIN::` names are accepted [server.ts:227-231; request-guard.ts:199-201].
- Other devices never become the last-active client that gets price-check text [server.ts:209-213, 236-239].
- Webview and window hardening (sandbox, contextIsolation, no nodeIntegration) is stated in SECURITY-BASELINE.md:14-21. Not verified in the window code by this file.
- Fork rules that matter to audits: no GGG character or stash endpoints from the overlay, no automation of game input, no memory reading, GGG art loaded at runtime only. Security-relevant scan history: baseline scans of all three repos on 2026-12-06 (awakened-poe-trade: one LOW, F1 above, since fixed).
- Not covered by this model: window-hardening code (stated in SECURITY-BASELINE.md:14-21, not re-verified), CI workflow permissions, and upstream PoB code outside the fork's additions.

<!-- cspell:ignore pathofbuilding homelab Referer Orbhoarder Deathloom PKCE poeprices poecdn Electronegativity safeStorage DPAPI replaceState nodeIntegration sandboxed NSIS AppImage dmg runAsNode ninja poewiki poe2wiki Cargo LuaJIT stdin stdout Wi-Fi sniff -->
