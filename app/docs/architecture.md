# LocalSend 应用架构文档

## 1. 项目概述

LocalSend 是一个开源的跨平台文件传输工具，支持在局域网内通过 HTTP/HTTPS 或 WebRTC 进行点对点文件传输。本项目为 Flutter 桌面端（Windows）定制版本，集成了类 DUFS 的文件服务器功能。

| 项目 | 说明 |
|------|------|
| 前端框架 | Flutter 3.25+ |
| 状态管理 | Refena (Redux-inspired) |
| 跨语言桥接 | flutter_rust_bridge 2.11.1 |
| 后端语言 | Dart + Rust |
| 目标平台 | Windows (桌面端) |
| 数据持久化 | SharedPreferences (便携式 JSON 文件) |
| 代码生成 | build_runner + dart_mappable + slang + freezed |

---

## 2. 目录结构

```
localsend/app/
├── lib/
│   ├── main.dart                 # 应用入口
│   ├── config/
│   │   ├── init.dart             # 初始化流程 (preInit / postInit)
│   │   ├── theme.dart            # 主题配置
│   │   └── refena.dart           # Refena 观察者配置
│   ├── gen/                      # 代码生成目录
│   │   ├── strings.g.dart        # i18n 翻译 (slang 生成)
│   │   └── assets.gen.dart       # 资源索引 (flutter_gen 生成)
│   ├── model/
│   │   ├── persistence/          # 持久化模型 (设置状态)
│   │   ├── state/                # 业务状态模型
│   │   │   ├── send/             # 发送会话状态
│   │   │   ├── server/           # 服务器/接收会话状态
│   │   │   └── settings_state.dart
│   │   └── cross_file.dart       # 跨平台文件抽象
│   ├── pages/
│   │   ├── home_page.dart        # 主页 (4 个 Tab)
│   │   ├── tabs/
│   │   │   ├── receive_tab.dart  # 接收标签
│   │   │   ├── send_tab.dart     # 发送标签
│   │   │   ├── web_tab.dart      # Web 设置标签 (网络+文件服务器)
│   │   │   └── settings_tab.dart # 设置标签
│   │   ├── settings/             # 子设置页面
│   │   └── ...                   # 进度页、接收页等
│   ├── provider/
│   │   ├── network/
│   │   │   ├── server/
│   │   │   │   ├── server_provider.dart
│   │   │   │   └── controller/
│   │   │   │       ├── receive_controller.dart
│   │   │   │       ├── send_controller.dart
│   │   │   │       └── file_server_controller.dart
│   │   │   ├── send_provider.dart
│   │   │   ├── nearby_devices_provider.dart
│   │   │   └── webrtc/
│ │   ├── settings_provider.dart
│   │   ├── persistence_provider.dart
│   │   └── ...
│   ├── rust/                     # flutter_rust_bridge 生成代码
│   │   ├── frb_generated.dart
│   │   └── api/
│   │       ├── webrtc.dart
│   │       ├── http.dart
│   │       └── crypto.dart
│   ├── util/
│   │   ├── simple_server.dart    # 轻量级 HTTP 路由框架
│   │   ├── native/               # 平台原生代码
│   │   ├── i18n.dart
│   │   └── ...
│   └── widget/                   # 自定义组件
├── rust_builder/                 # Rust 构建封装 (cargokit)
├── assets/
│   ├── i18n/                     # 翻译 JSON 文件
│   ├── img/                      # 图片资源
│   └── web/                      # Web 界面静态资源
└── common/                       # 共享包 (DTO + 多线程架构)
    └── lib/
        ├── model/dto/            # 共享数据传输对象
        ├── src/isolate/          # Parent/Child Isolate 通信
        └── ...
```

---

## 3. 应用生命周期

### 3.1 启动流程

