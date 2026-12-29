import ERideCore
import ERideDomain
import ERideNavigation
import ERideRendering
import SwiftUI

/// 交互式仪表主题画廊：顶部固定 20 FPS 独立实时预览舞台（三场景切换 + 屏幕规格与 Keepout 调试）+ 收藏/分类网格。
struct ThemeGallerySheet: View {
    private enum PreviewScenario: String, CaseIterable, Identifiable {
        case ble = "电控 / BLE"
        case gps = "纯 GPS"
        case nav = "导航中"

        var id: String { rawValue }
    }

    private enum ScreenPresetChoice: String, CaseIterable, Identifiable {
        case fiveInch = "5寸 848×480"
        case fourThreeInch = "4.3寸 480×272"
        case sevenInch = "7寸 1024×600"
        case sixTwoInch = "6.2寸 1024×480"
        case phoneFull = "手机全屏"

        var id: String { rawValue }

        var profile: DashScreenProfile {
            switch self {
            case .fiveInch: return DashScreenProfiles.standard848x480
            case .fourThreeInch: return DashScreenProfiles.compact480x272
            case .sevenInch: return DashScreenProfiles.wide1024x600
            case .sixTwoInch:
                return DashScreenProfile(
                    id: "display.ultrawide.1024x480",
                    displayName: "6.2寸 1024×480",
                    width: 1024,
                    height: 480,
                    physicalInches: 6.2,
                    insets: DashInsets(top: 0, left: 0, bottom: 0, right: 0),
                    floatingKeepout: nil,
                    maxFps: 30,
                    viewportCrop: ViewportCropSpec(sourceWidth: 848, sourceHeight: 480, cropTop: 48)
                )
            case .phoneFull:
                return DashScreenProfile.phoneFullScreen()
            }
        }
    }

    private enum ThemeFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case favorites = "收藏"
        case racing = "竞速"
        case dynamic = "动态"
        case minimal = "极简/日间"

