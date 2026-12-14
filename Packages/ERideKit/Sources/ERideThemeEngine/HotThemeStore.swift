import ERideDomain
import ERideRendering
import Foundation

/// Thread-safe on-disk sandbox store & in-memory `FluxModuleInstance` cache for hot-loaded themes.
/// Conforms directly to `ERideRendering.HotThemeRenderDelegate` and transparently maps registered
/// dialect screen aliases (`screen.id`) and compile-time host aliases.
///
/// Storage layout under `<baseDirectory>`:
///   - `installed_index.json`
///   - `<installId>/theme.json`
///   - `<installId>/theme.swift`
///   - `<installId>/program.fluxbc` (engine-versioned compiled cache keyed by source SHA-256)
///   - `<installId>/preview.<ext>` (optional)
///   - `<installId>/assets/<spriteKey>.<ext>` (optional)
public final class HotThemeStore: HotThemeRenderDelegate, @unchecked Sendable {
    private let baseDirectory: URL
    private let indexFileURL: URL
    private let dialects: [any ThemeMarketDialectPlugin]
    private let mergedAliases: DialectHostAliasTable
    private let lock = NSLock()
    private var installedMap: [String: InstalledHotTheme] = [:]
    private var installedOrder: [String] = []
    private var compiledPrograms: [String: FluxProgram] = [:]
    private var runtimeInstances: [String: FluxModuleInstance] = [:]
    private var lastErrors: [String: String] = [:]
    private var assetURLCache: [String: [String: URL]] = [:]

    /// Optional callback invoked when a theme is installed, updated, or removed (passes `installId`).
    public var onChange: ((String) -> Void)?

