import ERideDomain
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import PluginBatteryJBDBMS
import PluginBatteryJKBMS
import PluginBatteryLanbaoBMS
import PluginBatteryLuxingBMS
import PluginBatteryTianPowerBMS
import PluginBatteryXiaohaBLE
import PluginBatteryYanyangBMS
import SwiftUI

// MARK: - App 层配置能力协议（不改动任何插件源码）

/// 全部智能 BMS 插件共有的「自动连接」开关。
protocol BMSAutoConnectConfigurable {
    var autoConnect: Bool { get set }
}

/// 具备轮询与电流方向设置的 BMS 插件（除广播式小哈电池外的全部插件）。
protocol BMSPollingConfigurable: BMSAutoConnectConfigurable {
    var pollIntervalMs: Int { get set }
    var invertCurrentPolarity: Bool { get set }
    var whitelistedNameKeywords: [String] { get set }
}

extension JKBMSConfig: BMSPollingConfigurable {}
extension ANTBMSConfig: BMSPollingConfigurable {}
extension DalyBMSConfig: BMSPollingConfigurable {}
extension JBDBMSConfig: BMSPollingConfigurable {}
extension TianPowerBMSConfig: BMSPollingConfigurable {}
extension YanyangBMSConfig: BMSPollingConfigurable {}
extension LanbaoBMSConfig: BMSPollingConfigurable {}
extension LuxingBMSConfig: BMSPollingConfigurable {}
extension XiaohaBLEConfig: BMSAutoConnectConfigurable {}

// MARK: - 通用常用设置

/// BMS 常用设置：自动连接、电流方向、刷新频率（全部为开关与点选）。
struct BMSCommonSettingsSection<T: BMSPollingConfigurable & Codable>: View {
    @ObservedObject var garageVM: GarageViewModel
    let pluginID: String
    let config: T
    let defaultConfig: T

    private static var pollOptions: [PluginChoice] {
        [
            PluginChoice(value: 500, label: "0.5 秒"),
            PluginChoice(value: 1000, label: "1 秒"),
            PluginChoice(value: 2000, label: "2 秒"),
            PluginChoice(value: 5000, label: "5 秒")
        ]
    }

