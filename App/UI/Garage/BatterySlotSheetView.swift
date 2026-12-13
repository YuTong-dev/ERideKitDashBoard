import ERideDomain
import SwiftUI

/// 第 4 槽位「电池与续航」完整配置页：
/// 电压平台（48V–96V / 自动）、电芯体系、容量 Ah、电量来源策略、续航算法与按车隔离的自学习电耗摘要。
struct BatterySlotSheetView: View {
    private static let capacityPresets: [Int] = [20, 24, 32, 45, 50, 60, 100]

    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var packSpec = BatteryPackSpec()
    @State private var rangePolicy = RangePolicy()
    @State private var allowVoltageFallback = true

    var body: some View {
        NavigationStack {
            Form {
                if let bmsID = garageVM.activeProfile?.batteryPluginID {
                    let desc = PluginRegistry.descriptor(for: bmsID)
                    let boundName = garageVM.boundPeripheralName(for: .batteryBMS)
                    Section("智能 BMS 插件") {
                        LabeledContent("BMS 协议", value: desc?.displayName ?? bmsID)
                        HStack {
                            Text("连接状态")
                            Spacer()
                            Text(garageVM.batteryState.statusText)
                                .foregroundStyle(garageVM.batteryState.isConnected ? .green : .secondary)
                        }
                        LabeledContent("已绑定设备", value: boundName.isEmpty ? "未绑定" : boundName)

                        NavigationLink {
                            BLEScannerSheetView(
                                garageVM: garageVM,
                                telemetryVM: telemetryVM,
                                slot: .batteryBMS,
                                isPushed: true
                            )
                        } label: {
                            Label("扫描与绑定 BMS 蓝牙", systemImage: "dot.radiowaves.left.and.right")
                        }

                        NavigationLink {
                            GenericPluginConfigSheetView(
                                garageVM: garageVM,
                                telemetryVM: telemetryVM,
                                pluginID: bmsID,
                                slotKind: .batteryAndRange,
                                isPushed: true
                            )
                        } label: {
                            Label("BMS 参数配置", systemImage: "slider.horizontal.3")
                        }
                    }
                }

                Section("电池组物理参数") {
                    Picker("电压平台", selection: $packSpec.platform) {
                        ForEach(BatteryVoltagePlatform.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }

                    Picker("电芯体系", selection: $packSpec.chemistry) {
                        ForEach(BatteryChemistry.allCases) { c in
                            Text(c.displayName).tag(c)
                        }
                    }

                    Stepper(
                        "电池容量：\(Int(packSpec.capacityAh)) Ah",
                        value: $packSpec.capacityAh,
                        in: 10...200,
                        step: 2
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.capacityPresets, id: \.self) { ah in
                                let isSelected = Int(packSpec.capacityAh.rounded()) == ah
                                Button {
                                    packSpec.capacityAh = Double(ah)
                                    AppHaptics.selection()
                                } label: {
                                    Text("\(ah)Ah")
                                        .font(.caption.weight(isSelected ? .semibold : .regular).monospacedDigit())
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule()
                                                .fill(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color(.label))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    formMenuRow(
                        title: "电量 (%) 来源",
                        valueText: shortBatterySourceLabel(packSpec.batteryPercentSourcePreference)
                    ) {
                        Picker("电量 (%) 来源", selection: $packSpec.batteryPercentSourcePreference) {
                            ForEach(BatteryPercentSourcePreference.allCases) { pref in
                                Text(pref.displayName).tag(pref)
                            }
                        }
                    }

                    Toggle("无原厂电量时允许电压估算兜底", isOn: $allowVoltageFallback)
                } header: {
                    Text("电量与续航来源策略")
                } footer: {
                    Text("电压 V 与电量 % 已完全解耦：可组合原厂车机 % + 凌博母线电压 V，断连时按本车电池平台压降曲线自动估算。")
                }

                Section {
                    formMenuRow(
                        title: "续航计算方式",
                        valueText: shortRangeModeLabel(rangePolicy.mode)
                    ) {
                        Picker("续航计算方式", selection: $rangePolicy.mode) {
                            ForEach(RangeCalculationMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }

                    Toggle("按本车历史骑行自动学习电耗", isOn: $packSpec.autoLearnWhPerKm)

                    if packSpec.autoLearnWhPerKm {
                        LabeledContent("学习参考电耗", value: String(format: "%.1f Wh/km", packSpec.baseWhPerKm))
                        Text(packSpec.learnedWhPerKmSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Stepper(
                            "固定参考电耗：\(Int(packSpec.baseWhPerKm)) Wh/km",
                            value: $packSpec.baseWhPerKm,
                            in: 10...80,
                            step: 2
                        )
                    }

                    Toggle("原厂续航缺失时回退估算", isOn: $rangePolicy.fallbackToCalculatedWhenVehicleUnavailable)
                } header: {
                    Text("电耗自学习与续航")
                }

                Section("当前实时解析状态") {
                    let snap = telemetryVM.snapshot
                    LabeledContent("当前电量") {
                        if let pct = snap.batteryPercent {
                            Text(String(format: "%.0f%%%@", pct, snap.batteryIsEstimated ? " (电压估算)" : ""))
                                .font(.subheadline.bold().monospacedDigit())
                        } else {
                            Text("--").foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("当前电压") {
                        Text(snap.batteryVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--")
                            .font(.subheadline.monospacedDigit())
                    }
                    LabeledContent("实时电耗 / 续航") {
                        let rangeStr = snap.estimatedRangeKm.map { String(format: "%.1f km", $0) } ?? "--"
                        Text(String(format: "%.1f Wh/km · %@", snap.effectiveWhPerKm, rangeStr))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }

                if let bms = telemetryVM.snapshot.bmsSummary {
                    Section("BMS 实时诊断") {
                        if bms.hasFault {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(bmsFaultDisplayText(bms))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.red)
                            }
                        }

                        if let protocolLabel = bms.protocolLabel, !protocolLabel.isEmpty {
                            LabeledContent("协议 / 类型", value: protocolLabel)
                        }

                        if let model = bms.deviceModel, !model.isEmpty {
                            let fw = bms.firmwareVersion.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
                            LabeledContent("设备型号", value: "\(model)\(fw)")
                        } else if let fw = bms.firmwareVersion, !fw.isEmpty {
                            LabeledContent("固件版本", value: fw)
                        }

                        if let cells = bms.resolvedCellCount {
                            LabeledContent("串联电芯") {
                                Text("\(cells) 串")
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        if let minV = bms.resolvedMinCellVolts, let maxV = bms.resolvedMaxCellVolts {
                            LabeledContent("单体电压范围") {
                                Text(String(format: "%.3f ~ %.3f V", minV, maxV))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        if let deltaMv = bms.resolvedDeltaCellMillivolts {
                            LabeledContent("单体压差") {
                                Text("\(deltaMv) mV")
                                    .font(.subheadline.weight(deltaMv >= 80 ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(deltaMv >= 100 ? Color.red : (deltaMv >= 80 ? Color.orange : Color(.label)))
                            }
                        }

                        if bms.remainingCapacityAh != nil || bms.designCapacityAh != nil {
                            LabeledContent("剩余 / 设计容量") {
                                Text(bmsCapacityDisplayText(bms))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        if bms.cycleCount != nil || bms.sohPercent != nil {
                            LabeledContent("循环 / 健康度") {
                                Text(bmsCycleSOHDisplayText(bms))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        if let maxCellTemp = bms.maxCellTemperatureC {
                            LabeledContent("最高电芯温度") {
                                Text(String(format: "%.1f °C", maxCellTemp))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(maxCellTemp >= 55.0 ? Color.red : Color(.label))
                            }
                        }

                        if let mosTemp = bms.mosfetTempC {
                            LabeledContent("MOS 管温度") {
                                Text(String(format: "%.1f °C", mosTemp))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(mosTemp >= 70.0 ? Color.red : Color(.label))
                            }
                        }

                        if bms.chargeMosfetOn != nil || bms.dischargeMosfetOn != nil || bms.balancingActive != nil {
                            LabeledContent("保护板状态") {
                                Text(bmsSwitchStatusText(bms))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("电池与续航（槽位 4）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAndDismiss()
                    }
                    .bold()
                }
            }
            .onAppear {
                if let profile = garageVM.activeProfile {
                    packSpec = profile.batteryPack
                    rangePolicy = profile.rangePolicy
                    allowVoltageFallback = profile.fieldAuthority.allowVoltageEstimatedSOCFallback
                }
            }
        }
    }

    private func formMenuRow<MenuContent: View>(
        title: String,
        valueText: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.body)
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Menu {
                menuContent()
            } label: {
                HStack(spacing: 4) {
                    Text(valueText)
                        .font(.body)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .tint(Color(.secondaryLabel))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortBatterySourceLabel(_ pref: BatteryPercentSourcePreference) -> String {
        switch pref {
        case .automatic: return "自动组合（优先车机/BMS）"
        case .preferVehicleOrBMS: return "优先车机 / BMS"
        case .voltageEstimatedOnly: return "仅电压压降估算"
        }
    }

    private func shortRangeModeLabel(_ mode: RangeCalculationMode) -> String {
        switch mode {
        case .dynamicMeasuredWhPerKm: return "实测动态电耗"
        case .fixedWhPerKm: return "固定电耗 (Wh/km)"
        case .vehicleReported: return "车机 / BMS 原生续航"
        }
    }

    private func bmsFaultDisplayText(_ bms: BMSTelemetrySummary) -> String {
        if let summary = bms.faultSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        return String(format: "保护告警 (0x%llX)", bms.faultCode)
    }

    private func bmsCapacityDisplayText(_ bms: BMSTelemetrySummary) -> String {
        let rem = bms.remainingCapacityAh.map { String(format: "%.1f", $0) } ?? "--"
        let design = bms.designCapacityAh.map { String(format: "%.1f", $0) } ?? "--"
        return "\(rem) / \(design) Ah"
    }

    private func bmsCycleSOHDisplayText(_ bms: BMSTelemetrySummary) -> String {
        var parts: [String] = []
        if let cycles = bms.cycleCount {
            parts.append("\(cycles) 次")
        }
        if let soh = bms.sohPercent {
            parts.append(String(format: "SOH %.0f%%", soh))
        }
        return parts.joined(separator: " · ")
    }

    private func bmsSwitchStatusText(_ bms: BMSTelemetrySummary) -> String {
        var parts: [String] = []
        if let chg = bms.chargeMosfetOn {
            parts.append("充电\(chg ? "开" : "关")")
        }
        if let dsg = bms.dischargeMosfetOn {
            parts.append("放电\(dsg ? "开" : "关")")
        }
        if let bal = bms.balancingActive {
            parts.append("均衡\(bal ? "中" : "待机")")
        }
        return parts.joined(separator: " · ")
    }

    private func saveAndDismiss() {
        garageVM.updateActiveProfile { profile in
            profile.batteryPack = packSpec
            profile.rangePolicy = rangePolicy
            profile.fieldAuthority.allowVoltageEstimatedSOCFallback = allowVoltageFallback
        }
        AppHaptics.notify(.success)
        dismiss()
    }
}
