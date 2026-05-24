# LocalSend 应用架构

## 思维导图（Mermaid）

```mermaid
mindmap
  root((LocalSend))
    项目概述
      跨平台文件传输
      Flutter+Rust 混合
      局域网 HTTP/HTTPS
      DUFS 文件服务器
    技术栈
      Flutter 3.25+
      Refena 状态管理
      flutter_rust_bridge 2.11.1
      build_runner
        dart_mappable
        slang
        freezed
    生命周期
      preInit
        RustLib.init
        Rhttp.init
        PersistenceService
        i18n / Tray / Window
        单实例检测
      runApp
        LocalSendApp
        HomePage
          postInit
            HTTP Server
            多播监听
            WebRTC 信令
      Watchers
        TrayWatcher
        WindowWatcher
        LifeCycleWatcher
          resumed: 刷新 IP
          detached: 释放 Isolate
        ShortcutWatcher
    状态管理 Refena
      settingsProvider
      serverProvider
      sendProvider
      nearbyDevicesProvider
      localIpProvider
      securityProvider
      parentIsolateProvider
      progressProvider
      signalingProvider
    网络层
      SimpleServer
        精确路由
        前缀路由
        GET/POST/PUT/PATCH/DELETE/HEAD
      ReceiveController
        info
        register
        prepare-upload
        upload
        cancel
      SendController
        index
        prepare-download
        download
      FileServerController
        浏览/下载 (支持 Range)
        上传 (multipart/PUT/PATCH 断点续传)
        新建/移动/删除
        搜索/ZIP 选择下载/编辑
        CORS/Auth
        中文路径解码
      设备发现
        UDP 多播
        HTTP 子网扫描
        WebRTC 信令
    UI 架构
      HomePage
        PageView
        NavigationRail
        DropTarget
      ReceiveTab
      SendTab
      WebTab
        网络参数
        DUFS 配置
      SettingsTab
    Rust 集成
      crypto TLS
      http 客户端
      webrtc 信令传输
      stream 字节流
    持久化
      SharedPreferencesPortable
      settings.json (便携)
      迁移版本号
    文件传输
      发送方
        选择文件
        prepare-upload
        2 Isolate 并发上传
      接收方
        prepare 弹出确认
        upload saveFile
        历史记录
```

---

## 1. 项目概述
- 开源跨平台文件传输工具
- Flutter 3.25+ + Rust 混合架构
- 局域网 HTTP/HTTPS 点对点传输
- 集成类 DUFS 文件服务器

## 2. 技术栈
- **前端**: Flutter 3.25+
- **状态管理**: Refena (Redux-inspired)
- **跨语言桥接**: flutter_rust_bridge 2.11.1
- **后端**: Dart HttpServer + Rust Core
- **持久化**: SharedPreferences (便携式 JSON)
- **代码生成**: build_runner + dart_mappable + slang + freezed