    var body: some View {
        Section {
            Toggle("打开 App 自动连接", isOn: Binding(
                get: { config.autoConnect },
                set: { value in update { $0.autoConnect = value } }
            ))

            Toggle(isOn: Binding(
                get: { config.invertCurrentPolarity },
                set: { value in update { $0.invertCurrentPolarity = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("电流方向反转")
                    Text("充放电电流显示成反方向时打开")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            PluginPresetChips(
                title: "数据刷新频率",
                options: Self.pollOptions,
                selectedID: String(config.pollIntervalMs),
                onSelect: { id in
                    guard let ms = Int(id) else { return }
                    update { $0.pollIntervalMs = ms }
                }
            )
        } header: {
            Text("常用设置")
        } footer: {
            Text("保持默认即可满足绝大多数车辆；只有连接异常或数据异常时才需要调整。")
        }
    }

    private func update(_ transform: @escaping (inout T) -> Void) {
        garageVM.updatePluginConfig(transform, for: defaultConfig, pluginID: pluginID)
    }
}

// MARK: - 通用高级选项

/// BMS 高级选项：设备名称关键字 + 各插件专属技术字段（默认折叠）。
struct BMSAdvancedSection<T: BMSPollingConfigurable & Codable, Extra: View>: View {
    @ObservedObject var garageVM: GarageViewModel
    let pluginID: String
    let config: T
    let defaultConfig: T
    let footer: String
    let extraRows: () -> Extra

    @State private var keywordDraft: String = ""

    init(
        garageVM: GarageViewModel,
        pluginID: String,
        config: T,
        defaultConfig: T,
        footer: String,
        @ViewBuilder extraRows: @escaping () -> Extra
    ) {
        self.garageVM = garageVM
        self.pluginID = pluginID
        self.config = config
        self.defaultConfig = defaultConfig
        self.footer = footer
        self.extraRows = extraRows
    }

    var body: some View {
        PluginAdvancedSection(footer: footer) {
            extraRows()
            PluginTextDraftRow(
                title: "设备名称关键字",
                hint: "多个关键字用空格或逗号分隔；留空表示不限制。",
                text: $keywordDraft,
                onCommit: { text in
                    let keywords = Self.parseKeywords(text)
                    guard keywords != config.whitelistedNameKeywords else { return }
                    update { $0.whitelistedNameKeywords = keywords }
                }
            )
        }
        .onAppear {
            keywordDraft = config.whitelistedNameKeywords.joined(separator: " ")
        }
    }

    private static func parseKeywords(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
    }

    private func update(_ transform: @escaping (inout T) -> Void) {
        garageVM.updatePluginConfig(transform, for: defaultConfig, pluginID: pluginID)
    }
}

// MARK: - BMS 参数页

/// 智能 BMS 参数页（槽位 4 的 BMS 插件）：选项 + 蓝牙绑定 + 实时数据，默认零裸 JSON。
struct BMSSettingsSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    let pluginID: String
    let isPushed: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var matchCodeDraft: String = ""
    @State private var prefixDraft: String = ""

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        pluginID: String,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.pluginID = pluginID
        self.isPushed = isPushed
    }

    var body: some View {
        if isPushed {
            formBody
        } else {
            NavigationStack {
                formBody
            }
        }
    }

    private var formBody: some View {
        Form {
            infoSection
            PluginBLEBindingSection(
                garageVM: garageVM,
                telemetryVM: telemetryVM,
                slot: .batteryBMS,
                title: "蓝牙连接与绑定",
                footer: "点击「扫描并绑定设备」即可完成配对；绑定一次后会自动重连。"
            )
            pluginSpecificSections
            if let bms = telemetryVM.snapshot.bmsSummary {
                BMSLiveSummarySection(bms: bms)
            }
            PluginExpertJSONSection(garageVM: garageVM, pluginID: pluginID)
        }
        .navigationTitle(descriptor?.displayName ?? "BMS 参数")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var descriptor: PluginSettingsDescriptor? {
        PluginRegistry.descriptor(for: pluginID)
    }

    private var infoSection: some View {
        Section("电池管理") {
            LabeledContent("电池品牌 / 型号", value: descriptor?.displayName ?? "智能 BMS")
            Text("只读取电池信息，不会修改电池或保护板的任何设置。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 各插件专属选项

    @ViewBuilder
    private var pluginSpecificSections: some View {
        switch pluginID {
        case JKBMSDriver.pluginID:
            jkSections
        case ANTBMSDriver.pluginID:
            antSections
        case DalyBMSDriver.pluginID:
            dalySections
        case JBDBMSDriver.pluginID:
            jbdSections
        case TianPowerBMSDriver.pluginID:
            tianPowerSections
        case YanyangBMSDriver.pluginID:
            yanyangSections
        case LanbaoBMSDriver.pluginID:
            lanbaoSections
        case LuxingBMSDriver.pluginID:
            luxingSections
        case XiaohaBLEDriver.pluginID:
            xiaohaSections
        default:
            Section("常用设置") {
                Text("该电池方案暂无可调选项，默认设置即可使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: JK

    private var jkConfig: JKBMSConfig {
        guard let profile = garageVM.activeProfile else { return JKBMSConfig() }
        return JKBMSConfig.decode(from: profile, pluginID: JKBMSDriver.pluginID)
    }

    private func updateJK(_ transform: @escaping (inout JKBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: JKBMSConfig(), pluginID: JKBMSDriver.pluginID)
    }

    @ViewBuilder
    private var jkSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: JKBMSDriver.pluginID,
            config: jkConfig,
            defaultConfig: JKBMSConfig()
        )

        Section("电池型号") {
            PluginChoiceRow(
                title: "通信版本",
                options: [
                    PluginChoice(id: JKBMSProtocolVariant.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: JKBMSProtocolVariant.jk02_24s.rawValue, label: "新版（24 串）"),
                    PluginChoice(id: JKBMSProtocolVariant.jk02_32s.rawValue, label: "新版（32 串）")
                ],
                selectedID: jkConfig.protocolVariant.rawValue,
                onSelect: { id in
                    guard let variant = JKBMSProtocolVariant(rawValue: id) else { return }
                    updateJK { $0.protocolVariant = variant }
                }
            )

            Toggle(isOn: Binding(
                get: { jkConfig.pollCellInfoOnTimer },
                set: { value in updateJK { $0.pollCellInfoOnTimer = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("显示每节电芯电压")
                    Text("开启后可在电池页面看到单节电压与压差")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: JKBMSDriver.pluginID,
            config: jkConfig,
            defaultConfig: JKBMSConfig(),
            footer: "一般无需修改；仅在同名设备过多或需要限定连接对象时使用。"
        ) {
            EmptyView()
        }
    }

    // MARK: ANT

    private var antConfig: ANTBMSConfig {
        guard let profile = garageVM.activeProfile else { return ANTBMSConfig() }
        return ANTBMSConfig.decode(from: profile, pluginID: ANTBMSDriver.pluginID)
    }

    private func updateANT(_ transform: @escaping (inout ANTBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: ANTBMSConfig(), pluginID: ANTBMSDriver.pluginID)
    }

    @ViewBuilder
    private var antSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: ANTBMSDriver.pluginID,
            config: antConfig,
            defaultConfig: ANTBMSConfig()
        )

        Section("电池型号") {
            PluginChoiceRow(
                title: "通信版本",
                options: [
                    PluginChoice(id: ANTBMSProtocolVariant.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: ANTBMSProtocolVariant.new7EA1.rawValue, label: "新版电池"),
                    PluginChoice(id: ANTBMSProtocolVariant.legacyAA55.rawValue, label: "旧版电池")
                ],
                selectedID: antConfig.protocolVariant.rawValue,
                onSelect: { id in
                    guard let variant = ANTBMSProtocolVariant(rawValue: id) else { return }
                    updateANT { $0.protocolVariant = variant }
                }
            )
        }

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: ANTBMSDriver.pluginID,
            config: antConfig,
            defaultConfig: ANTBMSConfig(),
            footer: "一般无需修改；仅在连接不上或需要限定连接对象时使用。"
        ) {
            PluginChoiceRow(
                title: "数据通道组合",
                options: [
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe1Shared.rawValue, label: "默认组合"),
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe1NotifyFfe2Write.rawValue, label: "组合 A"),
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe4NotifyFfe2Write.rawValue, label: "组合 B"),
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe4NotifyFfe1Write.rawValue, label: "组合 C"),
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe2Shared.rawValue, label: "组合 D"),
                    PluginChoice(id: ANTBMSCharacteristicPreset.ffe4Shared.rawValue, label: "组合 E")
                ],
                selectedID: antConfig.characteristicPreset.rawValue,
                onSelect: { id in
                    guard let preset = ANTBMSCharacteristicPreset(rawValue: id) else { return }
                    updateANT { $0.characteristicPreset = preset }
                }
            )
        }
    }

    // MARK: Daly

    private var dalyConfig: DalyBMSConfig {
        guard let profile = garageVM.activeProfile else { return DalyBMSConfig() }
        return DalyBMSConfig.decode(from: profile, pluginID: DalyBMSDriver.pluginID)
    }

    private func updateDaly(_ transform: @escaping (inout DalyBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: DalyBMSConfig(), pluginID: DalyBMSDriver.pluginID)
    }

    @ViewBuilder
    private var dalySections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: DalyBMSDriver.pluginID,
            config: dalyConfig,
            defaultConfig: DalyBMSConfig()
        )

        Section("电池型号") {
            PluginChoiceRow(
                title: "通信版本",
                options: [
                    PluginChoice(id: DalyBMSProtocolVariant.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: DalyBMSProtocolVariant.classicA5.rawValue, label: "经典版"),
                    PluginChoice(id: DalyBMSProtocolVariant.modbusD2.rawValue, label: "新版 A"),
                    PluginChoice(id: DalyBMSProtocolVariant.modbus81.rawValue, label: "新版 B（48 串）")
                ],
                selectedID: dalyConfig.protocolVariant.rawValue,
                onSelect: { id in
                    guard let variant = DalyBMSProtocolVariant(rawValue: id) else { return }
                    updateDaly { $0.protocolVariant = variant }
                }
            )

            Toggle(isOn: Binding(
                get: { dalyConfig.pollExtendedFrames },
                set: { value in updateDaly { $0.pollExtendedFrames = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("显示温度与容量详情")
                    Text("开启后可查看电芯温度、剩余容量等信息")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: DalyBMSDriver.pluginID,
            config: dalyConfig,
            defaultConfig: DalyBMSConfig(),
            footer: "一般无需修改；仅在连接不上或需要限定连接对象时使用。"
        ) {
            PluginChoiceRow(
                title: "设备地址",
                options: [
                    PluginChoice(id: "128", label: "默认地址"),
                    PluginChoice(id: "64", label: "备用地址")
                ],
                selectedID: String(dalyConfig.hostAddress),
                onSelect: { id in
                    guard let raw = UInt8(id) else { return }
                    updateDaly { $0.hostAddress = raw }
                }
            )
        }
    }

    // MARK: JBD

    private var jbdConfig: JBDBMSConfig {
        guard let profile = garageVM.activeProfile else { return JBDBMSConfig() }
        return JBDBMSConfig.decode(from: profile, pluginID: JBDBMSDriver.pluginID)
    }

    private func updateJBD(_ transform: @escaping (inout JBDBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: JBDBMSConfig(), pluginID: JBDBMSDriver.pluginID)
    }

    @ViewBuilder
    private var jbdSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: JBDBMSDriver.pluginID,
            config: jbdConfig,
            defaultConfig: JBDBMSConfig()
        )

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: JBDBMSDriver.pluginID,
            config: jbdConfig,
            defaultConfig: JBDBMSConfig(),
            footer: "一般无需修改；仅在连接不上或需要限定连接对象时使用。"
        ) {
            Stepper(
                "电芯电压刷新：每 \(jbdConfig.cellPollEveryNCycles) 次",
                value: Binding(
                    get: { jbdConfig.cellPollEveryNCycles },
                    set: { value in updateJBD { $0.cellPollEveryNCycles = value } }
                ),
                in: 1...10,
                step: 1
            )
        }
    }

    // MARK: TianPower

    private var tianPowerConfig: TianPowerBMSConfig {
        guard let profile = garageVM.activeProfile else { return TianPowerBMSConfig() }
        return TianPowerBMSConfig.decode(from: profile, pluginID: TianPowerBMSDriver.pluginID)
    }

    private func updateTianPower(_ transform: @escaping (inout TianPowerBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: TianPowerBMSConfig(), pluginID: TianPowerBMSDriver.pluginID)
    }

    @ViewBuilder
    private var tianPowerSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: TianPowerBMSDriver.pluginID,
            config: tianPowerConfig,
            defaultConfig: TianPowerBMSConfig()
        )

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: TianPowerBMSDriver.pluginID,
            config: tianPowerConfig,
            defaultConfig: TianPowerBMSConfig(),
            footer: "一般无需修改；仅在连接不上或需要限定连接对象时使用。"
        ) {
            Stepper(
                "容量信息刷新：每 \(tianPowerConfig.capacityPollEveryNCycles) 次",
                value: Binding(
                    get: { tianPowerConfig.capacityPollEveryNCycles },
                    set: { value in updateTianPower { $0.capacityPollEveryNCycles = value } }
                ),
                in: 1...10,
                step: 1
            )
        }
    }

