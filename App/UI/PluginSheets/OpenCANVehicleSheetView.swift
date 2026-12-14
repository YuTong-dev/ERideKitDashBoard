import ERideDomain
import PluginVehicleOpenCAN
import SwiftUI

/// OpenCAN 通用总线桥接车机设置页（槽位 1）：蓝牙绑定 + 常用选项 + 实时数据，信号映射等收进高级选项。
struct OpenCANVehicleSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    let isPushed: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var serviceUUIDDraft: String = ""
    @State private var notifyUUIDDraft: String = ""

    init(garageVM: GarageViewModel, telemetryVM: TelemetryViewModel, isPushed: Bool = false) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.isPushed = isPushed
    }

    private var config: OpenCANVehicleConfig {
        guard let profile = garageVM.activeProfile else { return OpenCANVehicleConfig() }
        return OpenCANVehicleConfig.decode(from: profile, pluginID: OpenCANVehicleHeadPlugin.pluginID)
    }

    private static let baudChoices: [PluginChoice] = [
        PluginChoice(value: 125, label: "125"),
        PluginChoice(value: 250, label: "250"),
        PluginChoice(value: 500, label: "500"),
        PluginChoice(value: 1000, label: "1000")
    ]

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
                slot: .vehicleHead,
                title: "蓝牙连接与绑定",
                footer: "点击「扫描并绑定设备」即可完成配对；无需输入任何密码。"
            )
            commonSection
            advancedSection
            liveSection
            PluginExpertJSONSection(garageVM: garageVM, pluginID: OpenCANVehicleHeadPlugin.pluginID)
        }
        .navigationTitle("OpenCAN 车机")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            serviceUUIDDraft = config.customServiceUUID ?? ""
            notifyUUIDDraft = config.customNotifyUUID ?? ""
        }
    }

    private var infoSection: some View {
        Section("车机") {
            LabeledContent("车机型号", value: PluginRegistry.descriptor(for: OpenCANVehicleHeadPlugin.pluginID)?.displayName ?? "OpenCAN 桥接")
            Text("只读取车辆数据，不会对车辆总线做任何写入或控制。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var commonSection: some View {
        Section {
            Toggle("打开 App 自动连接", isOn: Binding(
                get: { config.autoConnect },
                set: { value in update { $0.autoConnect = value } }
            ))

            PluginChoiceRow(
                title: "通信格式",
                options: [
                    PluginChoice(id: OpenCANFrameProtocol.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: OpenCANFrameProtocol.slcan.rawValue, label: "文本格式"),
                    PluginChoice(id: OpenCANFrameProtocol.gvretBinary.rawValue, label: "二进制格式")
                ],
                selectedID: config.frameProtocol.rawValue,
                onSelect: { id in
                    guard let value = OpenCANFrameProtocol(rawValue: id) else { return }
                    update { $0.frameProtocol = value }
                }
            )

            PluginPresetChips(
                title: "总线速率（kbps）",
                options: Self.baudChoices,
                selectedID: String(config.canBaudKbps),
                onSelect: { id in
                    guard let baud = Int(id), OpenCANVehicleConfig.allowedBaudRates.contains(baud) else { return }
                    update { $0.canBaudKbps = baud }
                }
            )

            PluginChoiceRow(
                title: "车型数据",
                options: [
                    PluginChoice(id: OpenCANDbcPreset.standardLEV.rawValue, label: "标准车型（推荐）"),
                    PluginChoice(id: OpenCANDbcPreset.custom.rawValue, label: "自定义映射")
                ],
                selectedID: config.dbcPreset.rawValue,
                onSelect: { id in
                    guard let preset = OpenCANDbcPreset(rawValue: id) else { return }
                    update { $0.dbcPreset = preset }
                }
            )
        } header: {
            Text("常用设置")
        } footer: {
            Text("保持默认即可满足绝大多数车辆；只有连接异常或数据异常时才需要调整。")
        }
    }

    private var advancedSection: some View {
        PluginAdvancedSection(footer: "一般无需修改；仅在厂家提供专属配置或连接不上时使用。自定义信号映射请在下方专家模式中编辑。") {
            PluginChoiceRow(
                title: "二进制帧布局",
                options: [
                    PluginChoice(id: OpenCANGVRETLayout.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: OpenCANGVRETLayout.timestamped.rawValue, label: "带时间戳"),
                    PluginChoice(id: OpenCANGVRETLayout.compact.rawValue, label: "紧凑格式")
                ],
                selectedID: config.gvretLayout.rawValue,
                onSelect: { id in
                    guard let layout = OpenCANGVRETLayout(rawValue: id) else { return }
                    update { $0.gvretLayout = layout }
                }
            )

            Toggle(isOn: Binding(
                get: { config.bigEndianSignals },
                set: { value in update { $0.bigEndianSignals = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("数据字节顺序反转")
                    Text("数值明显异常时尝试打开")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            PluginTextDraftRow(
                title: "自定义服务地址",
                hint: "留空使用默认地址；填写需为标准 UUID 格式。",
                text: $serviceUUIDDraft,
                onCommit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = trimmed.isEmpty ? nil : (UUID(uuidString: trimmed) != nil ? trimmed : nil)
                    guard resolved != config.customServiceUUID else { return }
                    update { $0.customServiceUUID = resolved }
                }
            )

            PluginTextDraftRow(
                title: "自定义通知地址",
                hint: "留空使用默认地址；填写需为标准 UUID 格式。",
                text: $notifyUUIDDraft,
                onCommit: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = trimmed.isEmpty ? nil : (UUID(uuidString: trimmed) != nil ? trimmed : nil)
                    guard resolved != config.customNotifyUUID else { return }
                    update { $0.customNotifyUUID = resolved }
                }
            )

            if config.dbcPreset == .custom {
                Button {
                    AppHaptics.selection()
                    update { $0.signalMap = .standardLEVDefault }
                } label: {
                    Label("恢复标准车型映射", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }

    private var liveSection: some View {
        let snap = telemetryVM.snapshot
        return Section("实时数据") {
            LabeledContent("当前车速", value: snap.speedKmh.map { String(format: "%.1f km/h", $0) } ?? "--")
            LabeledContent("电机转速", value: snap.motorRPM.map { "\($0) rpm" } ?? "--")
            LabeledContent("实时功率", value: snap.powerWatts.map { String(format: "%.0f W", $0) } ?? "--")
            LabeledContent("电池电压", value: snap.batteryVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--")
            LabeledContent("当前电量", value: snap.batteryPercent.map { String(format: "%.0f%%", $0) } ?? "--")
            if let temp = snap.controllerTempC {
                LabeledContent("控制器温度", value: String(format: "%.0f °C", temp))
            }
        }
    }

    private func update(_ transform: @escaping (inout OpenCANVehicleConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: OpenCANVehicleConfig(), pluginID: OpenCANVehicleHeadPlugin.pluginID)
    }
}