    public static func defaultDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        return appSupport
            .appendingPathComponent("ERideDash", isDirectory: true)
            .appendingPathComponent("hot_themes", isDirectory: true)
    }

    public init(
        baseDirectory: URL = HotThemeStore.defaultDirectory(),
        dialects: [any ThemeMarketDialectPlugin] = []
    ) {
        self.baseDirectory = baseDirectory
        self.indexFileURL = baseDirectory.appendingPathComponent("installed_index.json")
        self.dialects = dialects
        self.mergedAliases = FluxCompiler.mergeAliases(from: dialects)
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        loadIndexFromDisk()
    }

    // MARK: - HotThemeRenderDelegate

    public func descriptor(forInstallID installID: String) -> ThemeDescriptor? {
        installedTheme(for: installID)?.toThemeDescriptor()
    }

    public func hasStaticLayer(forInstallID installID: String) -> Bool {
        installedTheme(for: installID)?.manifest.hasStaticLayerEntry == true
    }

    public func allowsWholeFrameReuse(forInstallID installID: String) -> Bool {
        compiledProgram(for: installID).map { !$0.bytecode.usesDynamicClockOrMutableState } ?? false
    }

    public func renderStaticTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) -> Bool {
        guard let instance = executable(for: installID),
              instance.program.staticEntryFunctionId != nil else {
            return false
        }
        let overrideScreen = resolveDialectScreen(for: canvas.screen)
        if let err = FluxRuntime.renderStaticTheme(
            instance: instance,
            installId: installID,
            canvas: canvas,
            powerFX: powerFX,
            reactiveFX: reactiveFX,
            snapshot: snapshot,
            overrideScreen: overrideScreen
        ) {
            recordRuntimeError(err.localizedDescription, for: installID)
            return false
        }
        return true
    }

    public func renderTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) {
        guard let instance = executable(for: installID) else {
            let reason = lastRuntimeError(for: installID) ?? "无法加载热加载主题实例"
            FluxRuntime.drawFailSafeSpeedHUD(canvas: canvas, snapshot: snapshot, errorSummary: reason)
            return
        }
        let overrideScreen = resolveDialectScreen(for: canvas.screen)
        if let err = FluxRuntime.renderTheme(
            instance: instance,
            installId: installID,
            canvas: canvas,
            powerFX: powerFX,
            reactiveFX: reactiveFX,
            snapshot: snapshot,
            overrideScreen: overrideScreen
        ) {
            recordRuntimeError(err.localizedDescription, for: installID)
        }
    }

    public func renderBoost(
        installID: String,
        canvas: DashCanvas,
        context: BoostEffectContext
    ) -> Bool {
        guard let instance = executable(for: installID),
              instance.program.boostFunctionId != nil else {
            return false
        }
        let overrideScreen = resolveDialectScreen(for: canvas.screen)
        if let err = FluxRuntime.renderBoost(
            instance: instance,
            installId: installID,
            canvas: canvas,
            ctx: context,
            overrideScreen: overrideScreen
        ) {
            recordRuntimeError(err.localizedDescription, for: installID)
            return false
        }
        return true
    }

    // MARK: - Catalog & Queries

    public func installedThemes() -> [InstalledHotTheme] {
        lock.withLock {
            installedOrder.compactMap { installedMap[$0] }
        }
    }

    public func installedTheme(for installId: String) -> InstalledHotTheme? {
        lock.withLock { installedMap[installId] }
    }

    public func isInstalled(_ installId: String) -> Bool {
        lock.withLock { installedMap[installId] != nil }
    }

    public func allHotDescriptors() -> [ThemeDescriptor] {
        installedThemes().map { $0.toThemeDescriptor() }
    }

    public func lastRuntimeError(for installId: String) -> String? {
        lock.withLock { lastErrors[installId] }
    }

    public func recordRuntimeError(_ message: String?, for installId: String) {
        lock.withLock {
            if let message, !message.isEmpty {
                lastErrors[installId] = message
            } else {
                lastErrors.removeValue(forKey: installId)
            }
        }
    }

    public func previewImageURL(for installId: String) -> URL? {
        let dir = themeDir(for: installId)
        for ext in ["jpg", "jpeg", "png", "webp"] {
            let url = dir.appendingPathComponent("preview.\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Resolves a scoped sprite key `"__hot__/<installId>/<spriteName>"` to its sandboxed file URL.
    public func resolveAssetURL(scopedKey: String) -> URL? {
        let prefix = "__hot__/"
        guard scopedKey.hasPrefix(prefix) else { return nil }
        let rest = String(scopedKey.dropFirst(prefix.count))
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let installId = String(rest[..<slash])
        let spriteName = String(rest[rest.index(after: slash)...])
        guard !installId.isEmpty, !spriteName.isEmpty, !spriteName.contains(".."), !spriteName.contains("/") else {
            return nil
        }

        let cached: URL? = lock.withLock {
            if let map = assetURLCache[installId] {
                return map[spriteName]
            }
            return nil
        }
        if let cached { return cached }

        let assetsDir = themeDir(for: installId).appendingPathComponent("assets", isDirectory: true)
        var map: [String: URL] = [:]
        if let files = try? FileManager.default.contentsOfDirectory(
            at: assetsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in files {
                let ext = url.pathExtension.lowercased()
                guard HotThemeQuota.allowedImageExtensions.contains(ext) else { continue }
                let key = url.deletingPathExtension().lastPathComponent
                if map[key] == nil {
                    map[key] = url
                }
            }
        }
        lock.withLock {
            assetURLCache[installId] = map
        }
        return map[spriteName]
    }

    // MARK: - Executable Loading & Compilation Cache

    /// Loads or compiles the immutable `FluxProgram` for `installId` without touching any
    /// runtime instance execution lock (safe to share with isolated preview/thumbnail delegates).
    public func compiledProgram(for installId: String) -> FluxProgram? {
        guard let record = installedTheme(for: installId) else { return nil }
        if let cached = lock.withLock({ compiledPrograms[installId] }),
           cached.sourceSha256 == record.sourceSha256,
           cached.engineVersion == FluxProgram.engineVersion {
            return cached
        }
        let dir = themeDir(for: installId)
        let swiftURL = dir.appendingPathComponent("theme.swift")
        let cacheURL = dir.appendingPathComponent("program.fluxbc")

        var program: FluxProgram? = nil
        if let cacheData = try? Data(contentsOf: cacheURL) {
            program = FluxProgram.decodeCacheData(cacheData, expectedSha256: record.sourceSha256)
        }
        if program == nil {
            guard let source = try? String(contentsOf: swiftURL, encoding: .utf8) else {
                recordRuntimeError("无法读取主题源码文件", for: installId)
                return nil
            }
            do {
                let compiled = try FluxCompiler.compile(
                    source: source,
                    entryName: record.manifest.entry,
                    nitroEntryName: record.manifest.nitroEntry,
                    staticEntryName: record.manifest.staticEntry,
                    aliases: mergedAliases
                )
                program = compiled
                if let encoded = try? compiled.encodeCacheData() {
                    try? encoded.write(to: cacheURL, options: .atomic)
                }
            } catch {
                recordRuntimeError(error.localizedDescription, for: installId)
                return nil
            }
        }

        guard let finalProgram = program else { return nil }
        lock.withLock {
            compiledPrograms[installId] = finalProgram
        }
        return finalProgram
    }

    public func executable(for installId: String) -> FluxModuleInstance? {
        if let cached = lock.withLock({ runtimeInstances[installId] }) {
            return cached
        }
        guard let finalProgram = compiledProgram(for: installId) else { return nil }
        do {
            let instance = try FluxRuntime.instantiate(program: finalProgram)
            lock.withLock {
                runtimeInstances[installId] = instance
                lastErrors.removeValue(forKey: installId)
            }
            return instance
        } catch {
            recordRuntimeError(error.localizedDescription, for: installId)
            return nil
        }
    }

    /// Evicts cached `FluxModuleInstance`s and compiled programs for all hot themes except
    /// `activeInstallID` (safe to invoke on theme switches or memory warnings).
    public func evictInactiveRuntimeInstances(keeping activeInstallID: String?) {
        lock.withLock {
            if let keep = activeInstallID, !keep.isEmpty {
                runtimeInstances = runtimeInstances.filter { $0.key == keep }
                compiledPrograms = compiledPrograms.filter { $0.key == keep }
            } else {
                runtimeInstances.removeAll(keepingCapacity: false)
                compiledPrograms.removeAll(keepingCapacity: false)
            }
        }
    }

    /// Creates a lock-isolated `HotThemeRenderDelegate` for theme gallery previews and
    /// off-thread thumbnail generation. Shares immutable `FluxProgram` bytecode with this
    /// store while instantiating its own `FluxModuleInstance`s so preview rendering never
    /// blocks the active hardware casting `renderPump`.
    public func makeIsolatedPreviewDelegate() -> any HotThemeRenderDelegate {
        IsolatedHotThemePreviewDelegate(store: self)
    }

    // MARK: - Atomic Install / Update / Uninstall

    @discardableResult
    public func installFromZipData(
        _ zipData: Data,
        sourceKind: HotThemeSourceKind = .zip,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let files = try SafeZipExtractor.extractFiles(from: zipData)
        return try installFromFileMap(
            files,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            ownerSlug: ownerSlug,
            subpath: subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            overrideInstallId: overrideInstallId,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
    }

    @discardableResult
    public func installFromDirectory(
        _ directoryURL: URL,
        sourceKind: HotThemeSourceKind = .directory,
        sourceURL: String? = nil,
        ownerSlug: String? = "local",
        subpath: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let files = try readFileMap(fromDirectory: directoryURL)
        return try installFromFileMap(
            files,
            sourceKind: sourceKind,
            sourceURL: sourceURL ?? directoryURL.path,
            ownerSlug: ownerSlug,
            subpath: subpath,
            overrideInstallId: overrideInstallId,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
    }

    @discardableResult
    public func installFromFileMap(
        _ files: [String: Data],
        sourceKind: HotThemeSourceKind,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        originSubpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let parsed = try HotThemePackageParser.parse(
            files: files,
            subpath: subpath,
            dialects: dialects,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
        return try installParsedPackage(
            parsed,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            ownerSlug: ownerSlug,
            subpath: originSubpath ?? subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            overrideInstallId: overrideInstallId
        )
    }

    @discardableResult
    public func installParsedPackage(
        _ parsed: ParsedHotThemePackage,
        sourceKind: HotThemeSourceKind,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil
    ) throws -> InstalledHotTheme {
        let manifest = parsed.manifest
        let installId: String
        if let ov = overrideInstallId, ov.hasPrefix(ThemeSelection.hotPrefix) {
            installId = ov
        } else {
            installId = HotThemeNaming.makeInstallId(ownerSlug: ownerSlug, shortId: manifest.id)
        }

        // 1. Compile, instantiate, and run 1 smoke dry-run frame BEFORE touching disk!
        let program = try FluxCompiler.compile(
            source: parsed.swiftSource,
            entryName: manifest.entry,
            nitroEntryName: manifest.nitroEntry,
            staticEntryName: manifest.staticEntry,
            aliases: mergedAliases
        )
        let instance = try FluxRuntime.instantiate(program: program)
        let smokeCanvas = NoOpDashCanvas(screen: .standard5Inch)
        let smokeRide = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            speedKmh: 45.0,
            powerWatts: 1200.0,
            batteryPercent: 80.0,
            vehicleHeadConnected: true
        )
        let smokeSnap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: smokeRide, nowUptime: 10.0))
        if program.staticEntryFunctionId != nil,
           let staticErr = FluxRuntime.renderStaticTheme(
               instance: instance,
               installId: installId,
               canvas: smokeCanvas,
               powerFX: CanvasPowerFXState(),
               reactiveFX: ReactiveThemeState(),
               snapshot: smokeSnap,
               overrideScreen: resolveDialectScreen(for: smokeCanvas.screen)
           ) {
            throw staticErr
        }
        if let smokeErr = FluxRuntime.renderTheme(
            instance: instance,
            installId: installId,
            canvas: smokeCanvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: smokeSnap,
            overrideScreen: resolveDialectScreen(for: smokeCanvas.screen)
        ) {
            throw smokeErr
        }

        // 2. Stage files cleanly into a temporary directory then swap atomically.
        let fm = FileManager.default
        let stagingDir = baseDirectory.appendingPathComponent(".stage_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let manifestBytes = try JSONEncoder().encode(manifest)
        try manifestBytes.write(to: stagingDir.appendingPathComponent("theme.json"), options: .atomic)
        try Data(parsed.swiftSource.utf8).write(to: stagingDir.appendingPathComponent("theme.swift"), options: .atomic)
        if let cacheBytes = try? program.encodeCacheData() {
            try cacheBytes.write(to: stagingDir.appendingPathComponent("program.fluxbc"), options: .atomic)
        }
        if let preview = parsed.previewData {
            let ext = ImageHeaderInspector.inspect(preview)?.format ?? "jpg"
            try preview.write(to: stagingDir.appendingPathComponent("preview.\(ext)"), options: .atomic)
        }
        if !parsed.assets.isEmpty {
            let assetsDir = stagingDir.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            for (spriteKey, item) in parsed.assets {
                let ext = (item.relativePath as NSString).pathExtension.lowercased()
                let safeExt = HotThemeQuota.allowedImageExtensions.contains(ext) ? ext : "png"
                try item.data.write(to: assetsDir.appendingPathComponent("\(spriteKey).\(safeExt)"), options: .atomic)
            }
        }

        let targetDir = themeDir(for: installId)
        if fm.fileExists(atPath: targetDir.path) {
            try fm.removeItem(at: targetDir)
        }
        try fm.moveItem(at: stagingDir, to: targetDir)

        let record = InstalledHotTheme(
            installId: installId,
            manifest: manifest,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            sourceSubpath: subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            sourceSha256: program.sourceSha256,
            installedAtEpochSec: Date().timeIntervalSince1970,
            packageByteSize: parsed.totalPackageBytes
        )

        lock.withLock {
            if installedMap[installId] == nil {
                installedOrder.append(installId)
            }
            installedMap[installId] = record
            compiledPrograms[installId] = program
            runtimeInstances[installId] = instance
            assetURLCache.removeValue(forKey: installId)
            lastErrors.removeValue(forKey: installId)
            saveIndexLocked()
        }
        onChange?(installId)
        return record
    }

    public func uninstall(installId: String) {
        let dir = themeDir(for: installId)
        try? FileManager.default.removeItem(at: dir)
        lock.withLock {
            installedMap.removeValue(forKey: installId)
            installedOrder.removeAll { $0 == installId }
            compiledPrograms.removeValue(forKey: installId)
            runtimeInstances.removeValue(forKey: installId)
            assetURLCache.removeValue(forKey: installId)
            lastErrors.removeValue(forKey: installId)
            saveIndexLocked()
        }
        onChange?(installId)
    }

    // MARK: - Helpers

    public func resolveDialectScreen(for screen: CanvasScreenProfile) -> CanvasScreenProfile? {
        let normID = screen.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let w = Int(screen.width.rounded())
        let h = Int(screen.height.rounded())
        for alias in mergedAliases.screenAliases {
            let idMatch = alias.matchProfileIDs.contains { $0.lowercased() == normID }
            let dimMatch = (w == alias.matchWidth && abs(h - alias.matchHeight) <= alias.maxHeightTolerance)
            if idMatch || dimMatch {
                if screen.id == alias.aliasID { return nil }
                return CanvasScreenProfile(
                    id: alias.aliasID,
                    displayName: screen.displayName,
                    width: screen.width,
                    height: screen.height,
                    physicalInches: alias.physicalInches,
                    topInset: screen.topInset,
                    bottomInset: screen.bottomInset,
                    leftInset: screen.leftInset,
                    rightInset: screen.rightInset,
                    floatingAnchor: screen.floatingAnchor,
                    floatingKeepout: screen.floatingKeepout,
                    extraKeepouts: screen.extraKeepouts,
                    backingScale: screen.backingScale,
                    viewportCrop: screen.viewportCrop
                )
            }
        }
        return nil
    }

    private func themeDir(for installId: String) -> URL {
        let safe = installId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        return baseDirectory.appendingPathComponent(safe, isDirectory: true)
    }

    private func loadIndexFromDisk() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let list = try? JSONDecoder().decode([InstalledHotTheme].self, from: data) else {
            return
        }
        let fm = FileManager.default
        lock.withLock {
            installedMap.removeAll()
            installedOrder.removeAll()
            for item in list {
                let swiftFile = themeDir(for: item.installId).appendingPathComponent("theme.swift")
                if fm.fileExists(atPath: swiftFile.path) {
                    installedMap[item.installId] = item
                    installedOrder.append(item.installId)
                }
            }
        }
    }

    private func saveIndexLocked() {
        let list = installedOrder.compactMap { installedMap[$0] }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func readFileMap(fromDirectory rootURL: URL) throws -> [String: Data] {
        let fm = FileManager.default
        let resolvedRoot = rootURL.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw HotThemePackageError.missingSwiftSource
        }
        var files: [String: Data] = [:]
        var totalBytes = 0
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if vals?.isSymbolicLink == true { continue }
            guard vals?.isRegularFile == true else { continue }
            let stdPath = fileURL.standardizedFileURL.path
            let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
            guard stdPath.hasPrefix(rootPrefix) else { continue }
            let rel = String(stdPath.dropFirst(rootPrefix.count))
            if rel.hasPrefix(".git/") || rel.hasPrefix(".build/") { continue }
            let size = vals?.fileSize ?? 0
            if files.count >= HotThemeQuota.maxFileCount {
                throw SafeZipError.tooManyFiles(limit: HotThemeQuota.maxFileCount)
            }
            if totalBytes + size > HotThemeQuota.maxExtractedBytes {
                throw SafeZipError.extractedSizeLimitExceeded(limit: HotThemeQuota.maxExtractedBytes)
            }
            let data = try Data(contentsOf: fileURL)
            totalBytes += data.count
            files[rel] = data
        }
        return files
    }
}

/// Lock-isolated preview delegate sharing immutable `FluxProgram`s from `HotThemeStore` while
/// maintaining private `FluxModuleInstance`s so preview/thumbnail sweeps never stall live casting.
private final class IsolatedHotThemePreviewDelegate: HotThemeRenderDelegate, @unchecked Sendable {
    private weak var store: HotThemeStore?
    private let lock = NSLock()
    private var previewInstances: [String: FluxModuleInstance] = [:]
    private var previewOrder: [String] = []
    private static let maxCachedInstances = 6

    init(store: HotThemeStore) {
        self.store = store
    }

    func descriptor(forInstallID installID: String) -> ThemeDescriptor? {
        store?.descriptor(forInstallID: installID)
    }

    func hasStaticLayer(forInstallID installID: String) -> Bool {
        store?.hasStaticLayer(forInstallID: installID) ?? false
    }

    func allowsWholeFrameReuse(forInstallID installID: String) -> Bool {
        store?.compiledProgram(for: installID).map { !$0.bytecode.usesDynamicClockOrMutableState } ?? false
    }

    func renderStaticTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) -> Bool {
        guard let store,
              let instance = previewInstance(for: installID, from: store),
              instance.program.staticEntryFunctionId != nil else {
            return false
        }
        let overrideScreen = store.resolveDialectScreen(for: canvas.screen)
        return FluxRuntime.renderStaticTheme(
            instance: instance,
            installId: installID,
            canvas: canvas,
            powerFX: powerFX,
            reactiveFX: reactiveFX,
            snapshot: snapshot,
            overrideScreen: overrideScreen
        ) == nil
    }

    func renderTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) {
        guard let store else {
            FluxRuntime.drawFailSafeSpeedHUD(canvas: canvas, snapshot: snapshot, errorSummary: "预览主题仓库已释放")
            return
        }
        guard let instance = previewInstance(for: installID, from: store) else {
            let reason = store.lastRuntimeError(for: installID) ?? "无法加载热加载主题预览实例"
            FluxRuntime.drawFailSafeSpeedHUD(canvas: canvas, snapshot: snapshot, errorSummary: reason)
            return
        }
        let overrideScreen = store.resolveDialectScreen(for: canvas.screen)
        _ = FluxRuntime.renderTheme(
            instance: instance,
            installId: installID,
            canvas: canvas,
            powerFX: powerFX,
            reactiveFX: reactiveFX,
            snapshot: snapshot,
            overrideScreen: overrideScreen
        )
    }

    func renderBoost(
        installID: String,
        canvas: DashCanvas,
        context: BoostEffectContext
    ) -> Bool {
        guard let store,
              let instance = previewInstance(for: installID, from: store),
              instance.program.boostFunctionId != nil else {
            return false
        }
        let overrideScreen = store.resolveDialectScreen(for: canvas.screen)
        return FluxRuntime.renderBoost(
            instance: instance,
            installId: installID,
            canvas: canvas,
            ctx: context,
            overrideScreen: overrideScreen
        ) == nil
    }

    private func previewInstance(for installID: String, from store: HotThemeStore) -> FluxModuleInstance? {
        guard let program = store.compiledProgram(for: installID) else { return nil }
        if let existing: FluxModuleInstance = lock.withLock({
            guard let inst = previewInstances[installID],
                  inst.program.sourceSha256 == program.sourceSha256,
                  inst.program.engineVersion == program.engineVersion else {
                return nil
            }
            return inst
        }) {
            return existing
        }
        guard let created = try? FluxRuntime.instantiate(program: program) else {
            return nil
        }
        lock.withLock {
            previewOrder.removeAll { $0 == installID }
            previewOrder.append(installID)
            previewInstances[installID] = created
            while previewOrder.count > Self.maxCachedInstances {
                let oldest = previewOrder.removeFirst()
                previewInstances.removeValue(forKey: oldest)
            }
        }
        return created
    }
}
