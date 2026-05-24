# SendFS

> **Cross-device file transfer + HTTP file server, in one app.**
> LAN peer-to-peer sending (from LocalSend) and browser-accessible file serving (from dufs) fused together.

English | [中文](README.md)

---

## What this project is

**SendFS** is a Windows desktop app **synthesized with AI collaboration** on top of two excellent open-source projects:

- **[LocalSend](https://github.com/localsend/localsend)** — Flutter cross-platform P2P file transfer (encrypted, cloud-free, account-free).
- **[dufs](https://github.com/sigoden/dufs)** — A versatile HTTP file server written in Rust (browse, upload, download, range, search, …).

LocalSend solves **device-to-device** private transfer; dufs solves **zero-install browser access** to files. SendFS folds them into a single Windows desktop app. With AI as a coding partner I ported the dufs feature surface to Dart, unified the UIs, redesigned the brand, and added cross-domain features such as **letting the browser trigger a P2P send from the server** end.

The repository is **not managed by git**; the AI-assisted conversation log effectively replaces commit history.

---

## TL;DR

A single Windows app that lets you **AirDrop-style** push files to phones, **and** opens its files to any browser on your LAN—both pipes share the same root directory.

## Features

### 1. P2P LAN transfer (LocalSend protocol, untouched)
- mDNS / UDP multicast discovery of nearby devices
- TLS with self-signed cert; nothing ever leaves the LAN
- Send: files, folders, text, links, APKs, clipboard
- Optional PIN, auto-accept, custom destination directory
- **Fully compatible** with official LocalSend clients (Android / iOS / macOS / Linux / Web)

### 2. HTTP file server (dufs-style, rewritten in Dart)
Mounted at `/fs/*`. Open `https://<your-IP>:53317/fs/` in any browser:
- **Browse**: breadcrumbs, file sizes, modified times
- **Upload**: drag & drop, multi-file, `PUT` / `PATCH` resumable
- **Download**: streamed; HTTP Range (`bytes=A-B`, `A-`, `-N`); 416 for out-of-range
- **Bulk archive**: select files, click once, server streams a ZIP
- **Preview**: inline view for images / video / audio / PDF / Markdown / plain text
- **Edit**: in-browser editor for common code & text formats
- **Manage**: new file / folder / Markdown templates, move / rename, delete
- **Search**: recursive server-side, results in a list view
- **CORS / Basic Auth**: opt-in
- **Bi-lingual + Theme**: zh / en interface; auto-follow system light/dark; one-tap toggle

### 3. Reverse browser-initiated send (only here, not in either upstream)
**From the dufs web page, push files on the server to any nearby LocalSend / SendFS device.**
- Check files → click the "Send to device" icon → modal lists nearby devices → pick one
- The **server**, not the browser, runs the P2P upload. The browser uploads zero bytes.
- Real-time total and per-file progress bars; statuses: waiting / sending / done / declined / canceled / ...
- The browser polls `/fs/?action=progress&sessionId=...` for live updates

This is what sets SendFS apart from "running LocalSend and dufs side-by-side."

### 4. Unified root directory
- Incoming P2P files and the file-server's served directory share one root (default: system **Downloads**).
- The **Directory Settings** tab lets you pick / reset the root; the new SendFS icon highlights this hub.

### 5. Other desktop niceties
- System tray, autostart with Windows, Explorer "Send to" context menu
- Window placement memory
- Integration tests under `app/test/integration/file_server/` lock down file-server behavior contracts

---

## Tech stack

| Layer | Tech |
|---|---|
| UI | Flutter 3.25 (desktop), Material 3 |
| State | [Refena](https://pub.dev/packages/refena_flutter) (Notifier / Redux / View providers) |
| HTTP server | Custom `SimpleServer` (small `shelf`-like router with exact + prefix routes) |
| HTTP client | `rhttp` (Rust-backed) plus in-tree Rust `RsHttpClient` |
| Crypto | Self-signed TLS, HTTPS on by default |
| Rust bridge | `flutter_rust_bridge` 2.11.1 |
| Serialization | `dart_mappable` |
| i18n | `slang_flutter` (zh / en primary) |
| Storage | Portable `settings.json` next to the exe on Windows |

Architecture deep-dive: `app/docs/architecture.md`.

---

## Screenshots (placeholders)

> Put screenshots under `docs/screenshots/` and replace the placeholders below.

| | |
|---|---|
| Receive tab (radial icon spinning) | _docs/screenshots/receive.png_ |
| Send tab | _docs/screenshots/send.png_ |
| File-server web UI | _docs/screenshots/web.png_ |
| Send-progress dialog | _docs/screenshots/send-progress.png_ |

---

## Getting started

### Requirements
- Windows 10/11 x64
- For dev: Flutter 3.25+, Rust toolchain (for the `core/` bridge crate)

### Run from source
```bash
cd app
flutter pub get
flutter run -d windows
```
First run kicks off `flutter_rust_bridge` codegen, generates a TLS cert, and picks a default alias.

### Build a release
```bash
cd app
flutter build windows --release
```
Output: `app/build/windows/x64/runner/Release/`.

### Default port
- **53317** — LocalSend main port (P2P + file server + web share)
- After enabling the file server, open `https://<your-IP>:53317/fs/`
- Self-signed cert: accept it in the browser once

---

## Repository layout

```
sendfs/
├── localsend/                  # Main project (fork of LocalSend 1.17.0)
│   ├── app/                    # Flutter desktop app
│   │   ├── lib/
│   │   │   ├── pages/          # tabs/, send_page, progress_page, ...
│   │   │   ├── provider/       # Refena state
│   │   │   │   └── network/server/controller/
│   │   │   │       ├── receive_controller.dart      # LocalSend receive
│   │   │   │       ├── send_controller.dart         # LocalSend send
│   │   │   │       └── file_server_controller.dart  # dufs-style server (core)
│   │   │   ├── model/          # DTOs / state
│   │   │   └── widget/
│   │   ├── windows/runner/     # Native Windows wrapper
│   │   ├── assets/img/         # New SendFS icons
│   │   ├── docs/architecture.md
│   │   └── tools/gen_icon.py   # Procedural icon generator (PIL)
│   ├── common/                 # Shared Dart DTOs and isolate primitives
│   ├── core/                   # Rust: crypto / WebRTC / HTTP client
│   └── server/                 # Rust: standalone HTTP server
├── dufs/                       # Read-only upstream reference
└── README.md                   # this file
```

---

## How it relates to (and differs from) the upstreams

### Inherited from LocalSend
- P2P protocol, device discovery, Rust bridge, crypto, UI foundation
- **Fully compatible** with the official LocalSend protocol v2

### Inspired by dufs
- Routing style (`?action=mkdir`, `?action=move`, `?action=zip`, …)
- Upload / download / range / resume / search / Basic-auth semantics
- **Re-implemented in Dart** (no embedded dufs binary), so it lives inside the Flutter process and shares the LocalSend port, TLS cert and isolate.

### SendFS-only (built with AI collaboration)
- Whole dufs feature surface ported to Dart in `file_server_controller.dart`
- Browser HTML/CSS/JS (browse, upload, preview, edit, ZIP, search)
- **Browser-initiated P2P send** with live progress polling
- UI restructured: 6 tabs (Receive / Send / Web / File server / Directory / Settings)
- Branding: LocalSend → SendFS; new circular 4-way radial icon (procedurally generated with Pillow)
- Unified destination directory shared by receive + file server

### Deliberately **not** changed (avoid breaking deploys & system integration)
- TLS cert CN (`LocalSend User`) — changing it breaks older trusting clients
- Windows registry autostart key value `LocalSend`
- Explorer "Send to" file name `LocalSend`
- Dart package name `localsend_app` (a rename is a big refactor)
- Wire protocol & API paths `/api/localsend/v2/...`

---

## Security

- HTTPS + self-signed cert by default; browsers ask once to trust.
- When the file server is **off** (`dufsEnabled = false`), `/fs/*` rejects every request.
- Optional Basic Auth.
- For browser-initiated send: the server initiates a LocalSend session; the **target device must accept**. If the recipient has set a PIN, the PIN dialog appears on the SendFS desktop UI (the browser is told to coordinate).
- No telemetry; no outbound traffic (unless you intentionally use the LocalSend signaling server for cross-subnet discovery).

---

## Acknowledgements

- **[LocalSend](https://github.com/localsend/localsend)** by Tien Do Nam ([Apache-2.0](LICENSE))
- **[dufs](https://github.com/sigoden/dufs)** by sigoden (MIT / Apache-2.0)
- AI pair (Claude) contributed substantial code and design for the dufs port, UI rework, branding, and progress reporting.

---

## License

Inherited from LocalSend upstream: **Apache License 2.0**.
The dufs work referenced for guidance is dual-licensed MIT / Apache-2.0.
This repository as a whole is released under Apache-2.0; see `LICENSE`.
