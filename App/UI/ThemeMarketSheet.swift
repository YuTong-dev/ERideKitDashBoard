import ERideDomain
import ERideRendering
import ERideThemeEngine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 去中心化热加载主题市场：浏览方言插件注册的社区主题库、粘贴 Git 仓库 / ZIP 链接导入、或导入本地 .ndtheme/.eridetheme/.zip 主题包。
struct ThemeMarketSheet: View {
    @ObservedObject var sessionVM: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var registryEntries: [ThemeRegistryEntry] = []
    @State private var availableUpdates: [String: ThemeRegistryEntry] = [:]
    @State private var previewImages: [String: UIImage] = [:]
    @State private var searchText: String = ""
    @State private var isLoadingIndex: Bool = false
    @State private var activeNodeLabel: String = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    @State private var busyInstallIDs: Set<String> = []
    @State private var manualURLInput: String = ""
    @State private var isImportingURL: Bool = false
    @State private var pendingMonorepo: (source: ParsedGitSource, subpaths: [String])?
    @State private var showFileImporter: Bool = false

    @State private var accelMode: GitAccelerationMode = .smartAuto
    @State private var customProxyInput: String = ""
    @State private var probeResults: [AccelerationNodeProbeResult] = []
    @State private var isProbingNodes: Bool = false

