# SpanSend — Zero-Cloud Cross-Network P2P File & Message Bridge

**Like LocalSend, across any network — works straight in any browser (including iPhone Safari), with end-to-end encryption and zero cloud message storage.**

![License](https://img.shields.io/badge/license-Apache%202.0-0d9488)
![Platform](https://img.shields.io/badge/platforms-Android%20%7C%20Web%20PWA%20%7C%20iOS%20Safari-0284c7)

- **Official Website & Quick Guide**: [https://spansend.minicastai.com](https://spansend.minicastai.com)
- **Live Web Bridge (PWA)**: [https://spansend.minicastai.com/app](https://spansend.minicastai.com/app) (Desktop Chrome/Edge & iPhone Safari, zero install · Web `v1.0.2`)
- **Android APK Download**: [GitHub Releases (`v1.0.2`, `arm64-v8a` 28.97 MB / `armeabi-v7a` 21.54 MB / Universal 82.67 MB)](https://github.com/wuhanwhite1979/spansend/releases/latest)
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

## Release Verification (`v1.0.2` · Build 3)

| Artifact / Field | Details / SHA-256 |
| :--- | :--- |
| **Android Package** | `app.spansend.bridge` (`v1.0.2` · `versionCode = 3`) |
| **`SpanSend-1.0.2-build3-arm64-v8a-release.apk`** (28.97 MB · recommended) | `dabdc847c2b20e4ec68619252c7859a210bdbccd282693949cd05a33f26fe669` |
| **`SpanSend-1.0.2-build3-armeabi-v7a-release.apk`** (21.54 MB · 32-bit) | `b3a56ecf55c175de238030cc5afb83994c669e5bc44135533076d136e8ce854b` |
| **`SpanSend-1.0.2-build3-release.apk`** (82.67 MB · Universal `arm64-v8a`/`armeabi-v7a`/`x86_64`) | `851a238e353ada1fbeafcc4e154173f266d43d6aadb960e71ae87a028c9018a2` |
| **Signing Certificate SHA-256 (`CN=SpanSend`)** | `481668ef8aa6ae1612bb277f3d3f6b6ad9cdfbaf4ae5a471b83ec6c8fa2e4cbe` |
| **Web Bridge Version** | `v1.0.2` (`Build 3`, `spansend-web-v4`) |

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
| **Free / Self-Hosted** | **$0** | Open-source Android & Web PWA, unlimited full-speed LAN/P2P, **daily 10-minute free Pro TURN trial (no card)**, default encrypted signaling (`relay.minicastai.com`), full Docker self-hosting |
| **Pro Relay (Founding Early Bird)** | **$19/yr** ($1.58/mo) or **$2.99/mo**<br>*(regular $39/yr · $4.99/mo)* | First 200 Founding Members lock this rate forever · Managed TLS TURN + dedicated MQTT relay (Singapore · expanding to US/EU), high-speed traversal behind strict corporate/5G NAT, instant `MC-CFG:` activation across Android, Desktop & iPhone Safari |
| **Team Self-Hosted** | **$99/yr** *(Early Bird · regular $299/yr)* | Private cluster setup assistance, custom white-label branding, seat control & member offboarding console, priority support |

To wire up your own checkout links in `web/js/billing.js`, configure your **Creem** or **Paddle** checkout URLs (both act as Merchant of Record and handle global VAT/sales tax).

---

## Security & Protocol Compatibility

- **Identity**: 32-byte random seed → 43-char Base64URL X25519 public key (`LX3:<account>:<pubkey>`).
- **Wire Encryption**: X25519 ECDH → HKDF-SHA256 → AES-256-GCM with AAD (`senderId/recipientId`) and ±180s replay window.
- **No Telemetry / No Content Filtering**: Messages and files stay strictly between paired devices.

## License

Licensed under the [Apache License 2.0](./LICENSE).
