import ERideDomain
import PluginDisplayZeeho
import SwiftUI

/// 极核 PXC 仪表投屏设置页（槽位 2）：屏幕型号点选 + 投屏参数 + 实时推流状态，端口等收进高级选项。
struct ZeehoDisplaySheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    let isPushed: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var ipText: String = ""

    init(garageVM: GarageViewModel, telemetryVM: TelemetryViewModel, isPushed: Bool = false) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.isPushed = isPushed
    }

    private var config: ZeehoDisplayConfig {
        guard let profile = garageVM.activeProfile else { return ZeehoDisplayConfig() }
        return ZeehoDisplayConfig.decode(from: profile, pluginID: ZeehoDisplayPlugin.pluginID)
    }

    private var screenChoices: [PluginChoice] {
        ZeehoScreenProfiles.allPresets.map { PluginChoice(id: $0.id, label: $0.displayName) }
    }

    private static let fpsChoices: [PluginChoice] = [
        PluginChoice(value: 10, label: "10 帧"),
        PluginChoice(value: 15, label: "15 帧"),
        PluginChoice(value: 20, label: "20 帧"),
        PluginChoice(value: 25, label: "25 帧"),
        PluginChoice(value: 30, label: "30 帧")
    ]

    private static let qualityChoices: [PluginChoice] = [
        PluginChoice(value: 800_000, label: "省流量"),
        PluginChoice(value: 1_500_000, label: "标准"),
        PluginChoice(value: 2_500_000, label: "高清"),
        PluginChoice(value: 3_500_000, label: "超清")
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
            screenSection
            streamSection
            PluginAdvancedSection(footer: "一般无需修改；仅在仪表固件变更或端口被占用时调整。") {
                portStepper(
                    title: "发现端口",
                    value: config.probePort,
                    onChange: { value in update { $0.probePort = value } }
                )
                portStepper(
                    title: "画面端口",
                    value: config.streamPort,
                    onChange: { value in update { $0.streamPort = value } }
                )
                portStepper(
                    title: "控制端口",
                    value: config.auxControlPort,
                    onChange: { value in update { $0.auxControlPort = value } }
                )
                portStepper(
                    title: "状态端口",
                    value: config.auxStatusPort,
                    onChange: { value in update { $0.auxStatusPort = value } }
                )
            }
            PluginDisplayLiveSection(telemetryVM: telemetryVM)
            PluginExpertJSONSection(garageVM: garageVM, pluginID: ZeehoDisplayPlugin.pluginID)
        }
        .navigationTitle("极核仪表投屏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            ipText = config.targetIPOverride ?? ""
        }
    }

    // MARK: - 屏幕型号

    private var screenSection: some View {
        Section {
            PluginChoiceRow(
                title: "仪表型号",
                options: screenChoices,
                selectedID: config.resolvedScreenProfile.id,
                onSelect: { id in
                    guard let preset = ZeehoScreenProfiles.allPresets.first(where: { $0.id == id }) else { return }
                    update {
                        $0.screenProfileID = preset.id
                        $0.targetFPS = min(30, preset.maxFps)
                        $0.preferredBitrateBps = preset.preferredBitrateBps
                    }
                }
            )

            LabeledContent("画面分辨率") {
                Text("\(config.resolvedScreenProfile.width) × \(config.resolvedScreenProfile.height)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("投屏屏幕")
        } footer: {
            Text("选择与车上仪表一致的型号即可；分辨率会自动匹配。")
        }
    }

    // MARK: - 投屏参数

    private var streamSection: some View {
        Section {
            HStack {
                Text("自定义仪表地址")
                Spacer()
                TextField("自动匹配", text: $ipText)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: ipText) { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            update { $0.targetIPOverride = nil }
                        } else if LocalNetworkContext.isValidIPv4(trimmed) {
                            update { $0.targetIPOverride = trimmed }
                        }
                    }
            }

            PluginPresetChips(
                title: "画面流畅度",
                options: Self.fpsChoices,
                selectedID: String(config.targetFPS),
                onSelect: { id in
                    guard let fps = Int(id) else { return }
                    update { $0.targetFPS = fps }
                }
            )

            PluginPresetChips(
                title: "画质",
                options: Self.qualityChoices,
                selectedID: String(config.preferredBitrateBps),
                onSelect: { id in
                    guard let bps = Int(id) else { return }
                    update { $0.preferredBitrateBps = bps }
                }
            )

            Toggle(isOn: Binding(
                get: { config.idleFrameGateEnabled },
                set: { value in update { $0.idleFrameGateEnabled = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("停车自动降帧")
                    Text("停车时降低刷新，避免画面延迟")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { config.preferJPEG },
                set: { value in update { $0.preferJPEG = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("兼容模式")
                    Text("画面偶发卡顿或花屏时打开")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { config.allowReusePort },
                set: { value in update { $0.allowReusePort = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许端口抢占")
                    Text("同端口被其他程序占用时仍可投屏")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("投屏参数")
        } footer: {
            Text("仪表地址留空时自动匹配手机热点网段。")
        }
    }

    // MARK: - Helpers

    private func portStepper(title: String, value: UInt16, onChange: @escaping (UInt16) -> Void) -> some View {
        Stepper(
            "\(title)：\(value)",
            value: Binding(
                get: { Int(value) },
                set: { newValue in
                    guard let port = UInt16(exactly: newValue) else { return }
                    onChange(port)
                }
            ),
            in: 1024 ... 65535,
            step: 1
        )
    }

    private func update(_ transform: @escaping (inout ZeehoDisplayConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: ZeehoDisplayConfig(), pluginID: ZeehoDisplayPlugin.pluginID)
    }
}
