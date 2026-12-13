import ERideDomain
import PluginControllerAPT
import SwiftUI
import UIKit

/// 统一电机控制器配置与实时遥测页（Slot 3，服务全部外接控制器插件，零裸 JSON、按钮直达）。
struct ControllerSlotSheetView: View {
    private enum WheelSizePreset: String, CaseIterable, Identifiable {
        case inch10 = "10"
        case inch12 = "12"
        case inch14 = "14"
        case inch16 = "16"
        case inch17 = "17"

        var id: String { rawValue }
        var label: String { "\(rawValue) 寸" }

        var circumferenceMeters: Double {
            switch self {
            case .inch10: return 1.31
            case .inch12: return 1.42
            case .inch14: return 1.57
            case .inch16: return 1.73
            case .inch17: return 1.82
            }
        }

        static func matching(circumferenceMeters: Double) -> WheelSizePreset? {
            allCases.first { abs($0.circumferenceMeters - circumferenceMeters) <= 0.025 }
        }
    }

    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @ObservedObject var calibrationVM: CalibrationViewModel
    @Environment(\.dismiss) private var dismiss
    let isPushed: Bool

    @State private var showBLEScanner = false
    @State private var showCalibration = false
    @State private var showRawFrame = false
    @State private var passwordDraft: String = ""
    @State private var passwordFeedback: String?
    @State private var passwordFeedbackIsError = false
    @State private var calibrationFeedback: String?

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        calibrationVM: CalibrationViewModel,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.calibrationVM = calibrationVM
        self.isPushed = isPushed
    }

    private var capabilities: ControllerCapabilityProfile {
        garageVM.activeControllerCapabilities
    }

    private var calibration: CalibrationSpec {
        garageVM.activeProfile?.calibration ?? CalibrationSpec()
    }

    private var controllerDisplayName: String {
        garageVM.activeControllerDescriptor?.displayName ?? "电机控制器"
    }

    private var boundDeviceName: String {
        garageVM.boundPeripheralName(for: .controller)
    }

    private var hasBoundDevice: Bool {
        garageVM.boundPeripheralID(for: .controller) != nil || !boundDeviceName.isEmpty
    }

    private var isDisconnectedOrIdle: Bool {
        switch garageVM.controllerState {
        case .idle, .bluetoothUnavailable, .failed:
            return true
        case .scanning, .connecting, .connected, .reconnecting, .awaitingPowerOn:
            return false
        }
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
            connectionSection
            commonSettingsSection
            calibrationSection
            liveTelemetrySection
        }
        .navigationTitle(controllerDisplayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showBLEScanner) {
            BLEScannerSheetView(
                garageVM: garageVM,
                telemetryVM: telemetryVM,
                slot: .controller,
                isPushed: false
            )
        }
        .sheet(isPresented: $showCalibration) {
            CalibrationSheetView(
                calibrationVM: calibrationVM,
                telemetryVM: telemetryVM,
                garageVM: garageVM,
                isPushed: false
            )
        }
    }

    // MARK: - Section 1: 一键连接与配对

    private var connectionSection: some View {
        Section {
            connectionStatusRow
            scanAndBindButton
            boundDeviceRow
            autoConnectToggleRow
        } header: {
            Text("一键连接与配对")
        } footer: {
            Text(connectionFooterText)
        }
    }

    private var connectionStatusRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(controllerDotColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(garageVM.controllerState.statusText)
                    .font(.subheadline.bold())
                if let summary = garageVM.activeControllerDescriptor?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button(isDisconnectedOrIdle ? "开始连接" : "断开") {
                AppHaptics.impact(.light)
                garageVM.toggleSlotConnection(slot: .controller)
            }
            .buttonStyle(.borderedProminent)
            .tint(isDisconnectedOrIdle ? .cyan : .red)
            .controlSize(.small)
        }
    }

    private var scanAndBindButton: some View {
        Button {
            AppHaptics.selection()
            showBLEScanner = true
        } label: {
            HStack {
                Image(systemName: "dot.radiowaves.left.and.right")
                Text(hasBoundDevice ? "重新扫描并更换控制器" : "扫描并绑定控制器")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private var boundDeviceRow: some View {
        if hasBoundDevice {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已绑定控制器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(boundDeviceName.isEmpty ? "已记住蓝牙设备" : boundDeviceName)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                Button("更换") {
                    AppHaptics.selection()
                    showBLEScanner = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("忘记", role: .destructive) {
                    AppHaptics.notify(.warning)
                    garageVM.forgetBoundPeripheral(slot: .controller)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            LabeledContent("已绑定控制器", value: "未绑定")
        }
    }

    private var autoConnectToggleRow: some View {
        Toggle("打开 App 自动连接", isOn: Binding(
            get: { garageVM.controllerAutoConnectEnabled },
            set: { garageVM.setControllerAutoConnect($0) }
        ))
    }

    private var connectionFooterText: String {
        if capabilities.usesRandomAddressPerBoot {
            return "严格只读实时遥测，绝不修改控制器配置。部分控制器重新通电后会更换蓝牙地址，绑定一次后系统将按名称自动重连。"
        }
        return "严格只读实时遥测，绝不修改控制器配置。点击上方「扫描并绑定控制器」即可快速配对。"
    }

    // MARK: - Section 2: 常用设置

    private var commonSettingsSection: some View {
        Section {
            if capabilities.passwordPolicy != .none {
                passwordSettingsRows
            }

            Toggle(isOn: Binding(
                get: { garageVM.controllerAlwaysPowered },
                set: { garageVM.setControllerAlwaysPowered($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("常电控制器模式")
                    Text("熄火不断蓝牙电源时，改按转速活跃度判断骑行与停车")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if capabilities.supportsAdaptivePolling {
                adaptivePollingRows
            }

            if capabilities.supportsProtocolModeSelection, let aptMode = garageVM.controllerAPTProtocolMode {
                aptProtocolModePicker(currentMode: aptMode)
            }

            if let keepalive = garageVM.controllerFarDriverKeepalive {
                Toggle(isOn: Binding(
                    get: { keepalive },
                    set: { garageVM.setControllerFarDriverKeepalive($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("连接保活查询")
                        Text("默认关闭即可；仅部分模块长时间无回帧时开启")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("常用设置")
        }
    }

    @ViewBuilder
    private var passwordSettingsRows: some View {
        let policy = capabilities.passwordPolicy
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("连接密码（可选）")
                Text(policy.inputHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            SecureField("留空表示无密码", text: $passwordDraft)
                .multilineTextAlignment(.trailing)
                .keyboardType(policy == .numeric6Digits ? .numberPad : .asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(width: 118)
                .font(.body.monospacedDigit())
                .onChange(of: passwordDraft) { newVal in
                    let limit = policy.maxLength > 0 ? policy.maxLength : 16
                    if newVal.count > limit {
                        passwordDraft = String(newVal.prefix(limit))
                    }
                }
        }

        HStack(spacing: 10) {
            Button("保存密码") {
                savePasswordAction()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            if garageVM.hasSavedControllerPassword {
                Button("清除密码", role: .destructive) {
                    clearPasswordAction()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
                Label("已加密保存", systemImage: "lock.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }

        if let passwordFeedback, !passwordFeedback.isEmpty {
            Text(passwordFeedback)
                .font(.caption)
                .foregroundStyle(passwordFeedbackIsError ? .red : .green)
        }
    }

    @ViewBuilder
    private var adaptivePollingRows: some View {
        let polling = garageVM.controllerAdaptivePollingConfig
        Toggle("动态读取频率（行驶高频 / 停车省电）", isOn: Binding(
            get: { polling.enabled },
            set: { garageVM.updateControllerAdaptivePolling(enabled: $0, intervalMs: polling.intervalMs) }
        ))

        if !polling.enabled {
            Stepper(
                "固定读取间隔：\(polling.intervalMs) ms",
                value: Binding(
                    get: { polling.intervalMs },
                    set: { garageVM.updateControllerAdaptivePolling(enabled: false, intervalMs: $0) }
                ),
                in: 100...1000,
                step: 50
            )
        }
    }

    private func aptProtocolModePicker(currentMode: APTProtocolMode) -> some View {
        Picker("协议识别模式", selection: Binding(
            get: { currentMode },
            set: { garageVM.setControllerAPTProtocolMode($0) }
        )) {
            Text("自动识别（推荐）").tag(APTProtocolMode.auto)
            Text("新版 A8 协议").tag(APTProtocolMode.a8)
            Text("旧版协议").tag(APTProtocolMode.legacy)
            Text("AUSI 定制版").tag(APTProtocolMode.ausi)
        }
    }

    // MARK: - Section 3: 车速与参数校准

    private var calibrationSection: some View {
        Section {
            if capabilities.supportsAutoParamSync {
                autoSyncRows
            }

            if capabilities.usesWheelGeometryForSpeed {
                wheelGeometryRows
            } else {
                Text("当前控制器直接上报车速，无需填写轮径、极对数或传动比。如表显与 GPS 存在偏差，可直接调节下方车速微调比例。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if capabilities.supportsSpeedCalibrationFactor {
                speedFactorRows
            }

            if let calibrationFeedback, !calibrationFeedback.isEmpty {
                Text(calibrationFeedback)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        } header: {
            Text("车速与参数校准")
        }
    }

    @ViewBuilder
    private var autoSyncRows: some View {
        Toggle(isOn: Binding(
            get: { calibration.autoSyncParamsEnabled },
            set: { enabled in
                garageVM.updateControllerCalibration { $0.autoSyncParamsEnabled = enabled }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("自动读取控制器参数")
                Text("连上后自动读取轮胎周长、极对数与传动比，手动修改后不会被覆盖")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        let summaryText = resolvedAutoSyncSummary
        if let summaryText, !summaryText.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("已自动同步：\(summaryText)")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }

        if garageVM.controllerState.isConnected {
            Button {
                AppHaptics.selection()
                garageVM.requestReSyncControllerAutoParams()
                calibrationFeedback = "已请求重新读取控制器参数"
            } label: {
                Label("重新读取控制器参数", systemImage: "arrow.triangle.2.circlepath")
            }
        }
    }

    private var resolvedAutoSyncSummary: String? {
        if let saved = calibration.lastAutoSyncedSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        if let live = telemetryVM.snapshot.controllerSummary?.autoSyncedSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !live.isEmpty {
            return live
        }
        return nil
    }

    @ViewBuilder
    private var wheelGeometryRows: some View {
        wheelPresetBar
        wheelCircumferenceRow
        gearRatioRow
        if capabilities.usesPolePairsForSpeed {
            polePairsRow
        }
        Button {
            AppHaptics.selection()
            showCalibration = true
        } label: {
            Label("GPS 骑行校准 / 100m 直线标定", systemImage: "tuningfork")
        }
    }

    private var wheelPresetBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("常用轮径快捷选择")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(WheelSizePreset.allCases) { preset in
                        let isSelected = WheelSizePreset.matching(circumferenceMeters: calibration.circumferenceMeters) == preset
                        Button {
                            AppHaptics.selection()
                            garageVM.updateControllerCalibration { cal in
                                cal.previousCircumferenceMeters = cal.circumferenceMeters
                                cal.circumferenceMeters = preset.circumferenceMeters
                                cal.manualOverrideCircumference = true
                                cal.lastCalibrationSummary = "轮径快捷选择（\(preset.label) · \(String(format: "%.2f m", preset.circumferenceMeters))）"
                            }
                            calibrationFeedback = "已设为 \(preset.label)（轮胎周长 \(String(format: "%.2f m", preset.circumferenceMeters))）"
                        } label: {
                            Text(preset.label)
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

    private var wheelCircumferenceRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("轮胎周长")
                Spacer()
                Text(String(format: "%.3f m", calibration.circumferenceMeters))
                    .font(.subheadline.bold().monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
            Slider(
                value: Binding(
                    get: { max(0.40, min(2.50, calibration.circumferenceMeters)) },
                    set: { val in
                        garageVM.updateControllerCalibration { cal in
                            cal.circumferenceMeters = max(0.20, min(3.50, val))
                            cal.manualOverrideCircumference = true
                            cal.lastCalibrationSummary = String(format: "手动微调 (%.3f m)", cal.circumferenceMeters)
                        }
                    }
                ),
                in: 0.40...2.50,
                step: 0.005
            )
        }
    }

    private var gearRatioRow: some View {
        Stepper(
            value: Binding(
                get: { calibration.gearRatio },
                set: { val in
                    let rounded = (val * 10.0).rounded() / 10.0
                    garageVM.updateControllerCalibration { cal in
                        cal.gearRatio = max(0.2, min(20.0, rounded))
                        cal.manualOverrideGearRatio = true
                    }
                }
            ),
            in: 0.2...20.0,
            step: 0.1
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "传动比：%.1f", calibration.gearRatio))
                Text("轮毂直驱保持 1.0，中置电机按减速比调整")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var polePairsRow: some View {
        Stepper(
            "电机极对数：\(calibration.polePairs)",
            value: Binding(
                get: { calibration.polePairs },
                set: { val in
                    garageVM.updateControllerCalibration { cal in
                        cal.polePairs = max(1, min(64, val))
                        cal.manualOverridePolePairs = true
                    }
                }
            ),
            in: 1...64,
            step: 1
        )
    }

    private var speedFactorRows: some View {
        let rawFactor = calibration.speedCalibrationFactor
        let clampedFactor = rawFactor.isFinite ? max(0.70, min(1.30, rawFactor)) : 1.0
        let pctValue = Int((clampedFactor * 100.0).rounded())
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("车速微调比例")
                Spacer()
                Text("\(pctValue)%")
                    .font(.subheadline.bold().monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                if pctValue != 100 {
                    Button("恢复 100%") {
                        AppHaptics.selection()
                        garageVM.updateControllerCalibration { $0.speedCalibrationFactor = 1.0 }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Slider(
                value: Binding(
                    get: { clampedFactor },
                    set: { val in
                        let rounded = (val * 100.0).rounded() / 100.0
                        garageVM.updateControllerCalibration {
                            $0.speedCalibrationFactor = max(0.70, min(1.30, rounded))
                        }
                    }
                ),
                in: 0.70...1.30,
                step: 0.01
            )
        }
    }

    // MARK: - Section 4: 实时数据

    private var liveTelemetrySection: some View {
        let snap = telemetryVM.snapshot
        let summary = snap.controllerSummary
        return Section("实时数据") {
            if let summary, summary.hasFault {
                faultBannerRow(summary.faultSummary ?? "检测到控制器故障告警")
            } else if let flags = snap.controllerFaultFlags, flags != 0 {
                faultBannerRow(String(format: "控制器故障码 0x%08X", flags))
            }

            controllerIdentityRows(summary)
            controllerCoreMetricRows(snap)
            controllerThermalAndStatusRows(snap: snap, summary: summary)
            controllerLinkStatRows(summary)

            if let hex = summary?.rawFrameHex, !hex.isEmpty {
                rawFrameDisclosure(hex)
            }
        }
    }

    private func faultBannerRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func controllerIdentityRows(_ summary: ControllerTelemetrySummary?) -> some View {
        if let label = summary?.protocolLabel, !label.isEmpty {
            LabeledContent("当前协议", value: label)
        }
        if let model = summary?.controllerModel, !model.isEmpty {
            let fwSuffix = summary?.firmwareVersion.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            LabeledContent("控制器型号", value: "\(model)\(fwSuffix)")
        } else if let fw = summary?.firmwareVersion, !fw.isEmpty {
            LabeledContent("固件版本", value: fw)
        }
    }

    @ViewBuilder
    private func controllerCoreMetricRows(_ snap: UnifiedRideSnapshot) -> some View {
        LabeledContent("当前车速", value: snap.speedKmh.map { String(format: "%.1f km/h", $0) } ?? "--")
        LabeledContent("电机转速", value: snap.motorRPM.map { "\($0) rpm" } ?? "--")
        LabeledContent("实时功率", value: snap.powerWatts.map { String(format: "%.0f W", $0) } ?? "--")
        LabeledContent("母线电压", value: snap.busVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--")
        LabeledContent("母线电流", value: snap.lineCurrentAmps.map { String(format: "%+.1f A", $0) } ?? "--")
        if let phaseA = snap.phaseCurrentAmps {
            LabeledContent("相电流", value: String(format: "%.1f A", phaseA))
        }
    }

    @ViewBuilder
    private func controllerThermalAndStatusRows(
        snap: UnifiedRideSnapshot,
        summary: ControllerTelemetrySummary?
    ) -> some View {
        if let ecuTemp = snap.controllerTempC {
            LabeledContent("控制器温度", value: String(format: "%.0f °C", ecuTemp))
        }
        if let motorTemp = snap.motorTempC {
            LabeledContent("电机温度", value: String(format: "%.0f °C", motorTemp))
        }
        if let gear = snap.controllerGear {
            LabeledContent("档位", value: "\(gear) 档")
        }
        if let brake = summary?.brakeActive {
            LabeledContent("刹车状态", value: brake ? "刹车中" : "正常")
        }
        if let throttle = summary?.throttleDisplayText, !throttle.isEmpty {
            LabeledContent("转把开度", value: throttle)
        }
    }

    @ViewBuilder
    private func controllerLinkStatRows(_ summary: ControllerTelemetrySummary?) -> some View {
        let stats = telemetryVM.controllerStats
        let validCount = max(stats.valid, summary?.validFrames ?? 0)
        let errorCount = max(stats.badCRC, summary?.checksumErrors ?? 0)
        LabeledContent("接收频率", value: String(format: "%.1f Hz", stats.hz))
        LabeledContent("有效 / 异常帧", value: "\(validCount) / \(errorCount)")
    }

    private func rawFrameDisclosure(_ hex: String) -> some View {
        DisclosureGroup("原始数据帧 (Hex)", isExpanded: $showRawFrame) {
            HStack {
                Spacer()
                Button("复制") {
                    UIPasteboard.general.string = hex
                }
                .font(.caption2)
            }
            Text(hex)
                .font(.caption2.monospaced())
                .foregroundStyle(Color.accentColor)
                .textSelection(.enabled)
        }
        .font(.caption)
    }

    // MARK: - Helpers

    private func savePasswordAction() {
        let trimmed = passwordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let policy = capabilities.passwordPolicy
        guard policy.isValid(trimmed) else {
            passwordFeedback = policy.inputHint
            passwordFeedbackIsError = true
            AppHaptics.notify(.error)
            return
        }
        do {
            try garageVM.saveControllerPassword(trimmed)
            passwordDraft = ""
            passwordFeedback = trimmed.isEmpty ? "已清除控制器连接密码" : "已加密保存连接密码"
            passwordFeedbackIsError = false
            AppHaptics.notify(.success)
        } catch {
            passwordFeedback = error.localizedDescription
            passwordFeedbackIsError = true
            AppHaptics.notify(.error)
        }
    }

    private func clearPasswordAction() {
        do {
            try garageVM.saveControllerPassword("")
            passwordDraft = ""
            passwordFeedback = "已清除控制器连接密码"
            passwordFeedbackIsError = false
            AppHaptics.selection()
        } catch {
            passwordFeedback = error.localizedDescription
            passwordFeedbackIsError = true
        }
    }

    private var controllerDotColor: Color {
        switch garageVM.controllerState {
        case .connected: return .green
        case .awaitingPowerOn: return .cyan
        case .scanning, .connecting, .reconnecting: return .orange
        case .idle, .bluetoothUnavailable, .failed: return .secondary
        }
    }
}