```
main(args)
  └── preInit(args)
      ├── WidgetsFlutterBinding.ensureInitialized()
      ├── initLogger()                    # 日志初始化
      ├── RustLib.init()                  # 初始化 Rust 运行时
      ├── Rhttp.init()                    # 初始化 Rust HTTP 客户端
      ├── PersistenceService.initialize() # 加载 settings.json
      ├── initI18n()                      # 初始化国际化
      ├── initTray() / WindowManager      # 桌面端托盘/窗口管理
      ├── 单实例检测 (HTTP ping 127.0.0.1)
      └── RefenaContainer 创建
          ├── Provider 覆盖 (settings, deviceInfo, dynamicColors...)
          └── parentIsolateProvider 初始化
              └── IsolateSetupAction      # 启动子 Isolate
  └── runApp(RefenaScope)
      └── LocalSendApp
          └── HomePage
              └── postInit()
                  ├── startServerFromSettings()   # 启动 HTTP 服务器
                  ├── StartMulticastListener      # 多播发现监听
                  └── SetupSignalingConnection    # WebRTC 信令连接
```

### 3.2 核心 Watchers

`LocalSendApp` 包裹了多层生命周期监听组件：

- **TrayWatcher** - 系统托盘事件（最小化到托盘、右键菜单）
- **WindowWatcher** - 窗口状态（关闭、焦点）
- **LifeCycleWatcher** - 应用生命周期
  - `resumed` → `InitLocalIpAction` 刷新本机 IP
  - `detached` → `IsolateDisposeAction` 释放子 Isolate
- **ShortcutWatcher** - 键盘快捷键

---

## 4. 状态管理架构 (Refena)

应用使用 **Refena** 进行状态管理，它是一种受 Redux 启发的框架，支持 `NotifierProvider`、`ReduxProvider`、`ViewProvider`。

### 4.1 核心 Provider

| Provider | 类型 | 职责 |
|----------|------|------|
| `settingsProvider` | `NotifierProvider` | 用户设置（别名、端口、主题、语言、DUFS 配置等） |
| `serverProvider` | `NotifierProvider` | HTTP 服务器状态（运行中/停止、别名、端口、会话） |
| `sendProvider` | `NotifierProvider` | 发送会话管理（文件队列、上传进度、会话状态） |
| `nearbyDevicesProvider` | `ReduxProvider` | 附近设备发现（扫描状态、设备列表） |
| `localIpProvider` | `ReduxProvider` | 本机 IP 地址管理 |
| `securityProvider` | `Provider` | TLS 证书和密钥对 |
| `parentIsolateProvider` | `ReduxProvider` | 多线程控制器（Parent/Child Isolate 同步） |
| `progressProvider` | `Provider` | 文件传输进度跟踪 |
| `selectedSendingFilesProvider` | `ReduxProvider` | 待发送文件选择 |
| `signalingProvider` | `ReduxProvider` | WebRTC 信令服务器连接 |

### 4.2 状态同步机制

`settingsProvider` 和 `serverProvider` 变更时，会自动触发 `IsolateSyncSettingsAction` / `IsolateSyncServerStateAction`，将状态同步到子 Isolate（用于网络扫描和文件上传）。

---

## 5. 网络层架构

### 5.1 HTTP 服务器

基于 Dart 原生 `HttpServer`，外包自定义的 `SimpleServer` 路由框架。

**`SimpleServer`** (`lib/util/simple_server.dart`):
- 支持**精确路由**匹配 (`Route(method, path)`) 和**前缀路由**匹配 (`addPrefixRoute`)
- 支持 GET / POST / PUT / DELETE
- 提供扩展方法：`respondJson()`、`respondAsset()`、`readAsString()`、`ip`、`deviceInfo`

**服务器启动流程** (`server_provider.dart`):
```dart
ServerService.startServer()
  ├── 绑定端口 (HttpServer.bind / bindSecure)
  ├── ReceiveController.installRoutes()   # /api/localsend/v1/* / v2/*
  ├── SendController.installRoutes()      # /, /main.js, /api/localsend/v2/download
  ├── FileServerController.installRoutes() # /fs/* (前缀路由)
  └── SimpleServer.start()
```

### 5.2 控制器职责

#### ReceiveController (接收控制器)
处理局域网内其他 LocalSend 客户端发来的文件传输请求。

