import ERideCore
import ERideDomain
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 纯全局 App 偏好设置页：
/// 仅管理外观、归档本地通知、后台保活与定位/IMU、HTTP 网页预览与脱敏诊断日志；
/// 所有车辆硬件配置归属于「车库」Tab。
struct SettingsSheetView: View {
    @ObservedObject var sessionVM: SessionViewModel
    let telemetryVM: TelemetryViewModel
    let navigationVM: NavigationViewModel
    let historyVM: HistoryViewModel
    @Environment(\.dismiss) private var dismiss

    let isEmbeddedInTab: Bool

    @State private var portText: String = "8080"

    init(
        sessionVM: SessionViewModel,
        telemetryVM: TelemetryViewModel,
        navigationVM: NavigationViewModel,
        historyVM: HistoryViewModel,
        isEmbeddedInTab: Bool = false
    ) {
        self.sessionVM = sessionVM
        self.telemetryVM = telemetryVM
        self.navigationVM = navigationVM
        self.historyVM = historyVM
        self.isEmbeddedInTab = isEmbeddedInTab
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("显示外观", selection: Binding(
                        get: { sessionVM.appearanceMode },
                        set: { sessionVM.setAppearanceMode($0) }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("有效行程归档通知", isOn: Binding(
                        get: { sessionVM.archiveNotificationEnabled },
                        set: { sessionVM.setArchiveNotificationEnabled($0) }
                    ))
                    Toggle("锁屏与后台保持运行", isOn: Binding(
                        get: { sessionVM.keepAliveEnabled },
                        set: { sessionVM.setKeepAliveEnabled($0) }
                    ))
                    Toggle("硬件断连时启用 GPS 兜底测速", isOn: Binding(
                        get: { sessionVM.gpsFallbackEnabled },
                        set: { sessionVM.setGPSFallbackEnabled($0) }
                    ))
                } header: {
                    Text("行程与后台运行")
                } footer: {
                    Text("仅在真正归档有效行程时发送一条本地通知；被五态防误触丢弃的原地擦车或短碎片严格 0 通知。")
                }

                Section("手机传感器与定位权限") {
                    Button("校准手机水平姿态（IMU 零点）") {
                        AppHaptics.selection()
                        sessionVM.calibrateIMUZero()
                    }
                    Button("申请「始终允许」后台定位权限") {
                        sessionVM.requestAlwaysLocation()
                    }
                }

                SettingsWeatherSection(navigationVM: navigationVM)

                Section {
                    Toggle("开启本地网页预览", isOn: Binding(
                        get: { sessionVM.httpPreviewEnabled },
                        set: { sessionVM.setHTTPPreviewEnabled($0) }
                    ))

                    HStack {
                        Text("监听端口")
                        Spacer()
                        TextField("8080", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .onSubmit { applyPort() }
                        Button("应用") { applyPort() }
                            .font(.caption.bold())
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }

                    if let url = sessionVM.httpPreviewURLString {
                        HStack {
                            Text("访问地址")
                            Spacer()
                            Text(url)
                                .font(.caption.monospaced())
                                .foregroundStyle(Color.accentColor)
                                .textSelection(.enabled)
                        }
                        Button("复制预览地址") {
                            UIPasteboard.general.string = url
                            AppHaptics.notify(.success)
                            sessionVM.bannerNotice = "已复制局域网预览地址：\(url)"
                        }
                    }
                } header: {
                    Text("局域网 HTTP 预览控制台")
                } footer: {
                    Text("默认关闭以节省后台电量；同源控制台自动注入随机会话 Token，所有变更请求强制 POST + X-Ride-Token 鉴权。")
                }

                Section {
                    NavigationLink {
                        DiagnosticLogViewerView(historyVM: historyVM)
                    } label: {
                        LabeledContent("查看与导出脱敏运行日志", value: "自动留档 7 天")
                    }
                } header: {
                    Text("诊断与脱敏日志")
                } footer: {
                    Text("运行日志自动脱敏并按天落盘保存 7 天；重启 App 后仍可直接查看上次运行日志与历史归档，过期自动清理。")
                }

                Section("安全与开源许可") {
                    Text("• 蓝牙仅以只读或白名单开屏模式通信，不修改控制器动力或限速参数。\n• 配对凭证与导航 Key 仅保存在本机 Keychain，日志自动脱敏绝不上传。\n• 骑行中请专注路况，切勿低头操作手机。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    LabeledContent("版本", value: "ERideDash 1.0.0 (GPL-3.0-or-later)")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .onAppear {
                portText = "\(sessionVM.httpPreviewPort)"
            }
        }
    }

    private func applyPort() {
        guard let raw = UInt16(portText.trimmingCharacters(in: .whitespaces)),
              (1024...65535).contains(Int(raw)) else {
            portText = "\(sessionVM.httpPreviewPort)"
            return
        }
        sessionVM.setHTTPPreviewPort(raw)
        AppHaptics.selection()
    }
}

/// 隔离天气与高德 Key 状态的独立叶子区块，避免导航定位刷新引起整页设置重绘。
private struct SettingsWeatherSection: View {
    @ObservedObject var navigationVM: NavigationViewModel

    var body: some View {
        Section {
            Toggle("高德实时下雨 / 雨具提醒", isOn: Binding(
                get: { navigationVM.weatherAlertEnabled },
                set: { navigationVM.setWeatherAlertEnabled($0) }
            ))
            LabeledContent("当前天气状态") {
                weatherStatusText
            }
        } header: {
            Text("天气提醒")
        } footer: {
            Text("复用「导航」Tab 配置的高德 Web 服务 Key，每 15 分钟自动检查降水。")
        }
    }

    @ViewBuilder
    private var weatherStatusText: some View {
        let w = navigationVM.weatherReading
        if !navigationVM.amapKeyConfigured {
            Text("需先在「导航」配置高德 Key")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if w.hasData {
            let tempStr = w.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
            let alertTag = w.alertLevel >= .rainingNow
                ? "（降雨告警）"
                : (w.alertLevel == .rainLater ? "（雨具提醒）" : "")
            Text("\(w.conditionText)\(tempStr)\(alertTag)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(w.alertLevel > .none ? .orange : .secondary)
        } else {
            Text("等待定位后自动获取")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 惰性生成脱敏日志导出快照文件：仅在用户触发系统分享时异步落盘刷新并二次脱敏，
/// 避免在 SwiftUI 视图重绘时同步拼接大文本，并彻底隔离实时追加中的原始 `.log` 文件。
private struct SanitizedLogExportFile: Transferable {
    enum Source: Sendable {
        case recent
        case allArchives
        case day(String)
    }

    let filename: String
    let previewTitle: String
    let source: Source

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { item in
            let text: String
            switch item.source {
            case .recent:
                text = AppLogger.shared.exportText()
            case .allArchives:
                text = AppLogger.shared.exportAllArchivesText()
            case .day(let dateKey):
                text = AppLogger.shared.readArchiveText(dateKey: dateKey)
            }
            let exportDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("eridekit_log_exports", isDirectory: true)
            try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
            let safeName = (item.filename as NSString).lastPathComponent
            let outURL = exportDir.appendingPathComponent(safeName.isEmpty ? "ERideDash-logs.txt" : safeName)
            try Data(text.utf8).write(to: outURL, options: .atomic)
            return SentTransferredFile(outURL)
        }
    }
}

/// 独立脱敏诊断日志查看与 7 天归档导出页。
private struct DiagnosticLogViewerView: View {
    private enum ViewerTab: String, CaseIterable, Identifiable {
        case recent = "最近日志"
        case archives = "7 天归档"

        var id: String { rawValue }
    }

    @MainActor
    private static let entryTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    @ObservedObject var historyVM: HistoryViewModel
    @State private var selectedTab: ViewerTab = .recent
    @State private var copyToast: String?
    @State private var showClearRecentConfirm = false
    @State private var showClearArchivesConfirm = false
    @State private var isCopyingAllArchives = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("日志视图", selection: $selectedTab) {
                Text("最近日志").tag(ViewerTab.recent)
                Text("7 天归档 (\(historyVM.archivedDays.count))").tag(ViewerTab.archives)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if let copyToast {
                Text(copyToast)
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                    .padding(.vertical, 6)
            }

            if selectedTab == .recent {
                recentLogsContent
            } else {
                archivedDaysContent
            }
        }
        .navigationTitle("脱敏诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !historyVM.logEntries.isEmpty {
                        let recentExport = SanitizedLogExportFile(
                            filename: "ERideDash-logs-recent.txt",
                            previewTitle: "ERideDash-logs-recent.txt",
                            source: .recent
                        )
                        ShareLink(
                            item: recentExport,
                            subject: Text("ERideDash 最近脱敏诊断日志"),
                            preview: SharePreview(recentExport.previewTitle)
                        ) {
                            Label("导出最近日志 (.txt)", systemImage: "doc.text")
                        }
                    }
                    if !historyVM.archivedDays.isEmpty {
                        let mergedExport = SanitizedLogExportFile(
                            filename: "ERideDash-logs-7d.txt",
                            previewTitle: "ERideDash-logs-7d.txt",
                            source: .allArchives
                        )
                        ShareLink(
                            item: mergedExport,
                            subject: Text("ERideDash 7 天脱敏诊断日志归档"),
                            preview: SharePreview(mergedExport.previewTitle)
                        ) {
                            Label("导出 7 天合并归档 (.txt)", systemImage: "doc.plaintext")
                        }

                        let dailyExports = historyVM.archivedDays.map { day in
                            SanitizedLogExportFile(
                                filename: "eride-\(day.dateKey).log",
                                previewTitle: "eride-\(day.dateKey).log",
                                source: .day(day.dateKey)
                            )
                        }
                        ShareLink(
                            items: dailyExports,
                            subject: Text("ERideDash 7 天脱敏诊断日志归档"),
                            preview: { item in
                                SharePreview(item.previewTitle)
                            },
                            label: {
                                Label("导出全部 \(historyVM.archivedDays.count) 天日志文件", systemImage: "archivebox")
                            }
                        )
                    }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(historyVM.logEntries.isEmpty && historyVM.archivedDays.isEmpty)
            }
        }
        .onAppear {
            historyVM.refreshLogs()
        }
        .onChange(of: selectedTab) { _ in
            historyVM.refreshLogs()
        }
        .confirmationDialog("清空诊断日志", isPresented: $showClearRecentConfirm, titleVisibility: .visible) {
            Button("仅清空当前视图（保留 7 天归档）") {
                AppHaptics.notify(.warning)
                historyVM.clearLogs()
                copyToast = "已清空当前视图缓存，7 天归档文件已保留"
            }
            Button("清空当前视图及全部 7 天归档", role: .destructive) {
                AppHaptics.notify(.warning)
                historyVM.clearAllArchivedLogs()
                copyToast = "已清空全部运行日志与 7 天归档"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除本机诊断日志，不影响骑行记录或车辆配置。")
        }
        .confirmationDialog("清空全部 7 天日志归档？", isPresented: $showClearArchivesConfirm, titleVisibility: .visible) {
            Button("清空全部归档", role: .destructive) {
                AppHaptics.notify(.warning)
                historyVM.clearAllArchivedLogs()
                copyToast = "已清空全部 7 天日志归档"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除当前缓存与全部 7 天本地归档日志文件，不影响骑行记录。")
        }
    }

    @ViewBuilder
    private var recentLogsContent: some View {
        HStack {
            Button("复制全部") {
                UIPasteboard.general.string = historyVM.exportLogsText()
                AppHaptics.notify(.success)
                copyToast = "已复制最近脱敏日志（含上次启动留档）"
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(historyVM.logEntries.isEmpty)

            Button("刷新") {
                historyVM.refreshLogs()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Text("共 \(historyVM.logEntries.count) 条")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Button("清空", role: .destructive) {
                showClearRecentConfirm = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(historyVM.logEntries.isEmpty && historyVM.archivedDays.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)

        if historyVM.logEntries.isEmpty {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("暂无当前视图日志")
                    .font(.subheadline.bold())
                Text("重启前留档可在「7 天归档」中按天查看与导出")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            Spacer()
        } else {
            List(historyVM.logEntries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.category)
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(entry.category == "SESSION" ? Color.orange : Color.accentColor)
                        Spacer()
                        Text(Self.entryTimeFormatter.string(from: entry.timestamp))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.message)
                        .font(.caption.monospaced())
                        .foregroundStyle(entry.category == "SESSION" ? Color.orange : Color.primary)
                        .textSelection(.enabled)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private var archivedDaysContent: some View {
        HStack {
            Button(isCopyingAllArchives ? "复制中…" : "复制 7 天归档") {
                guard !isCopyingAllArchives else { return }
                isCopyingAllArchives = true
                Task {
                    let allText = await Task.detached(priority: .userInitiated) {
                        AppLogger.shared.exportAllArchivesText()
                    }.value
                    if allText.isEmpty {
                        copyToast = "暂无可复制的归档日志"
                    } else {
                        UIPasteboard.general.string = allText
                        AppHaptics.notify(.success)
                        copyToast = "已复制全部 \(historyVM.archivedDays.count) 天脱敏日志归档"
                    }
                    isCopyingAllArchives = false
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(historyVM.archivedDays.isEmpty || isCopyingAllArchives)

            Button("刷新") {
                historyVM.refreshLogs()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Text("共 \(Self.formattedBytes(historyVM.totalArchiveBytes))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Button("清空", role: .destructive) {
                showClearArchivesConfirm = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(historyVM.archivedDays.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)

        if historyVM.archivedDays.isEmpty {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "archivebox")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("暂无历史日志归档")
                    .font(.subheadline.bold())
                Text("运行日志自动脱敏落盘并保留最近 \(historyVM.archiveRetentionDays) 天")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            Spacer()
        } else {
            List {
                Section {
                    ForEach(historyVM.archivedDays) { day in
                        NavigationLink {
                            DiagnosticArchiveDayView(day: day)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(day.dateKey)
                                            .font(.subheadline.monospacedDigit().bold())
                                        if let badge = historyVM.dayDisplayBadge(for: day.dateKey) {
                                            Text(badge)
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.15))
                                                .foregroundStyle(Color.accentColor)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text("更新于 \(Self.entryTimeFormatter.string(from: day.modifiedAt))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Self.formattedBytes(day.byteSize))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let current = historyVM.archivedDays
                        let keys = offsets.compactMap { idx in
                            current.indices.contains(idx) ? current[idx].dateKey : nil
                        }
                        historyVM.deleteArchives(dateKeys: keys)
                    }
                } footer: {
                    Text("按自然日自动归档，超过 \(historyVM.archiveRetentionDays) 天的旧日志文件会自动清理；左滑可删除单日归档，点击可查看或导出 .log 文件。")
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private static func formattedBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(
            fromByteCount: Int64(min(bytes, UInt64(Int64.max))),
            countStyle: .file
        )
    }
}

private func isArchiveTimestampedHeaderLine(_ line: String) -> Bool {
    guard line.hasPrefix("["),
          let tsStart = line.index(line.startIndex, offsetBy: 1, limitedBy: line.endIndex),
          let tsEnd = line.index(tsStart, offsetBy: 23, limitedBy: line.endIndex),
          let sepEnd = line.index(tsEnd, offsetBy: 3, limitedBy: line.endIndex),
          line[tsEnd..<sepEnd] == "] [" else {
        return false
    }
    let bytes = Array(line[tsStart..<tsEnd].utf8)
    guard bytes.count == 23,
          bytes[4] == 45, bytes[7] == 45, bytes[10] == 32,
          bytes[13] == 58, bytes[16] == 58, bytes[19] == 46 else {
        return false
    }
    return true
}

/// 单日历史日志归档查看、复制与 `.log` 文件导出页。
private struct DiagnosticArchiveDayView: View {
    private struct ArchivePreviewEntry: Identifiable, Sendable {
        let id: Int
        let text: String
        let isSessionBanner: Bool
        let isNotice: Bool
    }

    private struct LoadedArchiveDay: Sendable {
        let fullText: String
        let byteSize: UInt64
        let totalLineCount: Int
        let totalEntryCount: Int
        let previewEntries: [ArchivePreviewEntry]
        let isPreviewTruncated: Bool
    }

    private static let maxPreviewEntries = 1000

    let day: LogArchiveDay

    @State private var fullText: String = ""
    @State private var displayedEntries: [ArchivePreviewEntry] = []
    @State private var totalLineCount: Int = 0
    @State private var totalEntryCount: Int = 0
    @State private var currentByteSize: UInt64 = 0
    @State private var hasLoaded: Bool = false
    @State private var isPreviewTruncated: Bool = false
    @State private var isLoading: Bool = true
    @State private var reloadToken: Int = 0
    @State private var copyToast: String?

    var body: some View {
        VStack(spacing: 0) {
            if let copyToast {
                Text(copyToast)
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                    .padding(.vertical, 6)
            }

            HStack {
                Button("复制当天日志") {
                    UIPasteboard.general.string = fullText
                    AppHaptics.notify(.success)
                    copyToast = "已复制 \(day.dateKey) 完整脱敏日志（\(totalLineCount) 行）"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading || fullText.isEmpty)

                Button("刷新") {
                    reloadToken += 1
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading)

                Spacer()

                Text("\(totalEntryCount) 条 · \(Self.formattedBytes(hasLoaded ? currentByteSize : day.byteSize))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if isPreviewTruncated {
                Text("屏幕预览最新 \(Self.maxPreviewEntries) 条（共 \(totalEntryCount) 条 / \(totalLineCount) 行）；点击「复制当天日志」或右上角可导出完整 .log 文件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }

            if isLoading {
                Spacer()
                ProgressView("正在读取归档日志…")
                Spacer()
            } else if displayedEntries.isEmpty {
                Spacer()
                Text("当天归档为空")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(displayedEntries) { entry in
                    Text(entry.text)
                        .font(.caption.monospaced())
                        .foregroundStyle(
                            entry.isSessionBanner
                                ? Color.orange
                                : (entry.isNotice ? Color.secondary : Color.primary)
                        )
                        .textSelection(.enabled)
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(day.dateKey)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let dayExport = SanitizedLogExportFile(
                    filename: "eride-\(day.dateKey).log",
                    previewTitle: "eride-\(day.dateKey).log",
                    source: .day(day.dateKey)
                )
                ShareLink(
                    item: dayExport,
                    subject: Text("ERideDash 日志 \(day.dateKey)"),
                    preview: SharePreview(dayExport.previewTitle)
                ) {
                    Label("导出文件", systemImage: "square.and.arrow.up")
                }
            }
        }
        .task(id: "\(day.dateKey)-\(reloadToken)") {
            isLoading = true
            let key = day.dateKey
            let maxEntries = Self.maxPreviewEntries
            let loaded = await Task.detached(priority: .userInitiated) { () -> LoadedArchiveDay in
                let text = AppLogger.shared.readArchiveText(dateKey: key)
                let byteSize = UInt64(text.utf8.count)
                guard !text.isEmpty else {
                    return LoadedArchiveDay(
                        fullText: "",
                        byteSize: 0,
                        totalLineCount: 0,
                        totalEntryCount: 0,
                        previewEntries: [],
                        isPreviewTruncated: false
                    )
                }
                let rawLines = text.components(separatedBy: "\n")
                var grouped: [(text: String, isSession: Bool, isNotice: Bool)] = []
                grouped.reserveCapacity(rawLines.count)

                for rawLine in rawLines {
                    let isNotice = rawLine.hasPrefix("--- [")
                    if isNotice {
                        grouped.append((text: rawLine, isSession: false, isNotice: true))
                    } else if isArchiveTimestampedHeaderLine(rawLine) || grouped.isEmpty || grouped[grouped.count - 1].isNotice {
                        grouped.append((
                            text: rawLine,
                            isSession: rawLine.contains("] [SESSION] "),
                            isNotice: false
                        ))
                    } else {
                        grouped[grouped.count - 1].text += "\n" + rawLine
                    }
                }

                let startIndex = max(0, grouped.count - maxEntries)
                var preview: [ArchivePreviewEntry] = []
                preview.reserveCapacity(grouped.count - startIndex)
                for idx in stride(from: grouped.count - 1, through: startIndex, by: -1) {
                    let item = grouped[idx]
                    preview.append(ArchivePreviewEntry(
                        id: idx + 1,
                        text: item.text,
                        isSessionBanner: item.isSession,
                        isNotice: item.isNotice
                    ))
                }
                return LoadedArchiveDay(
                    fullText: text,
                    byteSize: byteSize,
                    totalLineCount: rawLines.count,
                    totalEntryCount: grouped.count,
                    previewEntries: preview,
                    isPreviewTruncated: startIndex > 0
                )
            }.value
            guard !Task.isCancelled else { return }
            fullText = loaded.fullText
            currentByteSize = loaded.byteSize
            totalLineCount = loaded.totalLineCount
            totalEntryCount = loaded.totalEntryCount
            displayedEntries = loaded.previewEntries
            isPreviewTruncated = loaded.isPreviewTruncated
            hasLoaded = true
            isLoading = false
        }
    }

    private static func formattedBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(
            fromByteCount: Int64(min(bytes, UInt64(Int64.max))),
            countStyle: .file
        )
    }
}