        var id: String { rawValue }
    }

    @ObservedObject var sessionVM: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var previewThemeID: String = ThemeRegistry.defaultThemeID
    @State private var scenario: PreviewScenario = .ble
    @State private var screenChoice: ScreenPresetChoice = .fiveInch
    @State private var showKeepoutOverlay: Bool = false
    @State private var showThemeMarket: Bool = false
    @State private var filter: ThemeFilter = .all
    @State private var liveStageImage: CGImage?
    @State private var thumbnails: [String: CGImage] = [:]

    // Isolated preview renderer, delegate & surface so gallery never stomps active hardware casting state
    @State private var galleryRenderer = DashboardRenderer()
    @State private var galleryHotThemeDelegate: (any HotThemeRenderDelegate)?
    @State private var gallerySurface = RenderSurfaceContext()
    @State private var gallerySimulator = DemoRideSimulator()
    @State private var previewStartDate = Date()
    @State private var previewTask: Task<Void, Never>?

    private var filteredThemes: [ThemeDescriptor] {
        let ordered = sessionVM.orderedThemes
        switch filter {
        case .all:
            return ordered
        case .favorites:
            return ordered.filter { sessionVM.isFavoriteTheme($0.id) }
        case .racing:
            return ordered.filter { $0.styleTags.contains("racing") || $0.styleTags.contains("sport") || $0.styleTags.contains("moto") }
        case .dynamic:
            return ordered.filter { $0.hasAmbientAnimation || $0.styleTags.contains("dynamic") || $0.styleTags.contains("sci-fi") }
        case .minimal:
            return ordered.filter { $0.isLightAppearance || $0.styleTags.contains("minimal") || $0.styleTags.contains("daylight") }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                pinnedLivePreviewStage
                Divider()
                ScrollView {
                    VStack(spacing: 12) {
                        filterChipBar
                        themeCardGrid
                    }
                    .padding(16)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("仪表主题中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.selection()
                        showThemeMarket = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bag")
                            Text("市场")
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("社区主题市场")
                    Button("应用") {
                        AppHaptics.notify(.success)
                        sessionVM.selectTheme(previewThemeID)
                        dismiss()
                    }
                    .font(.subheadline.bold())
                    .disabled(previewThemeID == sessionVM.selectedThemeID)
                }
            }
            .sheet(isPresented: $showThemeMarket) {
                ThemeMarketSheet(sessionVM: sessionVM)
            }
            .onChange(of: sessionVM.hotThemesRevision) { _ in
                if !sessionVM.availableThemes.contains(where: { $0.id == previewThemeID }) {
                    previewThemeID = sessionVM.selectedThemeID
                }
                sessionVM.renderAllThumbnailsAsync { id, img in
                    thumbnails[id] = img
                }
            }
            .onAppear {
                previewThemeID = sessionVM.selectedThemeID
                showKeepoutOverlay = sessionVM.keepoutDebugOverlay
                if let store = sessionVM.hotThemeStore {
                    let isolated = store.makeIsolatedPreviewDelegate()
                    galleryHotThemeDelegate = isolated
                    galleryRenderer.hotThemeDelegate = isolated
                    galleryRenderer.spriteCache.setAssetURLResolver { [weak store] key in
                        store?.resolveAssetURL(scopedKey: key)
                    }
                } else {
                    galleryHotThemeDelegate = nil
                    galleryRenderer.hotThemeDelegate = sessionVM.container?.renderer.hotThemeDelegate
                }
                startLivePreviewLoop()
                if thumbnails.count < sessionVM.availableThemes.count {
                    sessionVM.renderAllThumbnailsAsync { id, img in
                        thumbnails[id] = img
                    }
                }
            }
            .onDisappear {
                previewTask?.cancel()
                previewTask = nil
                galleryRenderer.hotThemeDelegate = nil
                galleryHotThemeDelegate = nil
                galleryRenderer.clearTransientCaches(surface: gallerySurface)
                galleryRenderer.clearSpriteCache()
            }
        }
    }

    private var pinnedLivePreviewStage: some View {
        let profile = screenChoice.profile
        let aspect = max(1.0, Double(profile.width) / Double(max(1, profile.height)))
        return VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                if let img = liveStageImage {
                    Image(decorative: img, scale: 1.0)
                        .resizable()
                        .aspectRatio(aspect, contentMode: .fit)
                        .frame(maxHeight: 204)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black)
                        .aspectRatio(aspect, contentMode: .fit)
                        .frame(maxHeight: 204)
                        .overlay(ProgressView().tint(.white))
                }

                Button {
                    AppHaptics.selection()
                    showKeepoutOverlay.toggle()
                } label: {
                    Label(showKeepoutOverlay ? "遮挡框开" : "遮挡框", systemImage: showKeepoutOverlay ? "viewfinder.circle.fill" : "viewfinder")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(showKeepoutOverlay ? Color.red.opacity(0.85) : Color.black.opacity(0.62), in: Capsule())
                        .foregroundStyle(.white)
                }
                .padding(8)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 8) {
                Picker("预览场景", selection: $scenario) {
                    ForEach(PreviewScenario.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                Menu {
                    ForEach(ScreenPresetChoice.allCases) { choice in
                        Button {
                            screenChoice = choice
                            gallerySurface.reset()
                        } label: {
                            Label(choice.rawValue, systemImage: screenChoice == choice ? "checkmark" : "display")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "display")
                        Text(screenChoice.rawValue)
                            .lineLimit(1)
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var filterChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ThemeFilter.allCases) { f in
                    let active = filter == f
                    Button {
                        AppHaptics.selection()
                        filter = f
                    } label: {
                        Text(f.rawValue)
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(active ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(active ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var themeCardGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach(filteredThemes) { desc in
                let isApplied = sessionVM.selectedThemeID == desc.id
                let isPreviewing = previewThemeID == desc.id
                let isFav = sessionVM.isFavoriteTheme(desc.id)

                VStack(alignment: .leading, spacing: 8) {
                    ZStack(alignment: .topTrailing) {
                        Button {
                            AppHaptics.selection()
                            previewThemeID = desc.id
                        } label: {
                            if let img = thumbnails[desc.id] {
                                Image(decorative: img, scale: 1.0)
                                    .resizable()
                                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.black)
                                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
                                    .overlay(ProgressView().tint(.white))
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            AppHaptics.selection()
                            sessionVM.toggleFavoriteTheme(desc.id)
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .font(.caption.bold())
                                .foregroundStyle(isFav ? .yellow : .white)
                                .padding(6)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }
                        .padding(6)
                    }

                    HStack(alignment: .top, spacing: 4) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(desc.displayName)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                if desc.isHotLoaded {
                                    Text("市场")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.22), in: Capsule())
                                        .foregroundStyle(.purple)
                                }
                            }
                            Text(desc.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 6) {
                        if isApplied {
                            Text("使用中")
                                .font(.caption2.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Button("应用") {
                                AppHaptics.notify(.success)
                                previewThemeID = desc.id
                                sessionVM.selectTheme(desc.id)
                            }
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        Spacer()
                        if desc.isHotLoaded {
                            Button(role: .destructive) {
                                AppHaptics.selection()
                                sessionVM.uninstallHotTheme(desc.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption2)
                                    .foregroundStyle(.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        Text(desc.shortBadge)
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            isPreviewing ? Color.accentColor : Color(.separator).opacity(0.25),
                            lineWidth: isPreviewing ? 2 : 0.5
                        )
                )
            }
        }
    }

    private func startLivePreviewLoop() {
        previewTask?.cancel()
        previewStartDate = Date()
        previewTask = Task {
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(previewStartDate)
                let themeID = previewThemeID
                let activeScenario = scenario
                let profile = screenChoice.profile
                let keepout = showKeepoutOverlay

                var snap = gallerySimulator.nextSnapshot(
                    nowUptime: 100.0 + elapsed,
                    profile: nil,
                    dashboardConnected: true,
                    dashboardStatusText: "预览",
                    navSimpleMode: false,
                    activeNavigation: activeScenario == .nav
                        ? CyclingNavigationEngine.makeDemoHUDState(
                            elapsedSec: elapsed,
                            speedKmh: 38.0,
                            headingDegrees: (elapsed * 12.0).truncatingRemainder(dividingBy: 360.0),
                            simpleMode: false
                        )
                        : nil
                )
                snap.timestamp = Date()

                switch activeScenario {
                case .ble:
                    snap.isSimulated = false
                    snap.controllerConnected = true
                    snap.vehicleHeadConnected = true
                    snap.vehicleGear = .samplePreview
                    snap.tirePressure = .samplePreview
                case .gps:
                    snap.isSimulated = false
                    snap.controllerConnected = false
                    snap.vehicleHeadConnected = false
                    snap.batteryBMSConnected = false
                    snap.powerWatts = nil
                    snap.batteryPercent = nil
                    snap.batteryVoltageVolts = nil
                    snap.estimatedRangeKm = nil
                    snap.tirePressure = nil
                    snap.vehicleGear = VehicleGearReading()
                    snap.primaryOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "gps", displayLabel: "GPS")
                case .nav:
                    snap.isSimulated = false
                    snap.controllerConnected = true
                    snap.vehicleGear = .samplePreview
                    snap.tirePressure = .samplePreview
                }

                let signals = RenderSignals(
                    snapshot: snap,
                    maxSpeedScale: 80,
                    maxPowerWatts: 3000.0,
                    keepoutDebug: keepout,
                    appearanceMode: .dark,
                    nowUptime: 100.0 + elapsed
                )
                let rendererRef = galleryRenderer
                let surfaceRef = gallerySurface
                let rendered: CGImage? = await Task.detached(priority: .userInitiated) {
                    rendererRef.renderCGImage(
                        themeID: themeID,
                        signals: signals,
                        screenProfile: profile,
                        surface: surfaceRef
                    )
                }.value

                guard !Task.isCancelled else { return }
                if let rendered {
                    liveStageImage = rendered
                }
                try? await Task.sleep(nanoseconds: 50_000_000) // 20 FPS
            }
        }
    }
}