| 端点 | 方法 | 功能 |
|------|------|------|
| `/api/localsend/v2/info` | GET | 返回本机设备信息 |
| `/api/localsend/v2/register` | POST | 设备注册 |
| `/api/localsend/v2/prepare-upload` | POST | 文件传输请求准备 |
| `/api/localsend/v2/upload` | POST | 接收文件二进制流 |
| `/api/localsend/v2/cancel` | POST | 取消传输 |
| `/api/localsend/v2/show` | POST | 唤醒窗口（单实例检测） |

**接收流程**：
1. 对方发送 `prepare-upload` 请求
2. 创建 `ReceiveSessionState`，弹出 `ReceivePage` 等待用户确认
3. 用户确认后返回 `PrepareUploadResponseDto`（含 sessionId 和文件 token）
4. 对方发送 `upload` 携带文件流
5. 校验 token 后通过 `saveFile()` 写入磁盘/相册

#### SendController (发送/Web分享控制器)
处理"通过链接分享"模式（Web Send）。

| 端点 | 方法 | 功能 |
|------|------|------|
| `/` | GET | 返回 web 分享页面 |
| `/api/localsend/v2/prepare-download` | POST | Web 客户端请求下载 |
| `/api/localsend/v2/download` | GET | 实际文件下载 |

#### FileServerController (文件服务器控制器)
集成的类 DUFS 文件服务器，挂载在 `/fs/*`。

| 功能 | 方法/参数 | 说明 |
|------|-----------|------|
| 目录浏览 | GET | 生成 HTML 文件列表页面 |
| 文件下载 | GET | 流式输出文件流；支持 HTTP `Range` 请求（`bytes=A-B` / `A-` / `-N`），命中时返回 206 + `Content-Range`，超界返回 416 |
| 文件上传 | POST multipart / PUT | **流式落盘**（`File.openWrite()` + `addStream`），支持任意大小文件 |
| 断点续传上传 | PATCH + `X-Update-Range: append` | dufs 兼容：将请求体直接 append 到目标文件 |
| 查询当前长度 | HEAD | 客户端续传前用 HEAD 拿 `Content-Length`，从该偏移继续 PATCH |
| 新建文件夹 | POST `?action=mkdir` | |
| 移动/重命名 | POST `?action=move&dest=` | |
| 删除 | DELETE | 文件/目录删除 |
| 搜索 | GET `?search=` | 递归文件名搜索 |
| ZIP 下载 | GET `?zip` | 目录打包下载 |
| 文本编辑 | GET `?edit` | 在线编辑器 |
| CORS | OPTIONS | 跨域支持；`Allow-Methods` 含 `GET/POST/PUT/PATCH/DELETE/HEAD/OPTIONS`，`Allow-Headers` 含 `Range / X-Update-Range`，`Expose-Headers` 含 `Content-Range / Accept-Ranges / Content-Length` |
| Basic Auth | 请求头 | 可选用户名密码验证 |

**安全机制**：
- 目录遍历防护：`p.isWithin(root, fileSystemPath)`
- 仅当 `settings.dufsEnabled == true` 时响应请求
- 中文等非 ASCII 路径：`Uri.decodeComponent(request.uri.path)` 解码

**流式 IO**（`_streamToFile`）：
- 上传/下载均走 `IOSink` / `File.openRead([start,end])`，从不把整文件加载到内存
- PUT / multipart 失败时删除半成品；PATCH（`append: true`）失败时**保留**已落盘部分以便客户端续传
- 测试覆盖在 `app/test/integration/file_server/`：用 `localhost:0` 起真 HTTP server + 真临时目录，覆盖流式上传、Range（200/206/416）、PATCH 续传、HEAD 偏移查询、回归

### 5.3 设备发现

| 方式 | 实现 | 说明 |
|------|------|------|
| **多播发现** | UDP 224.0.0.167:53317 | 主发现方式，通过 `common` 包的 Isolate 实现 |
| **HTTP 扫描** | 子网 IP 轮询 | 备选方式，向子网内所有 IP 发送 `/info` 请求 |
| **WebRTC 信令** | `wss://public.localsend.org/v1/ws` | 公网中继发现，用于不同网络环境 |