    // MARK: Yanyang / Luxing（仅通用项）

    private var yanyangConfig: YanyangBMSConfig {
        guard let profile = garageVM.activeProfile else { return YanyangBMSConfig() }
        return YanyangBMSConfig.decode(from: profile, pluginID: YanyangBMSDriver.pluginID)
    }

    @ViewBuilder
    private var yanyangSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: YanyangBMSDriver.pluginID,
            config: yanyangConfig,
            defaultConfig: YanyangBMSConfig()
        )

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: YanyangBMSDriver.pluginID,
            config: yanyangConfig,
            defaultConfig: YanyangBMSConfig(),
            footer: "一般无需修改；仅在同名设备过多或需要限定连接对象时使用。"
        ) {
            EmptyView()
        }
    }

    private var luxingConfig: LuxingBMSConfig {
        guard let profile = garageVM.activeProfile else { return LuxingBMSConfig() }
        return LuxingBMSConfig.decode(from: profile, pluginID: LuxingBMSDriver.pluginID)
    }

    @ViewBuilder
    private var luxingSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: LuxingBMSDriver.pluginID,
            config: luxingConfig,
            defaultConfig: LuxingBMSConfig()
        )

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: LuxingBMSDriver.pluginID,
            config: luxingConfig,
            defaultConfig: LuxingBMSConfig(),
            footer: "一般无需修改；仅在同名设备过多或需要限定连接对象时使用。"
        ) {
            EmptyView()
        }
    }

    // MARK: Lanbao

    private var lanbaoConfig: LanbaoBMSConfig {
        guard let profile = garageVM.activeProfile else { return LanbaoBMSConfig() }
        return LanbaoBMSConfig.decode(from: profile, pluginID: LanbaoBMSDriver.pluginID)
    }

    private func updateLanbao(_ transform: @escaping (inout LanbaoBMSConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: LanbaoBMSConfig(), pluginID: LanbaoBMSDriver.pluginID)
    }

    @ViewBuilder
    private var lanbaoSections: some View {
        BMSCommonSettingsSection(
            garageVM: garageVM,
            pluginID: LanbaoBMSDriver.pluginID,
            config: lanbaoConfig,
            defaultConfig: LanbaoBMSConfig()
        )

        BMSAdvancedSection(
            garageVM: garageVM,
            pluginID: LanbaoBMSDriver.pluginID,
            config: lanbaoConfig,
            defaultConfig: LanbaoBMSConfig(),
            footer: "一般无需修改；仅在连接不上或需要限定连接对象时使用。"
        ) {
            PluginTextDraftRow(
                title: "配对码",
                hint: "留空使用出厂默认配对码；仅在厂家提供专属配对码时填写。",
                text: $matchCodeDraft,
                onCommit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed != lanbaoConfig.matchCode else { return }
                    updateLanbao { $0.matchCode = trimmed }
                }
            )
        }
        .onAppear {
            matchCodeDraft = lanbaoConfig.matchCode
        }
    }

    // MARK: Xiaoha（广播式电池）

    private var xiaohaConfig: XiaohaBLEConfig {
        guard let profile = garageVM.activeProfile else { return XiaohaBLEConfig() }
        return XiaohaBLEConfig.decode(from: profile, pluginID: XiaohaBLEDriver.pluginID)
    }

    private func updateXiaoha(_ transform: @escaping (inout XiaohaBLEConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: XiaohaBLEConfig(), pluginID: XiaohaBLEDriver.pluginID)
    }

    @ViewBuilder
    private var xiaohaSections: some View {
        Section {
            Toggle("打开 App 自动连接", isOn: Binding(
                get: { xiaohaConfig.autoConnect },
                set: { value in updateXiaoha { $0.autoConnect = value } }
            ))
            Text("该电池通过广播上报数据，无需配对；靠近车辆即可自动识别。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("常用设置")
        }

        PluginAdvancedSection(footer: "一般无需修改；仅在信号不稳或需要限定连接对象时使用。") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("最低信号强度")
                    Spacer()
                    Text("\(xiaohaConfig.minRSSI) dBm")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
                Slider(
                    value: Binding(
                        get: { Double(xiaohaConfig.minRSSI) },
                        set: { value in updateXiaoha { $0.minRSSI = Int(value.rounded()) } }
                    ),
                    in: -110 ... -30,
                    step: 5
                )
                Text("信号弱于该值时忽略，避免误连远处设备。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Stepper(
                "数据保持：\(Int(xiaohaConfig.staleHoldSeconds)) 秒",
                value: Binding(
                    get: { xiaohaConfig.staleHoldSeconds },
                    set: { value in updateXiaoha { $0.staleHoldSeconds = value } }
                ),
                in: 30 ... 1800,
                step: 30
            )

            PluginTextDraftRow(
                title: "设备名称前缀",
                hint: "留空表示不限制；填写后只连接名称以该前缀开头的电池。",
                text: $prefixDraft,
                onCommit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed != (xiaohaConfig.boundPrefix ?? "") else { return }
                    updateXiaoha { $0.boundPrefix = trimmed.isEmpty ? nil : trimmed }
                }
            )
        }
        .onAppear {
            prefixDraft = xiaohaConfig.boundPrefix ?? ""
        }
    }
}
