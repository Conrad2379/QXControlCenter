# QXControlCenter (Dopamine RootHide / iOS 17.0)

在 iOS 控制中心添加一个 **1×4 横向模块**，用于快速控制 **Quantumult X**，无需跳转打开 Quantumult X App：

- **开关**：直接通过系统 `NetworkExtension` 接口启停 Quantumult X VPN 隧道，并实时同步连接状态
- **直连 / 全局 / 规则**：通过注入 Quantumult X `PacketTunnel` 扩展进程，使用 Darwin Notification IPC 实现**后台无感热切换**

## 适用环境

- 设备：iPhone 15 Pro (`arm64e`) 等 arm64 / arm64e 设备
- 系统：iOS 15.0 – 17.0
- 越狱：**Dopamine RootHide**（如 `3.0.13-30`）
- 依赖：`CCSupport` (RootHide 版)、`Quantumult X`（已测试目标版本 1.8.1 App Store 正式版）

## 项目结构

```text
QXControlCenter/
├── Makefile                        # 顶层 Theos 工程配置 (THEOS_PACKAGE_SCHEME=roothide)
├── control                         # Debian 打包元数据
├── QXCCModule/                     # 1×4 控制中心模块 (CCSupport / SpringBoard)
│   ├── QXCCModule.h / .m           # CCUIContentModule 入口
│   ├── QXCCContentViewController.* # 1×4 按钮界面（开关 / 直连 / 全局 / 规则）
│   ├── QXVPNManager.h / .m         # NEConfigurationManager + ne_session VPN 控制与状态同步
│   └── Resources/Info.plist        # CCSModuleSize = 1x4
├── QXTunnelHook/                   # Quantumult X PacketTunnel 扩展 Hook
│   ├── QXTunnelHook.plist          # 进程过滤配置
│   └── Tweak.x                     # 自动学习模式切换指令 & 后台热切换 + 探测日志
└── .github/workflows/build.yml     # GitHub Actions 自动编译 RootHide .deb
```

## 安装与首次使用

1. 前往本仓库 **Actions** 页面下载最新编译产出的 `QXControlCenter-roothide-deb`（或在 **Releases** 中下载 `.deb`）。
2. 在手机上用 **Sileo** / **Zebra** / **Filza** 安装 `.deb` 并注销重启桌面（Respring）。
3. 打开 **设置 → 控制中心**，添加 **Quantumult X** 模块（显示为 1×4 横条）。
4. **首次模式学习（仅需一次）**：
   - 先正常开启一次 Quantumult X，在 Quantumult X 内手动切换一次 **直连 → 全局 → 规则**；
   - `QXTunnelHook` 会自动捕获并记住 Quantumult X 1.8.1 的内部模式切换消息；
   - 之后即可直接在控制中心点击 **开关 / 直连 / 全局 / 规则** 无感切换，无需再打开 App。

> **排错说明**：如果首次学习后点击「直连 / 全局 / 规则」仍未生效，说明 Quantumult X 1.8.1 内部可能使用了非明文/特殊格式的 IPC 协议。`QXTunnelHook` 会把拦截到的原始报文（UTF-8 与 Hex）记录到系统日志（关键字 `[QXCC-Probe]`）及 Tunnel 扩展临时目录的 `qxcc_probe.log` 中，把对应日志发出来即可直接适配硬编码协议。

## 本地编译（可选）

需要安装 `roothide/theos`：

```bash
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```
