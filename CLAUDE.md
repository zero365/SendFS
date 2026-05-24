# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this project is

**fsend** — a customized Windows desktop fork of [LocalSend](https://github.com/localsend/localsend) 1.17.0 with two added feature sets layered on top of the upstream P2P transfer:

1. **DUFS-style HTTP file server** mounted at `/fs/*` (`FileServerController`) — directory browse with checkbox-based ZIP selection download, upload (multipart / `PUT` / `PATCH` resume), `mkdir`, move/rename, delete, search, in-browser text edit, CORS, optional Basic auth, HTTP Range support.

The Flutter package name is still `localsend_app` — **not yet rebranded** to fsend.

## Architecture document (read first)

**`app/docs/architecture.md`** is the source of truth for: app lifecycle, Refena state graph, network controllers, Rust integration, persistence, transfer flows, and file server behavior.

Read it before designing changes to any of those areas. Update it as part of the change when those areas shift. The project is **not under git** — this doc is the authoritative record of "what's been built."

`app/docs/architecture_mindmap.md` is a complementary visual outline.

## Repo layout

| Path | Language | Role |
|---|---|---|
| `app/` | Dart (Flutter) | Windows desktop UI. Entry: `app/lib/main.dart`. Embeds the Rust core via `flutter_rust_bridge`. |
| `common/` | Dart | Shared DTOs + parent/child Isolate primitives. Used by `app/` and `cli/`. |
| `cli/` | Dart | Headless CLI variant. |
| `core/` | Rust | Crypto, HTTP client, protocol models, WebRTC. Embedded into the Flutter app. |
| `server/` | Rust (axum) | Standalone HTTP server, separate from the Flutter app. |
| `../dufs/` | Rust | **Read-only upstream reference** for HTTP server features. Read for protocol semantics; do not modify. |

## Project team (subagents)

`.claude/agents/` defines four specialized subagents. They are loaded when Claude Code is invoked with this directory as the working directory.

| Agent | Use when |
|---|---|
| **fsend-architect** | Designing new features, picking integration points, reviewing trade-offs |
| **fsend-ui** | Adding/changing widgets, screens, settings panels, i18n keys |
| **fsend-network** | Extending `FileServerController` / `ReceiveController`, protocol work, Rust HTTP integration |
| **fsend-qa** | Writing tests, particularly integration tests against the loopback `SimpleServer` |

**Default flow for new feature work:** **fsend-architect** designs → **fsend-ui** + **fsend-network** implement in parallel → **fsend-qa** adds tests → update `app/docs/architecture.md`.

## Common commands

Upstream LocalSend pins Flutter via **fvm** (see `.fvmrc`). If your system Flutter version differs, substitute `fvm flutter` for `flutter`.

### Flutter app

```bash
cd app
flutter pub get                                                  # triggers flutter_rust_bridge codegen on first run
flutter run -d windows                                           # debug run
flutter test                                                     # widget + unit tests
flutter test test/path/to/single_test.dart                       # single test file
dart run build_runner build --delete-conflicting-outputs         # regen *.mapper.dart + slang strings.g.dart
flutter build windows                                            # release build
```

### Rust sub-projects (standalone)

```bash
cd core   && cargo build && cargo test
cd server && cargo build && cargo test
```

### dufs reference (read-only)

```bash
cd ../dufs
cargo run -- . -A         # serve cwd with all operations enabled (port 5000) — useful for inspecting behavior
```

## Tech stack (settled — don't second-guess without reason)

See `app/pubspec.yaml` for exact versions.

- **State**: Refena (`NotifierProvider`, `ReduxProvider`, `ViewProvider`). **Not Riverpod.**
- **Rust bridge**: `flutter_rust_bridge` 2.11.1; generated code lives in `app/lib/rust/`.
- **HTTP server**: custom `SimpleServer` at `app/lib/util/simple_server.dart` (**not `shelf`**). Supports exact + prefix routes.
- **HTTP client**: `rhttp` (Rust-backed) + Rust `RsHttpClient` in `core/`.
- **i18n**: `slang_flutter` 4.9.0. JSON files in `app/assets/i18n/`; `en.json` is the canonical source.
- **Serialization**: `dart_mappable` 4.6.0 (codegen).
- **Desktop chrome**: `bitsdojo_window` + `window_manager` + `tray_manager`.
- **Files**: `file_picker`, `file_selector`, `desktop_drop`.
- **Persistence**: `shared_preferences`. On Windows it writes a portable `settings.json` next to the exe.

## Conventions

- **i18n**: every user-facing string must go through slang. Add keys to `app/assets/i18n/en.json` (canonical) and `zh-CN.json` at minimum. Run `build_runner` to regenerate `app/lib/gen/strings.g.dart`.
- **State**: prefer `NotifierProvider` for services with state, `ReduxProvider` for action-driven state, `ViewProvider` for derived views. Mirror existing patterns under `app/lib/provider/`.
- **Codegen files** (regenerate, never hand-edit): `*.mapper.dart`, `app/lib/gen/**`, `app/lib/rust/frb_generated.dart`, `app/lib/rust/api/*.dart`.
- **Isolate sync**: settings/server-state changes that affect the network isolate must follow the `IsolateSyncSettingsAction` / `IsolateSyncServerStateAction` pattern in `common/`.
- **DUFS file server routes**: `FileServerController.installRoutes()` mounts everything under `/fs/*`. Only responds when `settings.dufsEnabled == true`.
- **Path safety**: all filesystem access from `/fs/*` must go through `p.isWithin(root, fileSystemPath)` checks. Decode non-ASCII paths with `Uri.decodeComponent(request.uri.path)`.
- **Architecture doc**: keep `app/docs/architecture.md` in sync with significant changes — it's the project's memory.

## Current priorities

DUFS feature parity for the file server. **First tranche landed 2026-05-17** — see test suite at `app/test/integration/file_server/` for behavior contracts:

- ✅ **Streaming IO** — uploads (PUT / multipart) and downloads now stream via `IOSink` / `File.openRead`, no OOM on multi-GB files
- ✅ **Range downloads** — `bytes=A-B` / `A-` / `-N` → 206 + `Content-Range`; out-of-range → 416; `Accept-Ranges: bytes` advertised everywhere
- ✅ **Resumable uploads** — `PATCH` + `X-Update-Range: append`, plus `HEAD` to query the current offset

Still on the backlog (engage **fsend-architect** to scope each):

1. **WebDAV verbs** — `MKCOL`, `MOVE`, `COPY`, `PROPFIND` on `/fs/*` (the custom `?action=mkdir` / `?action=move&dest=` already work; WebDAV is for Finder / explorer mounting)
2. **Authentication** — Digest auth and sha-crypt (`$6$…`) hashed passwords on top of the existing Basic; per-path read/write ACLs. Mirror `../dufs/src/auth.rs`.
3. **ZIP streaming** — `_handleZipDownload` still buffers via a temp file; switch to streaming with `archive`'s `ZipEncoder.encodeStream`.

