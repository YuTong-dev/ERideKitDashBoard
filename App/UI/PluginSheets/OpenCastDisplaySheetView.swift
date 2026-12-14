import ERideDomain
import PluginDisplayOpenCast
import SwiftUI

/// OpenCast 网页 / WebSocket 投屏设置页（槽位 2）：屏幕规格点选 + 画质与流畅度 + 实时推流状态。
struct OpenCastDisplaySheetView: View {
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

    private var config: OpenCastDisplayConfig {
        guard let profile = garageVM.activeProfile else { return OpenCastDisplayConfig() }
        return OpenCastDisplayConfig.decode(from: profile, pluginID: OpenCastDisplayPlugin.pluginID)
    }

    private var isCustomSize: Bool {
        config.customScreenProfile != nil || (config.customWidth != nil && config.customHeight != nil)
    }

    private var screenChoices: [PluginChoice] {
        OpenCastScreenProfiles.allPresets.map { PluginChoice(id: $0.id, label: $0.displayName) }
    }

    private static let fpsChoices: [PluginChoice] = [
        PluginChoice(value: 10, label: "10 帧"),
        PluginChoice(value: 15, label: "15 帧"),
        PluginChoice(value: 20, label: "20 帧"),
        PluginChoice(value: 25, label: "25 帧"),
        PluginChoice(value: 30, label: "30 帧")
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
            PluginAdvancedSection(footer: "一般无需修改；仅在端口被占用或需要指定接收设备时调整。") {
                Stepper(
                    "服务端口：\(config.port)",
                    value: Binding(
                        get: { Int(config.port) },
                        set: { newValue in
                            guard let port = UInt16(exactly: newValue) else { return }
                            update { $0.port = port }
                        }
                    ),
                    in: 1024 ... 65535,
                    step: 1
                )

                HStack {
                    Text("自定义接收地址")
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
            }
            PluginDisplayLiveSection(telemetryVM: telemetryVM)
            PluginExpertJSONSection(garageVM: garageVM, pluginID: OpenCastDisplayPlugin.pluginID)
        }
        .navigationTitle("OpenCast 投屏")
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

    // MARK: - 屏幕规格

    private var screenSection: some View {
        Section {
            PluginChoiceRow(
                title: "仪表型号",
                options: screenChoices,
                selectedID: isCustomSize ? "" : config.screenProfileID,
                onSelect: { id in
                    update {
                        $0.screenProfileID = id
                        $0.customWidth = nil
                        $0.customHeight = nil
                        $0.customScreenProfile = nil
                    }
                }
            )

            Toggle(isOn: Binding(
                get: { isCustomSize },
                set: { enabled in
                    let current = config.resolvedScreenProfile
                    update { cfg in
                        if enabled {
                            cfg.customScreenProfile = nil
                            cfg.customWidth = current.width
                            cfg.customHeight = current.height
                        } else {
                            cfg.customWidth = nil
                            cfg.customHeight = nil
                            cfg.customScreenProfile = nil
                        }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义屏幕尺寸")
                    Text("列表中没有你的仪表时打开")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if isCustomSize {
                Stepper(
                    "宽度：\(config.resolvedScreenProfile.width)",
                    value: Binding(
                        get: { config.resolvedScreenProfile.width },
                        set: { value in update { $0.customWidth = value } }
                    ),
                    in: 240 ... 3840,
                    step: 16
                )
                Stepper(
                    "高度：\(config.resolvedScreenProfile.height)",
                    value: Binding(
                        get: { config.resolvedScreenProfile.height },
                        set: { value in update { $0.customHeight = value } }
                    ),
                    in: 240 ... 3840,
                    step: 16
                )
            }

            LabeledContent("画面分辨率") {
                Text("\(config.resolvedScreenProfile.width) × \(config.resolvedScreenProfile.height)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("投屏屏幕")
        } footer: {
            Text("选择与接收端一致的屏幕规格，画面会自动适配。")
        }
    }

    // MARK: - 投屏参数

    private var streamSection: some View {
        Section {
            PluginPresetChips(
                title: "画面流畅度",
                options: Self.fpsChoices,
                selectedID: String(config.targetFPS),
                onSelect: { id in
                    guard let fps = Int(id) else { return }
                    update { $0.targetFPS = fps }
                }
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("画质")
                    Spacer()
                    Text(qualityLabel)
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.accentColor)
                }
                Slider(
                    value: Binding(
                        get: { config.jpegQuality },
                        set: { value in
                            let rounded = (value * 100.0).rounded() / 100.0
                            update { $0.jpegQuality = rounded }
                        }
                    ),
                    in: 0.2 ... 0.95,
                    step: 0.05
                )
                Text("向左更流畅省流量，向右更清晰。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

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
        }
    }

    // MARK: - Helpers

    private var qualityLabel: String {
        let q = config.jpegQuality
        if q < 0.45 { return "流畅" }
        if q < 0.7 { return "均衡" }
        return "清晰"
    }

    private func update(_ transform: @escaping (inout OpenCastDisplayConfig) -> Void) {
        garageVM.updatePluginConfig(transform, for: OpenCastDisplayConfig(), pluginID: OpenCastDisplayPlugin.pluginID)
    }
}
