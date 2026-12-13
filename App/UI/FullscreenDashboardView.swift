import ERideDomain
import ERideRendering
import SwiftUI

/// 全屏横屏手机车把座舱模式（独立 HiDPI 渲染表面、横屏锁定、防雨误触长按解锁、自动隐藏控件、收藏优先主题条）。
struct FullscreenDashboardView: View {
    @ObservedObject var sessionVM: SessionViewModel
    let telemetryVM: TelemetryViewModel
    @ObservedObject private var previewStore: DashboardPreviewStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @State private var showControls = true
    @State private var isTouchLocked = false
    @State private var showUnlockHint = false
    @State private var showEndTripConfirm = false
    @State private var hideControlsTask: Task<Void, Never>?

    init(sessionVM: SessionViewModel, telemetryVM: TelemetryViewModel) {
        self.sessionVM = sessionVM
        self.telemetryVM = telemetryVM
        self.previewStore = telemetryVM.previewStore
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if let cgImg = previewStore.fullscreenImage ?? previewStore.previewImage {
                    Image(decorative: cgImg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .ignoresSafeArea()
                } else {
                    ProgressView("正在初始化全屏仪表…")
                        .tint(.white)
                        .foregroundStyle(.white)
                }

                if isTouchLocked {
                    if showUnlockHint {
                        VStack {
                            Spacer()
                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                Text("防误触已锁定 · 长按 0.7 秒解锁")
                                    .font(.subheadline.bold())
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 1))
                            .padding(.bottom, 26)
                        }
                        .transition(.opacity)
                    }
                } else if showControls {
                    controlsOverlay
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isTouchLocked {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showUnlockHint = true
                    }
                    scheduleHideUnlockHint()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                    if showControls {
                        scheduleAutoHideControls()
                    }
                }
            }
            .onLongPressGesture(minimumDuration: 0.7) {
                if isTouchLocked {
                    AppHaptics.notify(.success)
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isTouchLocked = false
                        showUnlockHint = false
                        showControls = true
                    }
                    scheduleAutoHideControls()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 36)
                    .onEnded { val in
                        guard !isTouchLocked else { return }
                        if val.translation.width < -40 {
                            AppHaptics.selection()
                            sessionVM.cycleTheme(step: 1)
                            scheduleAutoHideControls()
                        } else if val.translation.width > 40 {
                            AppHaptics.selection()
                            sessionVM.cycleTheme(step: -1)
                            scheduleAutoHideControls()
                        }
                    }
            )
            .onAppear {
                OrientationController.shared.lockLandscape()
                sessionVM.setFullscreenPreviewVisible(true)
                updateDynamicScreenProfile(for: geo)
                scheduleAutoHideControls()
            }
            .onChange(of: geo.size) { _ in
                updateDynamicScreenProfile(for: geo)
            }
            .onChange(of: sessionVM.phoneDashboardHiDPIEnabled) { _ in
                updateDynamicScreenProfile(for: geo)
            }
            .onDisappear {
                hideControlsTask?.cancel()
                sessionVM.setFullscreenScreenProfile(nil)
                sessionVM.setFullscreenPreviewVisible(false)
                OrientationController.shared.unlockAll()
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .confirmationDialog(
            "结束并归档本次行程？",
            isPresented: $showEndTripConfirm,
            titleVisibility: .visible
        ) {
            Button("立即结束并校验归档", role: .destructive) {
                AppHaptics.notify(.success)
                sessionVM.toggleManualRide()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("满足距离 ≥0.10 km 或有效时长 ≥30 秒的行程会自动归档至「行程」；过短碎片将静默丢弃。")
        }
    }

    private var controlsOverlay: some View {
        VStack {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Label("退出全屏", systemImage: "xmark.circle.fill")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .foregroundStyle(.white)
                }

                Button {
                    AppHaptics.selection()
                    sessionVM.setPhoneDashboardHiDPIEnabled(!sessionVM.phoneDashboardHiDPIEnabled)
                    scheduleAutoHideControls()
                } label: {
                    Label(
                        sessionVM.phoneDashboardHiDPIEnabled ? "HiDPI" : "标准",
                        systemImage: sessionVM.phoneDashboardHiDPIEnabled ? "sparkles.tv.fill" : "tv"
                    )
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(sessionVM.phoneDashboardHiDPIEnabled ? Color.cyan.opacity(0.32) : Color.black.opacity(0.62), in: Capsule())
                    .foregroundStyle(.white)
                }

                Button {
                    AppHaptics.impact(.medium)
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isTouchLocked = true
                        showControls = false
                        showUnlockHint = true
                    }
                    scheduleHideUnlockHint()
                } label: {
                    Label("防误触", systemImage: "lock.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .foregroundStyle(.white)
                }

                Spacer()

                Text(sessionVM.selectedThemeDescriptor.displayName)
                    .font(.subheadline.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.62), in: Capsule())
                    .foregroundStyle(.white)

                Spacer()

                if sessionVM.hasDisplayPlugin {
                    Button {
                        AppHaptics.impact(.medium)
                        sessionVM.toggleStreaming()
                        scheduleAutoHideControls()
                    } label: {
                        Label(
                            sessionVM.isStreamingRunning ? "停止投屏" : "投屏仪表",
                            systemImage: sessionVM.isStreamingRunning ? "stop.fill" : "play.tv"
                        )
                        .font(.subheadline.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(sessionVM.isStreamingRunning ? Color.red : Color.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                    }
                } else {
                    let tripActive = sessionVM.manualRideActive || sessionVM.autoRidePhase.isActiveSession
                    Button {
                        AppHaptics.impact(.medium)
                        if tripActive {
                            showEndTripConfirm = true
                        } else {
                            sessionVM.toggleManualRide()
                        }
                        scheduleAutoHideControls()
                    } label: {
                        Label(
                            tripActive ? "结束行程" : "开始行程",
                            systemImage: tripActive ? "stop.fill" : "record.circle"
                        )
                        .font(.subheadline.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(tripActive ? Color.orange : Color.green, in: Capsule())
                        .foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)

            Spacer()

            // Favorite-first horizontal theme quick strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sessionVM.orderedThemes) { desc in
                        let isSelected = desc.id == sessionVM.selectedThemeID
                        let isFav = sessionVM.isFavoriteTheme(desc.id)
                        Button {
                            AppHaptics.selection()
                            sessionVM.selectTheme(desc.id)
                            scheduleAutoHideControls()
                        } label: {
                            HStack(spacing: 4) {
                                if isFav {
                                    Image(systemName: "star.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.yellow)
                                }
                                Text(desc.displayName)
                                    .font(.caption.bold())
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color.accentColor : Color.black.opacity(0.62), in: Capsule())
                            .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 28)
            }
            .padding(.bottom, 16)
        }
    }

    private func updateDynamicScreenProfile(for geo: GeometryProxy) {
        let w = max(geo.size.width, geo.size.height)
        let h = max(1.0, min(geo.size.width, geo.size.height))
        let aspect = w / h
        let insets = geo.safeAreaInsets
        let physH: Double? = sessionVM.phoneDashboardHiDPIEnabled ? Double(h * max(1.0, displayScale)) : nil
        let profile = DashScreenProfile.phoneFullScreen(
            aspectRatio: aspect,
            leftSafeFraction: Double(insets.leading / max(1.0, w)),
            rightSafeFraction: Double(insets.trailing / max(1.0, w)),
            topSafeFraction: Double(insets.top / max(1.0, h)),
            bottomSafeFraction: Double(insets.bottom / max(1.0, h)),
            targetPixelHeight: physH
        )
        sessionVM.setFullscreenScreenProfile(profile)
    }

    private func scheduleAutoHideControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !isTouchLocked {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showControls = false
                    }
                }
            }
        }
    }

    private func scheduleHideUnlockHint() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showUnlockHint = false
                }
            }
        }
    }
}