### 5.4 WebRTC

**信令流程**：
1. `signalingProvider` 通过 `flutter_rust_bridge` 调用 Rust `connect()` 连接信令服务器
2. 收到 `Offer` 消息后创建 `WebRTCReceiveService`
3. Rust 层处理 SDP 协商、ICE 候选、数据通道建立
4. 文件数据通过 Rust channel 流回 Dart

---

## 6. UI 架构

### 6.1 主页结构

`HomePage` 使用 `PageView` 管理 4 个标签页，根据屏幕尺寸自适应：

- **桌面端**：左侧 `NavigationRail`（扩展/收起）+ 右侧内容区
- **移动端**：底部 `NavigationBar`
- **拖拽支持**：`DropTarget` 接收拖入的文件/文件夹，自动跳转到发送页

### 6.2 标签页

| Tab | 页面 | 功能 |
|-----|------|------|
| 接收 | `ReceiveTab` | 显示设备别名、IP 地址、快速保存开关、服务器状态 |
| 发送 | `SendTab` | 文件选择、附近设备列表、扫描按钮、发送模式 |
| Web 设置 | `WebTab` | 网络参数（别名、端口、多播）、文件服务器配置 |
| 设置 | `SettingsTab` | 主题、语言、接收目录、动画等常规设置 |

### 6.3 导航

使用 `routerino` 包进行页面跳转：
- `context.push(() => const SendPage())`
- `context.push(() => const ProgressPage())`
- `context.push(() => const ReceivePage())`

---

## 7. Rust 集成 (flutter_rust_bridge)

### 7.1 架构

```
Dart (Flutter)  <--flutter_rust_bridge-->  Rust (rust_lib_localsend_app)
    lib/rust/frb_generated.dart                rust/src/lib.rs
    lib/rust/api/webrtc.rs                     rust/src/api/webrtc.rs
    lib/rust/api/http.rs                       rust/src/api/http.rs
    lib/rust/api/crypto.rs                     rust/src/api/crypto.rs
```

### 7.2 Rust 模块

| Rust 模块 | 功能 |
|-----------|------|
| `crypto` | 生成 TLS 密钥对、证书验证 |
| `http` | `RsHttpClient` HTTP 客户端封装，支持 prepare_upload、upload、cancel |
| `webrtc` | WebRTC 信令连接、Offer/Answer 协商、文件收发控制器 |
| `logging` | 调试日志桥接 |
| `stream` | Dart-to-Rust 字节流桥接（用于文件上传） |

Rust 核心逻辑位于 `../../core` crate，Flutter 侧的 Rust crate 仅作为 FFI 封装层。

---

## 8. 数据持久化

### 8.1 存储后端

| 平台 | 后端 | 文件位置 |
|------|------|----------|
| **Windows (默认)** | `SharedPreferencesPortable` | `exe 同级目录/settings.json` |
| Windows (旧版兼容) | `SharedPreferencesFile` | `%APPDATA%/LocalSend/settings.json` |
| Android/iOS | `SharedPreferences` | 系统沙盒 |

### 8.2 存储内容

- 用户设置（别名、端口、网络、DUFS 配置、主题、语言）
- TLS 安全上下文（私钥、证书）
- 接收历史记录
- 收藏设备
- 窗口尺寸和位置

### 8.3 迁移系统

`PersistenceService` 维护版本号 (`ls_version`)，启动时执行 `_runMigrations()` 处理 schema 升级。

---

## 9. 文件传输流程

### 9.1 发送方流程

```
SendTab (用户选择文件)
  └── selectedSendingFilesProvider
      └── sendProvider.startSession(targetDevice)
          ├── HTTP POST /prepare-upload  ---> ReceiveController
          │   └── 对方返回 sessionId + fileTokens
          ├── 打开 ProgressPage
          └── _sendLoop()
              ├── 队列管理 (Queue<SendingFile>)
              ├── 并发上传 (2 个 Isolate)
              │   └── IsolateHttpUploadAction (common 包)
              └── progressProvider 更新进度
```

### 9.2 接收方流程

