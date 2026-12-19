# SpanSend — Zero-Cloud Cross-Network P2P File & Message Bridge

**Like LocalSend, across any network — works straight in any browser (including iPhone Safari), with end-to-end encryption and zero cloud message storage.**

![License](https://img.shields.io/badge/license-Apache%202.0-0d9488)
![Platform](https://img.shields.io/badge/platforms-Android%20%7C%20Web%20PWA%20%7C%20iOS%20Safari-0284c7)

- **Official Website & Quick Guide**: [https://spansend.minicastai.com](https://spansend.minicastai.com)
- **Live Web Bridge (PWA)**: [https://spansend.minicastai.com/app](https://spansend.minicastai.com/app) (Desktop Chrome/Edge & iPhone Safari, zero install · Web `v1.0.1`)
- **Android APK Download**: [GitHub Releases (`v1.0.1`, `arm64-v8a` 28.97 MB / `armeabi-v7a` 21.50 MB / Universal 82.62 MB)](https://github.com/wuhanwhite1979/spansend/releases/latest)
- **Default Signaling Relay**: `wss://relay.minicastai.com/mqtt` (Web) / `relay.minicastai.com:8883` (Android MQTTS), configurable anytime under **Server & Relay** for self-hosted Docker or Pro Relay nodes.
- **Contact / Team Inquiries**: [wuhanwhite1979@gmail.com](mailto:wuhanwhite1979@gmail.com)

---

## Why SpanSend?

- **Cross-Network P2P + Auto Fallback**: Full-speed direct WebRTC P2P on LAN/Wi-Fi (96 KiB sliding window, SHA-256 verified, zero-RAM disk streaming on Chrome/Edge). When strict corporate or 5G symmetric NAT blocks hole-punching, it automatically falls back to **end-to-end encrypted MQTT relay** within 6 seconds — no firewall changes needed.
- **No Cloud Database, No Phone Number**: Identities are pure RFC 7748 X25519 keys generated locally on your device. Every signaling and relay envelope is sealed with X25519 + HKDF-SHA256 + AES-256-GCM.
- **Zero-Install Web & iPhone Safari PWA**: Open the web app in Chrome, Edge, or iOS Safari, scan a QR code, and start bridging text, clipboard screenshots, and files between phone and desktop.
- **Flexible Message & File Forwarding**: Forward single items, multi-select batch forward, or merged chat digests with an optional note — reusing local cached files with zero re-upload.
- **One-Command Self-Hosting**: Spin up your own authenticated MQTT + TLS TURN + Web PWA stack in 3 minutes with Docker Compose.

---

## Release Verification (`v1.0.1` · Build 2)

| Artifact / Field | Details / SHA-256 |
| :--- | :--- |
| **Android Package** | `app.spansend.bridge` (`v1.0.1` · `versionCode = 2`) |
| **`SpanSend-1.0.1-build2-arm64-v8a-release.apk`** (28.97 MB · recommended) | `6d0944a47444a7c418d1e6587aee25b78e9b4c66c1989383e2135f3d07c8050b` |
| **`SpanSend-1.0.1-build2-armeabi-v7a-release.apk`** (21.50 MB · 32-bit) | `6317d024a0f1b350072cda6c86c4b39e6eff3097f78463ac4c007249d4f9f8b1` |
| **`SpanSend-1.0.1-build2-release.apk`** (82.62 MB · Universal `arm64-v8a`/`armeabi-v7a`/`x86_64`) | `147d9586558c274fca1a144c1bc08838d9400d471c5b25fb81add867f2b2427c` |
| **Signing Certificate SHA-256 (`CN=SpanSend`)** | `481668ef8aa6ae1612bb277f3d3f6b6ad9cdfbaf4ae5a471b83ec6c8fa2e4cbe` |
| **Web Bridge Version** | `v1.0.1` (`Build 2`, `spansend-web-v3`) |

---

## Repository Structure

```text
spansend/
├── mobile/          # Lightweight Android Flutter app (~29 MB arm64-v8a)
├── web/             # Official landing page (index.html) + Web Bridge PWA (app.html)
├── docker/          # Self-hosted stack: Mosquitto (WSS/MQTTS) + coturn (TLS) + Nginx
├── LICENSE          # Apache License 2.0
└── README.md
```

---

## Quick Start

### 1. Try the Web Bridge (Desktop or iPhone Safari)
Open **[https://spansend.minicastai.com/app](https://spansend.minicastai.com/app)** directly, or serve `web/` locally:
```bash
cd web
python3 -m http.server 8765 --bind 127.0.0.1
# Open http://localhost:8765/app.html in Chrome, Edge, or Safari
```
> **Note**: WebCrypto (`crypto.subtle`) requires HTTPS or `localhost`. For mobile Safari testing, deploy `web/` behind HTTPS (Cloudflare Pages / Nginx / GitHub Pages).

### 2. Build the Lightweight Android APK (~29 MB `arm64-v8a`)
```bash
cd mobile
flutter pub get
flutter test
flutter build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=../symbols
```
Output: `mobile/build/app/outputs/flutter-apk/app-release.apk`

### 3. Self-Host Your Private Server (Docker Compose)
```bash
git clone https://github.com/wuhanwhite1979/spansend.git
cd spansend/docker
cp .env.example .env
# Edit .env with your domain, public IP, MQTT credentials, and TURN credentials
# Place your TLS cert (fullchain.pem / privkey.pem) in ./certs/
docker compose up -d
```
Then generate an `MC-CFG:...` config token in Web Bridge **Server / Backup** (or paste your `wss://` + `turns://` credentials) and scan/paste it into Android **Me → Server & Relay** to switch all devices to your private cluster.

---

## Plans (Open-Core)

| Tier | Price | What's Included |
| :--- | :--- | :--- |
| **Free / Self-Hosted** | **$0** | Open-source Android & Web PWA, unlimited full-speed LAN/P2P, default encrypted signaling (`relay.minicastai.com`), full Docker self-hosting |
| **Pro Relay (Personal)** | **$4.99/mo** or **$39/yr** | Managed TLS TURN + dedicated relay nodes, high-speed traversal behind strict corporate/5G NAT, instant `MC-CFG:` activation across Android, Desktop & iPhone Safari |
| **Team Self-Hosted** | **$299/yr** | Private cluster setup assistance, custom white-label branding, seat control & member offboarding console, priority support |

To wire up your own checkout links in `web/js/billing.js`, configure your **Creem** or **Paddle** checkout URLs (both act as Merchant of Record and handle global VAT/sales tax).

---

## Security & Protocol Compatibility

- **Identity**: 32-byte random seed → 43-char Base64URL X25519 public key (`LX3:<account>:<pubkey>`).
- **Wire Encryption**: X25519 ECDH → HKDF-SHA256 → AES-256-GCM with AAD (`senderId/recipientId`) and ±180s replay window.
- **No Telemetry / No Content Filtering**: Messages and files stay strictly between paired devices.

## License

Licensed under the [Apache License 2.0](./LICENSE).