## 3. 目录结构
- **lib/config/**: 初始化、主题、Refena 配置
- **lib/gen/**: 生成的翻译和资源代码
- **lib/model/**: 数据模型 (persistence, state, cross_file)
- **lib/pages/**: UI 页面 (tabs, dialogs, progress)
- **lib/provider/**: Refena 状态管理
  - **network/**: 服务器、发现、WebRTC
  - **selection/**: 文件选择
- **lib/rust/**: flutter_rust_bridge 生成代码
- **lib/util/**: 工具类 + SimpleServer
- **lib/widget/**: 可复用组件
- **common/**: 共享包 (DTO + 多线程)

## 4. 应用生命周期
- main(args)
  - preInit()
    - 初始化 Flutter Binding
    - RustLib.init()
    - Rhttp.init()
    - PersistenceService (加载 settings.json)
    - i18n / Tray / WindowManager
    - 单实例检测 (HTTP ping 127.0.0.1)
    - RefenaContainer + IsolateSetupAction
  - runApp(RefenaScope)
    - LocalSendApp
      - HomePage
        - postInit()
          - 启动 HTTP Server
          - 启动多播发现监听
          - WebRTC 信令连接
- **Watchers**
  - TrayWatcher (托盘菜单/最小化)
  - WindowWatcher (窗口状态)
  - LifeCycleWatcher
    - resumed: InitLocalIpAction
    - detached: IsolateDisposeAction
  - ShortcutWatcher (快捷键)

## 5. 状态管理 (Refena)
- **settingsProvider**: 用户设置 (别名、端口、主题、DUFS)
- **serverProvider**: HTTP 服务器状态
- **sendProvider**: 发送会话管理
- **nearbyDevicesProvider**: 附近设备发现
- **localIpProvider**: 本机 IP 管理
- **securityProvider**: TLS 证书/密钥
- **parentIsolateProvider**: 多线程控制器
- **progressProvider**: 文件传输进度
- **signalingProvider**: WebRTC 信令连接
- **状态同步**: settings/server 变更 -> IsolateSyncAction -> 子 Isolate

## 6. 网络层
- **SimpleServer** (轻量级 HTTP 路由)
  - 精确路由匹配 (Route(method, path))
  - 前缀路由匹配 (addPrefixRoute)
  - GET / POST / PUT / PATCH / DELETE / HEAD
  - 扩展: respondJson, respondAsset, ip, deviceInfo
- **ReceiveController** (/api/localsend/v2/*)
  - info / register / prepare-upload / upload / cancel / show
  - 接收流程: prepare -> 用户确认 -> upload -> saveFile
- **SendController** (Web 分享)
  - / (index.html) / main.js / i18n.json
  - prepare-download / download
- **FileServerController** (/fs/*) [DUFS 集成]
  - 目录浏览 (HTML，含复选框 ZIP 选择下载)
  - 文件上传 (POST multipart / PUT / PATCH 续传)
  - 新建文件夹 / 移动 / 删除
  - 搜索 / ZIP 下载 / 文本编辑
  - Range 下载 (206 / Content-Range)
  - CORS / Basic Auth / 目录遍历防护
  - 中文路径 Uri.decodeComponent
- **设备发现**
  - UDP 多播 (224.0.0.167)
  - HTTP 子网扫描
  - WebRTC 公网信令 (wss://public.localsend.org)
- **WebRTC**
  - signalingProvider 连接信令服务器
  - Rust connect() / acceptOffer()
  - 数据通道文件传输

## 7. UI 架构
- **HomePage**
  - PageView (4 个 Tab)
  - 桌面端: NavigationRail
  - 移动端: NavigationBar
  - 拖拽: DropTarget (desktop_drop)
- **ReceiveTab**: 别名、IP、快速保存、服务器状态
- **SendTab**: 文件选择、设备列表、扫描、发送模式
- **WebTab**: 网络参数 + 文件服务器配置
- **SettingsTab**: 主题、语言、接收目录、动画
- **导航**: routerino (context.push)

## 8. Rust 集成
- **flutter_rust_bridge 生成层**
  - frb_generated.dart
  - api/webrtc.dart
  - api/http.dart
  - api/crypto.dart
- **Rust 模块** (rust/src/api/)
  - crypto: TLS 密钥对生成
  - http: RsHttpClient (prepare_upload, upload, cancel)
  - webrtc: 信令连接、SDP 协商、文件收发
  - logging: 调试日志桥接
  - stream: Dart-to-Rust 字节流
- **核心逻辑**: ../../core crate (Rust FFI 封装层)

## 9. 数据持久化
- **Windows 默认**: SharedPreferencesPortable
  - exe 同级目录 / settings.json
- **旧版兼容**: %APPDATA%/LocalSend/settings.json
- **移动平台**: 系统 SharedPreferences
- **存储内容**: 设置、TLS 证书、接收历史、收藏设备、窗口尺寸
- **迁移系统**: ls_version + _runMigrations()

## 10. 文件传输流程
- **发送方**
  - 选择文件 -> selectedSendingFilesProvider
  - startSession() -> HTTP POST /prepare-upload
  - 获取 sessionId + tokens -> 打开 ProgressPage
  - _sendLoop() -> 队列管理 + 2 Isolate 并发上传
  - progressProvider 更新进度
- **接收方**
  - _prepareUploadHandler -> 创建 ReceiveSessionState
  - 弹出 ReceivePage 等待用户确认
  - _uploadHandler -> 校验 token -> saveFile()
  - receiveHistoryProvider 记录历史

## 11. 关键依赖
- flutter_rust_bridge: Rust/Dart FFI
- refena_flutter: 状态管理
- routerino: 路由导航
- rhttp: Rust-backed HTTP 客户端
- dart_mappable: JSON 序列化
- slang_flutter: 国际化
- archive: ZIP 压缩
- mime: MIME 类型
- desktop_drop: 桌面拖拽
- window_manager + tray_manager: 窗口和托盘
- connectivity_plus + network_info_plus: 网络信息
- common (本地): 共享 DTO + 多线程
