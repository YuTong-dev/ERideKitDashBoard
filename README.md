<div align="center">

![ERideDash](docs/assets/hero-banner.png)

# ERideDash

**把 iPhone 变成跨品牌电摩智能座舱**<br>
原生矢量仪表 · 低延迟无线投屏 · 控制器真速遥测 · 无感自动复盘

[![iOS 16+](https://img.shields.io/badge/iOS-16.0%2B-0EA5E9?style=flat-square&logo=apple)](https://github.com/YuTong-dev/ERideKitDashBoard/releases/latest)
[![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F97316?style=flat-square&logo=swift)](Packages/ERideKit/Package.swift)
[![Latest Release](https://img.shields.io/badge/Release-Latest%20IPA-10B981?style=flat-square&logo=github)](https://github.com/YuTong-dev/ERideKitDashBoard/releases/latest)
[![GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-A855F7?style=flat-square)](LICENSE)

[核心亮点](#核心亮点) · [硬件兼容](#硬件兼容) · [下载与安装](#下载与安装) · [安全与扩展](#安全底线与-ai-扩展) · [开发者入口](#开发者入口) · [致谢与协议](#致谢与开源协议)

</div>

> [!IMPORTANT]
> **实车验证边界**：作者目前仅对 **「九号车机 + 凌博控制器（+ 九号原车大屏投屏）」** 组合的实际可用性负责。其余车机、电控、智能 BMS 与投屏插件均已按统一契约解耦实现，属于社区实验性适配，欢迎实车验证、反馈日志或提交兼容性 PR。

---

## 核心亮点

### 1. 原生矢量仪表，无线直投原车大屏

![11 套原生矢量仪表与多屏投屏](docs/assets/themes-casting.png)

- **11 套原生仪表，昼夜通吃**：涵盖机械指针（超跑座舱）、科幻导航（战机导航 / 极光机甲 / 超维引擎）、赛道竞技（锋线竞速 / 赛道遥测 / 动能竞速）与白底黑字的烈日模式（极简高亮 / 纯净大字），实时叠加导航引导、雨天预警与增压动效。
- **社区主题一键热加载**：支持从在线主题市场、Git 仓库或离线包直接安装第三方仪表主题，换风格无需重新编译 App。
- **手机放兜里，多屏低延迟直投**：上电自动唤起并投屏至九号 5"/4.3"/7" 原车大屏或极核 PXC；也可开启 **OpenCast**，让闲置旧手机、平板或安卓车机打开浏览器即变高清副屏。

---

### 2. 四维自由装车，直读真速与真电量

![四维积木自由装车与跨品牌硬件中枢](docs/assets/modular-4d-hub.png)

- **车机 / 投屏 / 电控 / BMS 彻底解耦**：在车库像搭积木一样自由组合硬件，全原生选项化设置页告别手写 JSON；主数据源断开时毫秒级切换备用源兜底，不断链。
- **控制器直出 + GPS 一次校真速**：直接读取电机原始转速、母线电压/电流、实时功率与控温电温；通过 GPS 稳态骑行拟合（或 100m 直线标定）锁定等效周长，告别原厂表显虚标。
- **零外设也能直接骑**：内置纯手机模式，不连任何蓝牙外设即可依托 iPhone GPS 与惯导传感器实现实时测速、倾角显示与完整轨迹记录。

---

### 3. 上电即记、骑完即走，五维联动复盘

![无感自动记录与五维轨迹复盘](docs/assets/ride-replay.png)

- **五态无感自动记录**：推车挪车零误触、等红灯短暂驻车不断链，熄火后自动校验落盘，彻底告别「忘了点开始/结束」。
- **轨迹与五维曲线同屏联动**：速度着色 GPS 轨迹（支持国内道路纠偏与卫星图）同步驱动 **车速 · 功率与动能回收 · 母线电压 · 电量 · 动态电耗** 五条 1Hz 逐秒曲线，拖动时间轴即刻定位任意瞬间。
- **开放数据，一键导出**：支持导出逐秒明细 `CSV`、标准轨迹 `GPX` 以及 7 天本地自动脱敏诊断日志。

---

## 硬件兼容

ERideDash 内置 **24 个完全隔离的硬件与主题方言插件**，覆盖 4 大槽位及纯手机模式：

| 维度 | 作者实车验证 / 通用可用 | 社区实验性解耦适配（欢迎实车验证与 PR） |
| :--- | :--- | :--- |
| **车机遥测 (3)** | **九号 Ninebot**（解锁 / 原厂电量 / 胎压 / 上电唤起） | 小米 M365 · OpenCAN 通用 CAN 网关 |
| **外接投屏 (3)** | **九号原车大屏**（5" / 4.3" / 7"）· **OpenCast 网页副屏** | 极核 ZEEHO PXC（4.3" / 5" / 6.2"） |
| **电机控制器 (8)** | **凌博 FOC**（转速 / 母线 / 相电流 / 温度 / 真速） | 远驱 FarDriver · APT · 好盈 SPD · 雁鑫 · 速牛 · 玉铖 AUSI · 蓝石 BST |
| **智能 BMS (9)** | — | 极空 JK · 蚂蚁 ANT · 达锂 Daly · 嘉佰达 JBD · 天邦达 · 彦阳 · 蓝宝 · 陆行 · 小哈 BLE |
| **零外设 / 主题** | **纯手机模式（GPS + 倾角）** · **Ninebot 社区主题方言** | 持续扩展中，详见 [路线图](docs/PHASE2_ROADMAP.md) |

<details>
<summary>展开查看完整 24 个插件模块与能力清单</summary>

| 槽位 | 模块名（`Packages/ERideKit/Sources/`） | 状态 | 核心能力 |
| :--- | :--- | :--- | :--- |
| **车机** | `PluginVehicleNinebot` | ✅ 实车验证 | 车身解锁、原厂电池与 TPMS 胎压、上电唤起、`0x5C` 独立配对会话 |
| | `PluginVehicleM365` | 🧪 实验性 | `55 AA` / `5A A5` 只读车速、电量、温度与里程 |
| | `PluginVehicleOpenCAN` | 🧪 实验性 | 蓝牙/串口 SLCAN & GVRET 通用 CAN 桥接 |
| **投屏** | `PluginDisplayNinebot` | ✅ 实车验证 | 九号 5"/4.3"/7" 大屏低延迟无线投屏（H.264 / KCP / JPEG） |
| | `PluginDisplayOpenCast` | ✅ 通用可用 | 局域网 WebSocket / MJPEG 通用网页副屏 |
| | `PluginDisplayZeeho` | 🧪 实验性 | 极核 PXC UDP 发现 + 反向 TCP 按需拉流 |
| **电控** | `PluginControllerLingbo` | ✅ 实车验证 | 实时转速/真速、母线与相电流、功率、控温/电温、挡位与双通道回退 |
| | `PluginControllerFarDriver` | 🧪 实验性 | 远驱 `0xAA` / Legacy 协议、中置 RPM 与参数同步 |
| | `PluginControllerAPT` / `SPD` / `Yanxin` / `Suniu` / `AUSI` / `BST` | 🧪 实验性 | 6 大主流电控只读遥测与防误连过滤 |
| **BMS** | `PluginBatteryJKBMS` / `ANTBMS` / `DalyBMS` / `JBDBMS` | 🧪 实验性 | SOC、总压/电流、温度、单体压差与保护状态摘要 |
| | `PluginBatteryTianPowerBMS` / `YanyangBMS` / `LanbaoBMS` / `LuxingBMS` / `XiaohaBLE` | 🧪 实验性 | 保护板 / 电量计只读遥测与小哈纯广播零连接解析 |
| **方言** | `PluginThemeMarketNinebot` | ✅ 可用 | 社区在线主题市场源与脚本别名适配 |

</details>

---

## 安全底线与 AI 扩展

- **默认严格只读，配对写入物理隔离**：电控、智能 BMS 与车机日常遥测全程运行在只读模式，拦截一切改参、限速、MOS 开关或锁车指令；九号车机的 `0x5C` 配对写入被物理隔离在独立的显式配对会话中，日常遥测链路绝不混入配对写操作。
- **零云端上传，本地钥匙串保护**：配对密钥、电控密码与高德导航 Key 仅保存在 iOS 系统 Keychain，不上传任何第三方服务器；导出诊断日志时自动对全部密钥脱敏；局域网副屏默认关闭且启用一次性随机 Token 鉴权。
- **用 AI 定制适配你的硬件**：微内核与 24 个硬件插件完全隔离、互不依赖，仓库内置完整的 AI Coding Agent 工程规范（[AGENTS.md](AGENTS.md) · [插件开发指南](docs/PLUGIN_DEVELOPMENT_GUIDE.md)）。即使不熟悉 Swift，也可以带着公开协议文档让 Cursor / Claude Code / Codex 按规范为你适配新控制器或 BMS，并通过本地自动化校验门禁。

---

## 下载与安装

### 方式一：直接安装未签名 IPA（推荐）

前往 **[GitHub Releases](https://github.com/YuTong-dev/ERideKitDashBoard/releases/latest)** 下载最新未签名 `.ipa`（要求 **iOS 16.0+**）：

- **巨魔商店（TrollStore）**：直接导入 `.ipa` 永久安装。
- **普通未越狱 iPhone**：使用 **AltStore**、**SideStore**、**Sideloadly** 或 **爱思助手**，以免费个人 Apple ID 自签名安装。

### 方式二：Xcode 源码编译

```bash
git clone https://github.com/YuTong-dev/ERideKitDashBoard.git
cd ERideKitDashBoard
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

在 `Config/Local.xcconfig` 中填入你的个人 Team ID 与 Bundle ID（文件已加入 `.gitignore`，不会提交个人签名信息）：

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.eridedash
```

随后 `open ERideKitDashBoard.xcodeproj`，连接 iPhone 编译运行即可。

---

## 开发者入口

本项目采用 **7 模块零厂商微内核 + 24 个隔离插件** 架构（`Packages/ERideKit`，31 个离线测试目标、550+ 单测与模糊测试，Apple Silicon CI 自动验证）。

- **协作与提交规范**：[AGENTS.md](AGENTS.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [插件开发指南](docs/PLUGIN_DEVELOPMENT_GUIDE.md) · [MR 准入标准](docs/MR_STANDARDS.md) · [MR 模板](docs/MR_TEMPLATE.md)

<details>
<summary>展开查看工程结构与本地校验命令</summary>

```text
ERideKitDashBoard/
├── App/                        # 极薄 iOS SwiftUI 宿主壳（5-Tab 页面 / 全屏仪表 / 选项化插件设置页）
├── Packages/ERideKit/          # 本地 SwiftPM 微内核与插件层（32 products / 31 test targets）
│   ├── Sources/ERideDomain/    # 纯 Foundation 领域契约、4D 端口与只读守卫
│   ├── Sources/ERideRadio/     # 唯一 CBCentralManager、设备租约隔离与多通道 GATT
│   ├── Sources/ERideCore/      # TelemetryHub、多源仲裁、校速、五态自动骑行与 7 天日志
│   ├── Sources/ERideRendering/ # CoreGraphics 原生矢量渲染引擎与 11 款内置主题
│   ├── Sources/ERideThemeEngine/ # 字节码沙箱热加载主题引擎与在线商店
│   ├── Sources/ERideNavigation/ # 墨卡托暗黑底图与可选高德骑行导航
│   ├── Sources/ERidePreviewServer/ # Token 鉴权本地预览服务
│   ├── Sources/CKCP/           # kcp C 核心库（MIT）
│   └── Sources/Plugin*/        # 24 个完全隔离的硬件与主题方言插件
├── Tools/                      # arch_guard.py（7 条静态红线）、generate_project.py、ERidePreviewCLI/
└── Tests/ERideKitE2ETests/     # 端到端集成验证脚本（run_e2e.py）
```

```bash
# 静态架构红线 + Xcode 工程同步 + 基础设施门禁
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check
python3 Tests/ERideKitE2ETests/run_e2e.py --mode infra

# 全量 31 个 SwiftPM 离线测试套件（macOS）
swift test --package-path Packages/ERideKit

# 离线视觉回归自检 & 导出全部 11 套主题预览图
swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --self-test
swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --dump-all /tmp/eride_previews --screen 5inch

# iOS Simulator Debug / Release 零警告编译
xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project ERideKitDashBoard.xcodeproj -scheme ERideKitDashBoard -configuration Release -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

</details>

---

## 致谢与开源协议

本项目站在开源社区的肩膀上构建，完整第三方许可与修改归属记录见 [NOTICE](NOTICE)：

- **[zyfzsi/NinebotDash](https://github.com/zyfzsi/NinebotDash)** — 核心仪表盘视觉风格、Flux 主题引擎思想、暗黑地图瓦片与部分电控/BMS 协议帧格式的重要上游来源。
- **[xmz28/CarWithin](https://github.com/xmz28/CarWithin)** & **[xmz28/ninebot_pro](https://github.com/xmz28/ninebot_pro)** — `PluginDisplayNinebot` 部分投屏封包与编码协议上游参考。
- **[skywind3000/kcp](https://github.com/skywind3000/kcp)** — 高可靠低延迟 ARQ 协议核心库（MIT License，独立封装于 `CKCP`）。
- **Chakra Petch 字体**（SIL OFL 1.1）以及 **OpenNinebot / NinebotKey / ESPHome BMS / Overkill Solar / ScooterHacking** 等开源硬件社区。

整体基于 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 开源（改编自 `GPL-3.0-only` 上游组件的文件仍受 GNU GPL v3.0 约束），详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
