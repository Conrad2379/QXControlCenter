# QXControlCenter

适用于 **iOS 15 – 17（Dopamine RootHide / arm64e）** 的 **Quantumult X** 控制中心 **1×4 横向模块**，无需跳转打开 Quantumult X App，即可在控制中心一键完成 **开关 VPN** 与 **直连 / 全局 / 规则** 无感热切换，并与 Quantumult X 主界面右下角状态实时同步。

## 功能特性

- **1×4 控制中心模块（CCSupport）**：横向排列 **开关 / 直连 / 全局 / 规则** 4 个按钮，锁屏可用，点击不展开卡片
- **免跳转启停 VPN**：通过带私有权限签名的轻量工具 `qxctl` + Tunnel 启动参数注入，即使重启后从未打开过 App 也可直接开关 Quantumult X
- **毫秒级热切换模式 + UI 同步**：直接调用 Quantumult X Tunnel 内部 `QTXFilterManager` / `QTXRewriteManager` 接口，并同步更新 App Group (`group.com.crossutility.quantumult-x`) 中的 `kQTXOutboundMode`
- **与 Quantumult X 同款配色**：
  - **开关**：苹果蓝渐变（`#0A84FF` → `#0066E6`）
  - **直连**：金黄色渐变（`#FFC400` → `#EB9400`）
  - **全局**：蓝绿色渐变（`#26D0E8` → `#0093D1`）
  - **规则**：红 + 橙黄 + 青蓝三色炫彩渐变（`#F52241` → `#FFB200` → `#18C4EB`）

## 适用环境

- **设备**：iPhone 15 Pro (`arm64e`) 等 arm64 / arm64e 设备
- **系统**：iOS 15.0 – 17.0
- **越狱**：Dopamine RootHide（已在 `3.0.13-30` / iOS 17.0 实测通过）
- **依赖**：`CCSupport` (RootHide 版)、`Quantumult X`（已在 App Store `1.8.1` 实测通过）

## 安装方式

1. 前往本仓库 [Releases](https://github.com/Conrad2379/QXControlCenter/releases)（或 [Actions](https://github.com/Conrad2379/QXControlCenter/actions)）下载最新的 RootHide `.deb` 包。
2. 在手机上使用 **Sileo** / **Zebra** / **Filza** 安装 `.deb` 并 **Respring（注销重启桌面）**。
3. 打开 **设置 → 控制中心 → 更多控制**，添加 **`QX 控制面板`** 即可使用。

## 架构说明

```text
QXControlCenter/
├── Makefile                        # 顶层 Theos 工程 (THEOS_PACKAGE_SCHEME=roothide)
├── control                         # Debian 打包元数据
├── QXCCModule/                     # 1×4 控制中心模块 (CCSupport / SpringBoard)
│   ├── QXCCModule.h / .m           # CCUIContentModule 入口
│   ├── QXCCContentViewController.* # 1×4 渐变按钮 UI 与交互
│   ├── QXVPNManager.h / .m         # 调用 qxctl 与 Darwin Notification 状态同步
│   └── Resources/Info.plist        # CCSModuleSize = 1x4
├── QXTunnelHook/                   # Quantumult X Tunnel 扩展 Hook
│   ├── QXTunnelHook.plist          # 仅注入 com.crossutility.quantumult-x(.quantumult-x-tunnel)
│   └── Tweak.x                     # 补全启动参数、热切换分流/重写引擎、同步 kQTXOutboundMode
├── qxctl/                          # NetworkExtension 特权辅助 CLI (/usr/bin/qxctl)
│   ├── entitlements.plist          # NEConfigurationManager / nesessionmanager 私有权限
│   └── main.m                      # 启停 Quantumult X VPN 隧道与状态查询
└── .github/workflows/build.yml     # GitHub Actions 自动编译 RootHide .deb 与 Release 发布
```

## 本地编译

需安装 [roothide/theos](https://github.com/roothide/theos)：

```bash
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```

## 开源协议

基于 [MIT License](LICENSE) 开源。