```
ReceiveController._prepareUploadHandler
  ├── 创建 ReceiveSessionState
  ├── 弹出 ReceivePage 等待用户确认
  ├── 用户确认 -> 返回 PrepareUploadResponseDto
  └── ReceiveController._uploadHandler
      ├── 校验 sessionId + token
      ├── saveFile() 写入磁盘
      ├── receiveHistoryProvider 记录历史
      └── progressProvider 更新进度
```

---

## 10. 关键依赖说明

| 依赖 | 版本 | 用途 |
|------|------|------|
| `flutter_rust_bridge` | 2.11.1 | Rust/Dart FFI |
| `refena_flutter` | 3.1.0 | 状态管理 |
| `routerino` | 0.8.0 | 路由导航 |
| `rhttp` | 0.13.0 | Rust -backed HTTP 客户端 |
| `dart_mappable` | 4.6.0 | JSON 序列化代码生成 |
| `slang_flutter` | 4.9.0 | 类型安全国际化 |
| `archive` | ^4.0.7 | ZIP 压缩（文件服务器） |
| `mime` | 1.0.6 | MIME 类型识别 |
| `desktop_drop` | 0.5.0 | 桌面端拖拽 |
| `window_manager` | 0.5.1 | 窗口管理 |
| `tray_manager` | 0.2.4 | 系统托盘 |
| `bitsdojo_window` | ^0.1.6 | 自定义窗口标题栏 |
| `gal` | 2.3.0 | 保存到系统相册 |
| `saf_stream` | 0.10.0 | Android SAF 流式读写 |
| `connectivity_plus` | 6.1.0 | 网络连接状态 |
| `network_info_plus` | 6.1.1 | 本机 IP 获取 |
| `shared_preferences` | 2.5.2 | 键值存储 |
| `common` (本地) | - | 共享 DTO 和多线程架构 |

---

## 12. 组件交互总图

```
┌─────────────────────────────────────────────────────────────────────┐
│                          Flutter UI Layer                           │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐  ┌──────────────────┐    │
│  │ReceiveTab│  │ SendTab  │  │ WebTab   │  │   SettingsTab    │    │
│  └────┬─────┘  └────┬─────┘  └────┬─────┘  └────────┬─────────┘    │
│       │             │             │                 │               │
│       ▼             ▼             ▼                 ▼               │
│  ┌─────────────────────────────────────────────────────────────┐   │
│  │                    Refena State Layer                        │   │
│  │  settingsProvider  serverProvider  sendProvider             │   │
│  │  parentIsolateProvider  ...                                │   │
│  └─────────────────────────────────────────────────────────────┘   │
└──────────────────────────────┬──────────────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────────────┐
│                        Network Layer                                │
│  ┌─────────────────────────────────────────────────────────────┐   │
│  │              SimpleServer (HttpServer wrapper)              │   │
│  │  ┌──────────────┐ ┌──────────────┐ ┌──────────────────────┐ │   │
│  │  │ReceiveController│ │SendController │ │ FileServerController │ │   │
│  │  │  /api/v2/*   │ │ / + /api/v2/*│ │      /fs/*           │ │   │
│  │  └──────────────┘ └──────────────┘ └──────────┬───────────┘ │   │
│  └──────────────────────────────────────────────────┼──────────┘   │
│       ▲                    ▲                    ▲                  │
│       │                    │                    │                  │
│  Multicast UDP      WebRTC Signaling       File System             │
│  (common isolate)   (Rust + frb)           (本地磁盘)              │
└────────────────────────────────────────────────────────────────────┘
                               │
                               ▼
┌──────────────────────────────────────────┐
│             Rust Core Layer               │
│  ┌────────┐ ┌──────┐ ┌──────┐ ┌────────┐ │
│  │ crypto │ │ http │ │webrtc│ │ stream │ │
│  └────────┘ └──────┘ └──────┘ └────────┘ │
└──────────────────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────────────┐
│                     Persistence Layer                               │
│              settings.json (便携式 / SharedPreferences)              │
└─────────────────────────────────────────────────────────────────────┘
```
