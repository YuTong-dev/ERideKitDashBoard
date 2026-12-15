<div align="center">

![ERideDash](docs/assets/hero-banner.png)

# ERideDash

**把 iPhone 变成跨品牌电摩智能座舱与骑行中枢**<br>
底层固件级渲染升级 · 社区主题市场 · 24 插件自由装车 · 控制器校速 · 无感复盘与 7 天报错可查

[![iOS 16+](https://img.shields.io/badge/iOS-16.0%2B-0EA5E9?style=flat-square&logo=apple)](https://github.com/YuTong-dev/ERideKitDashBoard/releases/latest)
[![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F97316?style=flat-square&logo=swift)](Packages/ERideKit/Package.swift)
[![Latest Release](https://img.shields.io/badge/Release-Latest%20IPA-10B981?style=flat-square&logo=github)](https://github.com/YuTong-dev/ERideKitDashBoard/releases/latest)
[![GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-A855F7?style=flat-square)](LICENSE)

[核心亮点](#核心亮点) · [硬件兼容](#硬件兼容) · [安全与 AI 扩展](#安全底线与-ai-扩展) · [下载与安装](#下载与安装) · [开发者入口](#开发者入口) · [致谢与协议](#致谢与开源协议)

</div>

> [!IMPORTANT]
> **实车验证边界**：作者目前仅对 **「九号车机 + 凌博控制器（+ 九号原车大屏投屏）」** 组合的实际可用性负责。其余车机、电控、智能 BMS 与投屏插件均已按统一契约解耦实现，属于社区实验性适配，欢迎实车验证、反馈日志或提交兼容性 PR。

---

## 核心亮点

### 1. 底层固件级渲染与投屏升级 + 社区仪表市场

![底层固件级渲染优化与社区主题市场](docs/assets/rendering-market.png)

- **基于底层硬件规格的渲染与流控升级**：升级 `DashCanvas` + CoreText 原生矢量渲染引擎，按 4.3" / 5" / 6.2" / 7" 原车仪表屏安全区（Keepout）精准避让绘制；通过 P0–P3 矢量图元/字体无损缓存、亚像素对齐及九号 KCP/H.264 拥塞流控（自动丢弃孤立 P 帧、抑制花屏卡顿），实现约 25ms 低延迟无线直投原车大屏（支持极简高亮 / 超跑座舱 / 战机导航等昼夜主题及 OpenCast 浏览器副屏）。
- **社区仪表主题市场，一键热加载**：内置去中心化社区主题市场与加速镜像，支持在线浏览安装、粘贴 GitHub/Gitee 仓库链接或导入本地 `.ndtheme` / `.eridetheme` / `.zip` 主题包，更换仪表风格无需重新编译 App。
- **FluxVM 字节码沙箱隔离**：自研 `FluxBytecodeVM` 编译缓存加速热启，自动校验 Zip-Slip 路径安全、贴图内存上限与单帧绘制指令配额，兼顾扩展性与运行稳定性。

---

### 2. 四维自由装车，支持 8 大电控与 9 大智能 BMS

![四维积木自由装车与跨品牌硬件中枢](docs/assets/modular-4d-hub.png)

- **24 个完全隔离插件，四维自由混搭**：车机遥测（3 款）、外接投屏（3 款）、电机控制器（8 款）与智能 BMS / 电量计（9 款）彻底解耦，车库像搭积木一样自由组合；全原生选项化设置页彻底告别手写 JSON。
- **逐字段多源仲裁与断连兜底（`FieldArbiter`）**：车速、功率、电量 %、母线电压 V 各自独立按优先级择优，主源（如电控）临时断开时毫秒级自动切换备用源兜底，骑行数据不断链。
- **零外设也能直接骑**：内置纯手机模式，不连任何蓝牙外设即可依托 iPhone GPS 与惯导传感器实现实时测速、倾角显示与完整轨迹记录。

---

### 3. 控制器直出 + GPS 转速一次校准，车速准确

![控制器直出与 GPS 转速等效周长校准](docs/assets/speed-calibration.png)

- **直读控制器真速与母线遥测**：直接读取电机原始转速、母线电压/电流、相电流、实时功率与控温电温，告别原厂表显虚标与滞后。
- **唯一等效滚动周长 $C_{\text{eff}}$**：将胎压、轮径差异与控制器极对数统一收敛为单一线性系数 $v = \text{rpm} \times C_{\text{eff}} \times 60 / 1000$，支持 **GPS 多普勒稳态巡航拟合（300m+ 支持锁屏后台采集，自动剔除急加减速与漂移）** 与 **100m 直线滚动积分标定** 双模式，分车独立保存并可导出对账 CSV。

---

### 4. 五态无感自动记录、五维联动复盘与 7 天报错可查

![无感自动记录、五维轨迹复盘与 7 天脱敏诊断日志](docs/assets/ride-replay.png)

- **五态无感自动记录**：内置「待命防误触 → 上电预备 → 自动开跑 → 红灯防断 → 熄火归档」状态机，推车挪车零误触、等红灯不断链，骑完自动校验保存；配合车机上电与 iOS 快捷指令支持无感自动唤起。
- **轨迹与五维曲线同屏联动**：速度着色 GPS 轨迹（支持国内道路纠偏与卫星图）与 **车速 · 功率与动能回收 · 母线电压 · 电量 · 动态电耗（Wh/km）** 五条 1Hz 曲线随底部时间轴滑块实时同步；一键导出逐秒明细 `CSV` 与标准轨迹 `GPX`。
- **报错可查 · 7 天滚动脱敏诊断日志**：运行日志、BLE 握手、断连兜底与异常报错按自然日持久化留档 7 天，App 重启后仍可追溯上次运行记录；全部密钥与隐私字段自动脱敏，支持在「设置 → 脱敏诊断日志」直接查阅、复制或一键导出 `.log` 文件辅助排查。

---

## 硬件兼容

ERideDash 内置 **24 个完全隔离的硬件与主题方言插件**，覆盖 4 大槽位及纯手机模式（全部插件均已升级为原生选项化设置页）：

| 维度 | 作者实车验证 / 通用可用 | 社区实验性解耦适配（欢迎实车验证与 PR） |
| :--- | :--- | :--- |
| **车机遥测 (3)** | **九号 Ninebot**（解锁 / 原厂电量 / 胎压 / 上电唤起） | 小米 M365 · OpenCAN 通用 CAN 网关 |
| **外接投屏 (3)** | **九号原车大屏**（5" / 4.3" / 7"）· **OpenCast 网页副屏** | 极核 ZEEHO PXC（4.3" / 5" / 6.2"） |
| **电机控制器 (8)** | **凌博 FOC**（转速 / 母线 / 相电流 / 温度 / 真速） | 远驱 FarDriver · APT · 好盈 SPD · 雁鑫 · 速牛 · 玉铖 AUSI · 蓝石 BST |
| **智能 BMS (9)** | — | 极空 JK · 蚂蚁 ANT · 达锂 Daly · 嘉佰达 JBD · 天邦达 · 彦阳 · 蓝宝 · 陆行 · 小哈 BLE |
| **零外设 / 主题** | **纯手机模式（GPS + 倾角）** · **Ninebot 社区主题方言** | 持续扩展中（Android 版规划推进中，详见 [路线图](docs/PHASE2_ROADMAP.md)） |

<details>
<summary>展开查看完整 24 个插件模块与能力清单</summary>

| 槽位 | 模块名（`Packages/ERideKit/Sources/`） | 状态 | 核心能力 |
| :--- | :--- | :--- | :--- |
| **车机** | `PluginVehicleNinebot` | ✅ 实车验证 | 车身解锁、原厂电池与 TPMS 胎压、上电唤起、`0x5C` 独立配对会话 |
| | `PluginVehicleM365` | 🧪 实验性 | `55 AA` / `5A A5` 只读车速、电量、温度与里程 |
| | `PluginVehicleOpenCAN` | 🧪 实验性 | 蓝牙/串口 SLCAN & GVRET 通用 CAN 桥接 |
| **投屏** | `PluginDisplayNinebot` | ✅ 实车验证 | 九号 5"/4.3"/7" 大屏低延迟无线投屏（H.264 / KCP / JPEG 与拥塞流控） |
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
- **零云端上传，本地钥匙串保护**：配对密钥、电控密码与高德导航 Key 仅保存在 iOS 系统 Keychain，不上传任何第三方服务器；7 天诊断日志自动对全部密钥脱敏；局域网副屏默认关闭且启用一次性随机 Token 鉴权。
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

本项目采用 **7 模块零厂商微内核 + 24 个隔离插件** 架构（`Packages/ERideKit`，32 library products / 31 test targets、550+ 离线单测与模糊测试，Apple Silicon CI 自动验证）。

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
│   ├── Sources/ERideRendering/ # CoreGraphics 原生矢量渲染引擎、Keepout 校准与无损缓存
│   ├── Sources/ERideThemeEngine/ # FluxBytecodeVM 沙箱热加载主题引擎与社区主题市场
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

# 离线视觉回归自检 & 导出主题预览图
swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --self-test
swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --dump-all /tmp/eride_previews --screen 5inch

# iOS Simulator Debug / Release 编译校验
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
- **Chakra Petch 字体**（SIL OFL 1.1）以及 **OpenNinebot / NinebotKey / Ninebot Debug / ESPHome BMS / Overkill Solar / ScooterHacking** 等开源硬件社区。

整体基于 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 开源（改编自 `GPL-3.0-only` 上游组件的文件仍受 GNU GPL v3.0 约束），详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
