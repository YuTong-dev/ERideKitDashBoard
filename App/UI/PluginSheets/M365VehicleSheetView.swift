import ERideDomain
import PluginVehicleM365
import SwiftUI

/// 小米 M365 / 兼容车机设置页（槽位 1）：蓝牙绑定 + 常用开关 + 实时数据，默认零裸 JSON。
struct M365VehicleSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    let isPushed: Bool

    @Environment(\.dismiss) private var dismiss

    init(garageVM: GarageViewModel, telemetryVM: TelemetryViewModel, isPushed: Bool = false) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.isPushed = isPushed
    }

    private var config: M365VehicleConfig {
        guard let profile = garageVM.activeProfile else { return M365VehicleConfig() }
        return M365VehicleConfig.decode(from: profile, pluginID: M365VehicleHeadPlugin.pluginID)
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
                slot: .vehicleHead,
                title: "蓝牙连接与绑定",
                footer: "点击「扫描并绑定设备」即可完成配对；无需输入任何密码。"
            )
            commonSection
            PluginAdvancedSection(footer: "一般无需修改；仅在数据刷新过慢或过快的个别车型上调整。") {
                Stepper(
                    "数据刷新间隔：\(config.pollIntervalMs) 毫秒",
                    value: Binding(
                        get: { config.pollIntervalMs },
                        set: { value in update { $0.pollIntervalMs = value } }
                    ),
                    in: 100 ... 2000,
                    step: 50
                )
            }
            liveSection
            PluginExpertJSONSection(garageVM: garageVM, pluginID: M365VehicleHeadPlugin.pluginID)
        }
        .navigationTitle("小米车机")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var infoSection: some View {
        Section("车机") {
            LabeledContent("车机型号", value: PluginRegistry.descriptor(for: M365VehicleHeadPlugin.pluginID)?.displayName ?? "小米 / 兼容车机")
            Text("只读取车辆数据，不会对车机做任何写入或控制。")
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

            Toggle(isOn: Binding(
                get: { config.pollBMS },
                set: { value in update { $0.pollBMS = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("读取电池信息")
                    Text("开启后显示电量、电压与电池温度")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            PluginChoiceRow(
                title: "车机版本",
                options: [
                    PluginChoice(id: M365FrameVariant.auto.rawValue, label: "自动识别（推荐）"),
                    PluginChoice(id: M365FrameVariant.classic55AA.rawValue, label: "经典款"),
                    PluginChoice(id: M365FrameVariant.extended5AA5.rawValue, label: "扩展款")
                ],
                selectedID: config.frameVariant.rawValue,
                onSelect: { id in
                    guard let variant = M365FrameVariant(rawValue: id) else { return }
                    update { $0.frameVariant = variant }
                }
            )
        } header: {
            Text("常用设置")
        } footer: {
            Text("保持默认即可满足绝大多数车辆；只有连接异常或数据异常时才需要调整。")
        }
    }

    private var liveSection: some View {
        let snap = telemetryVM.snapshot
        return Section("实时数据") {
            LabeledContent("当前车速", value: snap.speedKmh.map { String(format: "%.1f km/h", $0) } ?? "--")
            LabeledContent("实时功率", value: snap.powerWatts.map { String(format: "%.0f W", $0) } ?? "--")
            LabeledContent("电池电压", value: snap.batteryVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--")
            LabeledContent("当前电量", value: snap.batteryPercent.map { String(format: "%.0f%%", $0) } ?? "--")
            if let temp = snap.controllerTempC {
                LabeledContent("控制器温度", value: String(format: "%.0f °C", temp))
            }
        }
    }

    private func update(_ transform: @escaping (inout M365VehicleConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: M365VehicleConfig(), pluginID: M365VehicleHeadPlugin.pluginID)
    }
}
