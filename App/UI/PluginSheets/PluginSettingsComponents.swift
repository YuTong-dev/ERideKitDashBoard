import ERideDomain
import SwiftUI

// MARK: - 选项模型

/// 选项条目：供「点击选择」的下拉行与预设胶囊复用，避免任何裸文本输入。
struct PluginChoice: Identifiable, Hashable {
    let id: String
    let label: String

    init(id: String, label: String) {
        self.id = id
        self.label = label
    }

    init(value: Int, label: String) {
        self.id = String(value)
        self.label = label
    }
}

// MARK: - 点击式选项行

/// 选项行：左侧标题，右侧点击弹出选项列表（零裸输入、零技术术语）。
struct PluginChoiceRow: View {
    let title: String
    let options: [PluginChoice]
    let selectedID: String
    let onSelect: (String) -> Void

    private var selectedLabel: String {
        options.first(where: { $0.id == selectedID })?.label ?? options.first?.label ?? "—"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.body)
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Menu {
                ForEach(options) { option in
                    Button {
                        AppHaptics.selection()
                        onSelect(option.id)
                    } label: {
                        HStack {
                            Text(option.label)
                            if option.id == selectedID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selectedLabel)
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
        }
    }
}

// MARK: - 预设胶囊

/// 横向预设胶囊：一排常用取值，点一下即生效。
struct PluginPresetChips: View {
    let title: String
    let options: [PluginChoice]
    let selectedID: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options) { option in
                        let isSelected = option.id == selectedID
                        Button {
                            AppHaptics.selection()
                            onSelect(option.id)
                        } label: {
                            Text(option.label)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                                )
                                .foregroundStyle(isSelected ? Color.white : Color(.label))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

// MARK: - 高级选项折叠区

/// 默认折叠的「高级选项」：技术字段只在这里出现，并附一句话说明。
struct PluginAdvancedSection<Content: View>: View {
    private let title: String
    private let footer: String
    private let content: () -> Content

    @State private var isExpanded = false

    init(
        title: String = "高级选项",
        footer: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        Section {
            DisclosureGroup(title, isExpanded: $isExpanded) {
                content()
            }
        } footer: {
            Text(footer)
        }
    }
}

// MARK: - 高级文本草稿行

/// 高级选项里的文本输入行：标题 + 一句话说明 + 即时写回。
struct PluginTextDraftRow: View {
    let title: String
    let hint: String
    @Binding var text: String
    let onCommit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(title, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .onChange(of: text) { newValue in
                    onCommit(newValue)
                }
            Text(hint)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 蓝牙连接与绑定

/// 槽位蓝牙连接、扫描绑定与已绑定设备管理（车机 / 控制器 / BMS 通用）。
struct PluginBLEBindingSection: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    let slot: BLESlotID
    let title: String
    let footer: String

    @State private var showScanner = false

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.subheadline.bold())
                Spacer()
                Button(isIdle ? "开始连接" : "断开") {
                    AppHaptics.selection()
                    garageVM.toggleSlotConnection(slot: slot)
                }
                .buttonStyle(.borderedProminent)
                .tint(isIdle ? .cyan : .red)
                .controlSize(.small)
            }

            Button {
                AppHaptics.selection()
                showScanner = true
            } label: {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right")
                    Text(hasBoundDevice ? "重新扫描并更换设备" : "扫描并绑定设备")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if hasBoundDevice {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已绑定设备")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(boundName.isEmpty ? "已记住该蓝牙设备" : boundName)
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    Button("忘记", role: .destructive) {
                        AppHaptics.notify(.warning)
                        garageVM.forgetBoundPeripheral(slot: slot)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                LabeledContent("已绑定设备", value: "未绑定")
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
        .sheet(isPresented: $showScanner) {
            BLEScannerSheetView(
                garageVM: garageVM,
                telemetryVM: telemetryVM,
                slot: slot,
                isPushed: false
            )
        }
    }

    private var hasBoundDevice: Bool {
        garageVM.boundPeripheralID(for: slot) != nil || !boundName.isEmpty
    }

    private var boundName: String {
        garageVM.boundPeripheralName(for: slot)
    }

    private var slotState: BLELinkSessionState {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadState
        case .controller: return garageVM.controllerState
        case .batteryBMS: return garageVM.batteryState
        }
    }

    private var statusText: String {
        switch slot {
        case .vehicleHead: return garageVM.vehicleHeadStatusText
        case .controller: return garageVM.controllerState.statusText
        case .batteryBMS: return garageVM.batteryState.statusText
        }
    }

    private var isIdle: Bool {
        slotState == .idle
    }

    private var dotColor: Color {
        switch slotState {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }
}

// MARK: - 投屏实时状态

/// 投屏插件通用的实时推流状态区。
struct PluginDisplayLiveSection: View {
    @ObservedObject var telemetryVM: TelemetryViewModel

    var body: some View {
        Section("投屏状态") {
            let stats = telemetryVM.displayStats
            LabeledContent("状态", value: stats.statusMessage)
            LabeledContent("当前画面规格", value: telemetryVM.screenProfile.displayName)
            LabeledContent("实测帧率", value: String(format: "%.1f FPS", stats.actualFPS))
            if let rtt = stats.rttMs {
                LabeledContent("网络延迟", value: String(format: "%.0f ms", rtt))
            }
            LabeledContent("已发画面 / 拥堵跳帧", value: "\(stats.framesSent) / \(stats.skippedCongestionFrames)")
            if stats.portConflictDetected {
                Label("检测到端口被占用，请关闭冲突进程或开启「允许端口抢占」", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}

// MARK: - BMS 实时数据

/// BMS 实时诊断区（电池槽位页与 BMS 参数页共用，避免重复实现）。
struct BMSLiveSummarySection: View {
    let bms: BMSTelemetrySummary
    let title: String

    init(bms: BMSTelemetrySummary, title: String = "BMS 实时数据") {
        self.bms = bms
        self.title = title
    }

    var body: some View {
        Section(title) {
            if bms.hasFault {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(faultDisplayText)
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
                    Text(capacityDisplayText)
                        .font(.subheadline.monospacedDigit())
                }
            }

            if bms.cycleCount != nil || bms.sohPercent != nil {
                LabeledContent("循环 / 健康度") {
                    Text(cycleSOHDisplayText)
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
                LabeledContent("保护板温度") {
                    Text(String(format: "%.1f °C", mosTemp))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(mosTemp >= 70.0 ? Color.red : Color(.label))
                }
            }

            if bms.chargeMosfetOn != nil || bms.dischargeMosfetOn != nil || bms.balancingActive != nil {
                LabeledContent("保护板状态") {
                    Text(switchStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var faultDisplayText: String {
        if let summary = bms.faultSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        return String(format: "保护告警 (0x%llX)", bms.faultCode)
    }

    private var capacityDisplayText: String {
        let rem = bms.remainingCapacityAh.map { String(format: "%.1f", $0) } ?? "--"
        let design = bms.designCapacityAh.map { String(format: "%.1f", $0) } ?? "--"
        return "\(rem) / \(design) Ah"
    }

    private var cycleSOHDisplayText: String {
        var parts: [String] = []
        if let cycles = bms.cycleCount {
            parts.append("\(cycles) 次")
        }
        if let soh = bms.sohPercent {
            parts.append(String(format: "SOH %.0f%%", soh))
        }
        return parts.joined(separator: " · ")
    }

    private var switchStatusText: String {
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
}

// MARK: - 高级 / 专家模式（原始参数）

/// 默认折叠的原始参数编辑区：仅在客服或开发人员指导时使用，普通用户看不到。
struct PluginExpertJSONSection: View {
    @ObservedObject var garageVM: GarageViewModel
    let pluginID: String

    @State private var jsonText: String = ""
    @State private var feedback: String?
    @State private var isExpanded = false

    var body: some View {
        Section {
            DisclosureGroup("高级 / 专家模式（原始参数）", isExpanded: $isExpanded) {
                TextEditor(text: $jsonText)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 160)
                    .onChange(of: jsonText) { _ in
                        feedback = nil
                    }

                if let errorText = validationErrorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let feedback {
                    Label(feedback, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                HStack(spacing: 10) {
                    Button("保存参数") {
                        save()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isJSONValid)

                    Button("恢复默认", role: .destructive) {
                        reset()
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }
        } footer: {
            Text("仅在客服或开发人员指导时使用；普通用户无需修改此处内容。")
        }
        .onAppear {
            reload()
        }
    }

    private var validationResult: Result<Data, Error> {
        garageVM.validatePluginConfigJSON(jsonText)
    }

    private var isJSONValid: Bool {
        if case .success = validationResult { return true }
        return false
    }

    private var validationErrorText: String? {
        if case .failure(let error) = validationResult {
            return error.localizedDescription
        }
        return nil
    }

    private func reload() {
        jsonText = garageVM.pluginConfigJSONText(for: pluginID)
        feedback = nil
    }

    private func save() {
        do {
            try garageVM.savePluginConfigJSON(jsonText, for: pluginID)
            jsonText = garageVM.pluginConfigJSONText(for: pluginID)
            feedback = "参数已保存"
            AppHaptics.notify(.success)
        } catch {
            feedback = nil
            AppHaptics.notify(.error)
        }
    }

    private func reset() {
        garageVM.resetPluginConfigToDefault(for: pluginID)
        jsonText = garageVM.pluginConfigJSONText(for: pluginID)
        feedback = "已恢复默认参数"
        AppHaptics.notify(.warning)
    }
}