    private var filteredEntries: [ThemeRegistryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return registryEntries }
        return registryEntries.filter { e in
            e.name.lowercased().contains(q)
                || e.subtitle.lowercased().contains(q)
                || e.author.lowercased().contains(q)
                || e.tags.contains(where: { $0.lowercased().contains(q) })
        }
    }

    private var installedThemes: [InstalledHotTheme] {
        _ = sessionVM.hotThemesRevision
        return sessionVM.hotThemeStore?.installedThemes() ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if let err = errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                if let msg = statusMessage {
                    Section {
                        Label(msg, systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }

                importSection
                if !installedThemes.isEmpty {
                    installedSection
                }
                remoteCatalogSection
                accelerationSection
            }
            .navigationTitle("社区主题市场")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索主题名、作者或标签")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshRegistry(force: true) }
                    } label: {
                        if isLoadingIndex {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoadingIndex)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [
                    UTType.zip,
                    UTType.swiftSource,
                    UTType(filenameExtension: "ndtheme") ?? .data,
                    UTType(filenameExtension: "eridetheme") ?? .data
                ],
                allowsMultipleSelection: false
            ) { result in
                handleFileImporterResult(result)
            }
            .task {
                if let cfg = sessionVM.themeRegistryClient?.fetcher.config {
                    accelMode = cfg.mode
                    customProxyInput = cfg.customProxyURL
                }
                if registryEntries.isEmpty {
                    await refreshRegistry(force: false)
                }
            }
        }
    }

    private var importSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("GitHub / Gitee 仓库或 .ndtheme / .zip 链接", text: $manualURLInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                Button {
                    Task { await importFromManualURL(selectedSubpath: nil) }
                } label: {
                    if isImportingURL {
                        ProgressView()
                    } else {
                        Text("导入")
                            .font(.subheadline.bold())
                    }
                }
                .disabled(isImportingURL || manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let mono = pendingMonorepo {
                VStack(alignment: .leading, spacing: 8) {
                    Text("检测到多主题仓库，请选择要安装的子主题：")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    ForEach(mono.subpaths, id: \.self) { sub in
                        Button {
                            Task { await importFromManualURL(selectedSubpath: sub) }
                        } label: {
                            Label(sub, systemImage: "folder.badge.plus")
                                .font(.subheadline)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Button {
                showFileImporter = true
            } label: {
                Label("从本地文件导入 (.ndtheme / .eridetheme / .zip / .swift)", systemImage: "doc.badge.plus")
            }
        } header: {
            Text("快速导入")
        } footer: {
            Text("完全兼容社区 FluxSwift v1 主题包格式，所有主题均在沙箱 FluxVM 中执行，自动校验 Zip-Slip、贴图内存与单帧绘制配额。")
        }
    }

    private var installedSection: some View {
        Section("已安装热加载主题 (\(installedThemes.count))") {
            ForEach(installedThemes) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.manifest.name)
                                .font(.subheadline.bold())
                            Text("v\(item.manifest.version)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            if sessionVM.selectedThemeID == item.installId {
                                Text("使用中")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text("\(item.manifest.author) · \(item.sourceKind.displayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let upd = availableUpdates[item.installId] {
                        Button("更新 v\(upd.version)") {
                            Task { await installEntry(upd) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(busyInstallIDs.contains(item.installId))
                    } else if sessionVM.selectedThemeID != item.installId {
                        Button("应用") {
                            AppHaptics.notify(.success)
                            sessionVM.selectTheme(item.installId)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button(role: .destructive) {
                        sessionVM.uninstallHotTheme(item.installId)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var remoteCatalogSection: some View {
        Section {
            if isLoadingIndex && registryEntries.isEmpty {
                HStack {
                    ProgressView()
                    Text("正在拉取社区主题目录…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if filteredEntries.isEmpty {
                Text(registryEntries.isEmpty ? "暂无远程目录，请点击右上角刷新或手动粘贴仓库链接导入。" : "未找到匹配的主题。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredEntries) { entry in
                    registryEntryRow(entry)
                }
            }
        } header: {
            HStack {
                Text("社区主题库 (\(filteredEntries.count))")
                Spacer()
                if !activeNodeLabel.isEmpty {
                    Text(activeNodeLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func registryEntryRow(_ entry: ThemeRegistryEntry) -> some View {
        let installed = sessionVM.hotThemeStore?.installedTheme(for: entry.installId)
        let hasUpdate = installed.map { ThemeRegistryClient.isRemoteEntryNewer(remote: entry, installed: $0) } ?? false
        let isBusy = busyInstallIDs.contains(entry.installId)

        return HStack(alignment: .top, spacing: 10) {
            Group {
                if let img = previewImages[entry.installId] {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(848.0 / 480.0, contentMode: .fill)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.85))
                        Text(entry.shortTag)
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
                }
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: entry.installId) {
                guard previewImages[entry.installId] == nil,
                      let client = sessionVM.themeRegistryClient,
                      let data = await client.fetchPreviewImage(for: entry),
                      let uiImg = UIImage(data: data) else { return }
                previewImages[entry.installId] = uiImg
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(entry.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text("v\(entry.version)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(entry.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text("作者：\(entry.author)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 4)

            if isBusy {
                ProgressView()
            } else if installed != nil && !hasUpdate {
                Button(sessionVM.selectedThemeID == entry.installId ? "使用中" : "应用") {
                    AppHaptics.notify(.success)
                    sessionVM.selectTheme(entry.installId)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(sessionVM.selectedThemeID == entry.installId)
            } else {
                Button(hasUpdate ? "更新" : "安装") {
                    Task { await installEntry(entry) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private var accelerationSection: some View {
        Section("下载加速与节点诊断") {
            Picker("加速模式", selection: $accelMode) {
                ForEach(GitAccelerationMode.allCases, id: \.self) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .onChange(of: accelMode) { newMode in
                applyAccelConfig(mode: newMode, proxy: customProxyInput)
            }

            if accelMode == .customProxy {
                TextField("自定义代理前缀，例如 https://gh-proxy.com/", text: $customProxyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)
                    .onSubmit {
                        applyAccelConfig(mode: accelMode, proxy: customProxyInput)
                    }
            }

            Button {
                Task { await probeNodes() }
            } label: {
                HStack {
                    Label("检测各加速节点延迟", systemImage: "network")
                    Spacer()
                    if isProbingNodes { ProgressView() }
                }
            }
            .disabled(isProbingNodes)

            ForEach(probeResults) { item in
                HStack {
                    Image(systemName: item.reachable ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(item.reachable ? .green : .red)
                    Text(item.displayName)
                        .font(.caption)
                    Spacer()
                    Text(item.detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Actions

    private func applyAccelConfig(mode: GitAccelerationMode, proxy: String) {
        guard let fetcher = sessionVM.themeRegistryClient?.fetcher else { return }
        var cfg = fetcher.config
        cfg.mode = mode
        cfg.customProxyURL = proxy
        fetcher.config = cfg
    }

    private func refreshRegistry(force: Bool) async {
        guard let client = sessionVM.themeRegistryClient else {
            errorMessage = "主题市场服务未初始化"
            return
        }
        isLoadingIndex = true
        errorMessage = nil
        defer { isLoadingIndex = false }
        do {
            let res = try await client.fetchRegistryIndex(forceRefresh: force)
            registryEntries = res.index.themes
            activeNodeLabel = res.fromCache ? "缓存" : res.usedNodeName
            if let installed = sessionVM.hotThemeStore?.installedThemes() {
                availableUpdates = ThemeRegistryClient.availableUpdates(installed: installed, index: res.index)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func installEntry(_ entry: ThemeRegistryEntry) async {
        guard let client = sessionVM.themeRegistryClient,
              let store = sessionVM.hotThemeStore else { return }
        busyInstallIDs.insert(entry.installId)
        errorMessage = nil
        statusMessage = nil
        defer { busyInstallIDs.remove(entry.installId) }
        do {
            let downloaded = try await client.downloadTheme(from: entry)
            let record = try store.installFromFileMap(
                downloaded.files,
                sourceKind: downloaded.sourceKind,
                sourceURL: downloaded.sourceURL,
                ownerSlug: downloaded.ownerSlug,
                subpath: downloaded.subpath,
                originSubpath: downloaded.originSubpath,
                sourceRef: downloaded.sourceRef,
                commitSha: downloaded.commitSha,
                overrideInstallId: downloaded.overrideInstallId
            )
            availableUpdates.removeValue(forKey: record.installId)
            sessionVM.selectTheme(record.installId)
            AppHaptics.notify(.success)
            statusMessage = "已安装并启用「\(record.manifest.name)」"
        } catch {
            errorMessage = "安装「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func importFromManualURL(selectedSubpath: String?) async {
        guard let client = sessionVM.themeRegistryClient,
              let store = sessionVM.hotThemeStore else { return }
        let raw = manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isImportingURL = true
        errorMessage = nil
        statusMessage = nil
        defer { isImportingURL = false }
        do {
            let result = try await client.importFromURL(raw, selectedSubpath: selectedSubpath)
            switch result {
            case .monorepoSelection(let source, _, let subpaths):
                pendingMonorepo = (source, subpaths)
            case .package(let downloaded):
                pendingMonorepo = nil
                let record = try store.installFromFileMap(
                    downloaded.files,
                    sourceKind: downloaded.sourceKind,
                    sourceURL: downloaded.sourceURL,
                    ownerSlug: downloaded.ownerSlug,
                    subpath: downloaded.subpath,
                    originSubpath: downloaded.originSubpath,
                    sourceRef: downloaded.sourceRef,
                    commitSha: downloaded.commitSha,
                    overrideInstallId: downloaded.overrideInstallId
                )
                manualURLInput = ""
                sessionVM.selectTheme(record.installId)
                AppHaptics.notify(.success)
                statusMessage = "已导入并启用「\(record.manifest.name)」"
            }
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>) {
        errorMessage = nil
        statusMessage = nil
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let record = try sessionVM.importHotThemeFile(url: url)
                AppHaptics.notify(.success)
                statusMessage = "已导入本地主题「\(record.manifest.name)」"
            } catch {
                errorMessage = "本地导入失败：\(error.localizedDescription)"
            }
        case .failure(let err):
            errorMessage = "文件选择失败：\(err.localizedDescription)"
        }
    }

    private func probeNodes() async {
        guard let client = sessionVM.themeRegistryClient,
              let src = client.defaultSource() else { return }
        isProbingNodes = true
        defer { isProbingNodes = false }
        probeResults = await client.fetcher.probeAccelerationNodes(
            targetRepo: src.repository,
            ref: src.primaryBranch,
            indexPath: src.indexPath
        )
    }
}
