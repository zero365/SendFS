# SendFS

> **跨端文件传输 + HTTP 文件服务器，开箱即用。**
> 局域网点对点发送（来自 LocalSend）与浏览器可访问的文件服务（来自 dufs）合二为一。

[English](README.en.md) | 中文

---

## 项目背景

**SendFS** 是一个基于以下两个开源项目、**借助 AI 协作合成**的桌面应用：

- **[LocalSend](https://github.com/localsend/localsend)** — Flutter 跨端 P2P 文件传输应用，加密、不依赖云、零账号
- **[dufs](https://github.com/sigoden/dufs)** — Rust 编写的多功能 HTTP 文件服务器（浏览、上传、下载、断点续传、Range、搜索…）

LocalSend 解决了**设备到设备**的私密传输；dufs 解决了**通过浏览器访问文件**的零安装场景。SendFS 把两者整合到同一个 Windows 桌面应用里，**用 AI 辅助编程**完成了 dufs 协议在 Dart 端的复刻、UI 整合、品牌与图标重设计、以及让浏览器端能反向触发 P2P 发送等跨域功能。

整个项目**没有使用 git 管理**，所有变更直接落到代码里，由 AI 协作的会话日志承担"提交历史"的角色。

---

## 这是什么

一句话：**装在 Windows 上的一个 SendFS，让你既能像 AirDrop 那样把文件丢给手机，又能让任何浏览器打开网址直接拿走/上传文件，两条通道共用同一个根目录。**

## 主要功能

### 1. P2P 局域网传输（沿用 LocalSend 协议）
- 同网段 mDNS / UDP 多播自动发现附近设备
- TLS 自签证书加密，文件不经任何服务器
- 支持发送：文件、文件夹、文本、链接、APK、剪贴板
- 接收时可选 PIN 验证、自动接受、保存到指定目录
- 兼容所有官方 LocalSend 客户端（Android / iOS / macOS / Linux / Web）

### 2. HTTP 文件服务器（参考 dufs 重写为 Dart）
挂载在 `/fs/*`，浏览器访问 `https://<本机IP>:53317/fs/` 即可使用：
- **目录浏览**：树形面包屑导航、文件大小、修改时间
- **上传**：拖拽上传、多文件、`PUT` / `PATCH` 断点续传
- **下载**：流式响应、HTTP Range（`bytes=A-B`、`A-`、`-N`）、416 越界处理
- **多选打包**：勾选多个文件按一次按钮，服务器流式打包 ZIP 下载
- **预览**：图片 / 视频 / 音频 / PDF / Markdown / 纯文本内联预览
- **编辑**：内置文本编辑器，支持常见代码文件类型的浏览器端修改
- **管理**：新建文件 / 文件夹、Markdown 模板、移动 / 重命名、删除
- **搜索**：服务器端递归搜索结果以列表形式展示
- **CORS / Basic Auth**：可选开启
- **双语 + 主题**：中文 / 英文界面、自动跟随系统的浅 / 深色，可手动一键切换

### 3. 浏览器反向发送（融合特性，原版没有）
**通过 dufs Web 页面，把服务器上的文件直接发送到附近的另一台 LocalSend / SendFS 设备。**
- 勾选文件 → 点"发送到设备"图标 → 弹窗列出附近设备 → 选择目标
- 文件流由**服务端**作为发起方走 P2P 协议，浏览器不上传流量
- 实时进度条 + 文件级进度，状态包括：等待对方接受 / 传输中 / 已完成 / 已拒绝 / 已取消等
- 浏览器端使用 fetch 轮询服务端的 `/fs/?action=progress&sessionId=...` 拿进度

这是 SendFS 区别于"LocalSend 加 dufs 两个工具并存"的核心价值。

### 4. 统一的根目录设置
- 接收来的文件 与 文件服务器对外提供的目录 共用同一个根（默认是系统**下载**目录）
- 「目录设置」Tab 一键修改、一键恢复默认；以青绿圆形按钮辐射图标作为品牌视觉

### 5. 其它桌面特性
- 系统托盘最小化、随 Windows 启动、Windows 资源管理器"发送到"上下文菜单
- 窗口位置自动记忆
- 自动化测试：`app/test/integration/file_server/` 覆盖文件服务器关键行为契约

---

## 技术栈

| 层 | 技术 |
|---|---|
| UI | Flutter 3.25 桌面，Material 3 |
| 状态 | [Refena](https://pub.dev/packages/refena_flutter)（NotifierProvider / ReduxProvider / ViewProvider） |
| HTTP 服务器 | 自研 `SimpleServer`（精简版 `shelf`，支持精确 + 前缀路由） |
| HTTP 客户端 | `rhttp`（Rust 后端）+ 项目内 Rust `RsHttpClient` |
| 协议加密 | 自签 TLS，HTTPS 默认开启 |
| Rust 桥 | `flutter_rust_bridge` 2.11.1 |
| 序列化 | `dart_mappable` |
| i18n | `slang_flutter`（中 / 英为主） |
| 持久化 | Windows 上 portable `settings.json`（exe 旁边） |

详细架构见 `app/docs/architecture.md`。

---

## 截图（提示）

> 把截图放到 `docs/screenshots/` 后，把下面的占位换成实际路径即可。

| | |
|---|---|
| 接收页（4 向辐射图标） | _docs/screenshots/receive.png_ |
| 发送页 | _docs/screenshots/send.png_ |
| 文件服务器 web | _docs/screenshots/web.png_ |
| 发送进度对话框 | _docs/screenshots/send-progress.png_ |

---

## 快速开始

### 运行需求
- Windows 10/11 (x64)
- 用于开发：Flutter 3.25+、Rust 工具链（用于编译 `core/` 桥接 crate）

### 从源码运行
```bash
cd app
flutter pub get
flutter run -d windows
```

首次运行会触发 `flutter_rust_bridge` 代码生成、加载本地证书、生成默认 alias。

### 打包发布
```bash
cd app
flutter build windows --release
```
产物在 `app/build/windows/x64/runner/Release/`。

### 默认端口
- **53317** —— LocalSend 主端口（P2P 协议 + 文件服务器 + Web 共享）
- 启用文件服务器后访问：`https://<本机IP>:53317/fs/`（自签证书，浏览器需放行一次）

---

## 项目结构

```
sendfs/
├── localsend/                  # 主项目（fork 自 LocalSend 1.17.0）
│   ├── app/                    # Flutter 桌面应用
│   │   ├── lib/
│   │   │   ├── pages/          # UI 页面（tabs/, send_page, progress_page...）
│   │   │   ├── provider/       # Refena 状态层
│   │   │   │   └── network/server/controller/
│   │   │   │       ├── receive_controller.dart      # LocalSend 接收
│   │   │   │       ├── send_controller.dart         # LocalSend 发送
│   │   │   │       └── file_server_controller.dart  # dufs 文件服务器（核心）
│   │   │   ├── model/          # DTO / 状态模型
│   │   │   └── widget/
│   │   ├── windows/runner/     # Windows 原生窗口
│   │   ├── assets/img/         # 新设计的 SendFS 图标
│   │   ├── docs/architecture.md
│   │   └── tools/gen_icon.py   # 程序化生成图标的脚本
│   ├── common/                 # Dart 共享 DTO 和 isolate 原语
│   ├── core/                   # Rust：加密 / WebRTC / HTTP 客户端
│   └── server/                 # Rust：独立 HTTP 服务器（不绑定 Flutter）
├── dufs/                       # 只读的 dufs 上游参考（原项目）
└── README.md                   # 本文件
```

---

## 与原项目的关系与差异

### 来自 LocalSend
- P2P 传输协议、设备发现、Rust 桥、加密、UI 基础框架
- **完全兼容**官方 LocalSend 协议 v2

### 来自 dufs
- 路由风格（`?action=mkdir`、`?action=move`、`?action=zip`）
- 上传 / 下载 / 范围请求 / 断点续传 / 搜索 / Basic Auth 的语义
- **重新用 Dart 实现**（不是嵌入 dufs 二进制），保证 Flutter 单一进程模型，同时复用 LocalSend 的端口、TLS 证书与 isolate

### AI 协作完成的部分（SendFS 独有）
- 整套 dufs 协议端口移植到 Dart（`file_server_controller.dart`）
- 浏览器端 HTML + CSS + JS（目录浏览、上传、预览、编辑、ZIP、搜索）
- **浏览器反向触发 P2P 发送**（含轮询进度）
- UI 重塑：4-Tab 重排（接收 / 发送 / Web / 文件服务器 / 目录设置 / 设置）
- 品牌重设计：从 LocalSend 改名 SendFS，圆形 4 向辐射的新图标（用 Pillow 程序化生成）
- 接收目录与文件服务器根目录的合并

### **保留不动的部分**（避免破坏已部署 / 系统集成）
- TLS 证书 CN（仍为 `LocalSend User`，否则旧客户端会拒）
- Windows 注册表自启动键名 `LocalSend`
- 注册表的资源管理器右键菜单 file 名 `LocalSend`
- Dart 包名 `localsend_app`（重命名是大重构）
- 协议常量、API 端点路径 `/api/localsend/v2/...`

---

## 安全说明

- 默认 **HTTPS + 自签证书**，浏览器首次访问需要确认信任
- **文件服务器关闭时（`dufsEnabled = false`），`/fs/*` 完全不接受请求**
- Basic Auth 可选开启
- 浏览器反向发送：服务端调用 LocalSend 协议，**目标设备需要确认接受**（若设了 PIN，PIN 弹窗出现在 SendFS 桌面端，由本机操作员输入；浏览器端会提示用户）
- 不收集任何遥测数据；无外部网络请求（除非用户主动连接 signaling 服务做跨网段发现）

---

## 致谢

- **[LocalSend](https://github.com/localsend/localsend)** by Tien Do Nam ([Apache-2.0](LICENSE))
- **[dufs](https://github.com/sigoden/dufs)** by sigoden ([MIT / Apache-2.0](https://github.com/sigoden/dufs/blob/main/LICENSE-APACHE))
- AI 协作伙伴（Claude）在 dufs 协议移植、UI 重构、品牌设计、进度上报机制上贡献了大量代码与设计建议

---

## 许可证

继承自 LocalSend 上游：**Apache License 2.0**。
参考的 dufs 实现独立 MIT/Apache-2.0 双许可。
本仓库整体作品延续 Apache-2.0。详见 `LICENSE`。
