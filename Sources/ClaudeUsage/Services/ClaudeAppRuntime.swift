import AppKit
import Darwin
import Observation
import UsageKit
import os

@MainActor
enum ClaudeAppRuntime {
    static func arguments(of process: pid_t) throws -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, process]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            throw ClaudeAppFailure(String(localized: "Could not read the Claude process arguments."))
        }
        var buffer = Data(count: size)
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }
        guard result == 0, let arguments = ClaudeProcessArguments.parse(buffer.prefix(size)) else {
            throw ClaudeAppFailure(String(localized: "Could not read the Claude process arguments."))
        }
        return arguments
    }

    static func bundleIsRunning(_ url: URL) -> Bool {
        NSWorkspace.shared.runningApplications.contains { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
    }

    static func applications(profile: ClaudeAppProfile?, paths: ClaudeAppPaths) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, let arguments = try? arguments(of: app.processIdentifier) else { return false }
            let directory = ClaudeProcessArguments.userDataDirectory(in: arguments)
            if let profile {
                guard let directory else { return false }
                return URL(fileURLWithPath: directory).standardizedFileURL == paths.data(profile.id)
            }
            return app.bundleURL?.standardizedFileURL == ClaudeAppDisk.source && directory == nil
        }
    }

    static func open(_ profile: ClaudeAppProfile?, paths: ClaudeAppPaths) async throws {
        if let running = applications(profile: profile, paths: paths).first {
            running.activate(options: [.activateAllWindows])
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        if let profile { configuration.arguments = ["--user-data-dir=\(paths.data(profile.id).path)"] }
        _ = try await NSWorkspace.shared.openApplication(at: profile.map(paths.bundle) ?? ClaudeAppDisk.source, configuration: configuration)
    }

    static func waitForExit(_ apps: [NSRunningApplication], seconds: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(seconds * 1000)))
        while apps.contains(where: { !$0.isTerminated }), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return apps.allSatisfy(\.isTerminated)
    }

    static func restart(_ profile: ClaudeAppProfile?, paths: ClaudeAppPaths) async throws {
        let running = applications(profile: profile, paths: paths)
        for app in running { _ = app.terminate() }
        guard await waitForExit(running, seconds: 15) else {
            throw ClaudeAppFailure(String(localized: "Claude did not quit within 15 seconds. Quit it manually, then open it again."))
        }
        try await open(profile, paths: paths)
    }
}

struct ClaudeAppRow: Identifiable, Sendable {
    let id: String
    let name: String
    let profile: ClaudeAppProfile?
    let legacy: ClaudeLegacyApp?
    let bundlePath: String
    let dataDirectory: String?
    var menuBarEnabled: Bool
    var running: Bool
    let version: String
    var error: String?
    var signedIn = false
    var signature: ClaudeAppSignature = .missing
    var sourceVersion: String?
    var updateReady = false
    var bundleIdentifier: String?
    var signingMode: String?
    var permissionsRevision: String?
    var permissionsNeeded = false
    var isMain: Bool { id == "main" }
}

@MainActor @Observable
final class ClaudeAppsModel {
    let isQA: Bool
    let paths: ClaudeAppPaths
    var rows: [ClaudeAppRow] = []
    var profiles: [ClaudeAppProfile] = []
    var busy = false
    var error: String?
    var showAddSheet = false
    var editing: ClaudeAppProfile?
    var permissionsProfile: ClaudeAppProfile?
    @ObservationIgnored var onPermissionsNeeded: (() -> Void)?
    private var shownPermissions: [String: String] = [:]
    var restartNeeded = Set<String>()
    var installStep: ClaudeAppInstallStep?
    var highlightedID: String?
    var removedApps: [ClaudeRemovedApp] = []
    var sourceVersion = "—"
    var icons: [String: NSImage] = [:]
    var qaProgress = false
    var watchdogEnabled: Bool {
        didSet { if !isQA { defaults.set(watchdogEnabled, forKey: "claudeAppsWatchdog") } }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let installer: ClaudeAppInstaller
    @ObservationIgnored private var monitor: ClaudeAppMonitor?
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var repairPending = false
    @ObservationIgnored private let logger = Logger(subsystem: "com.heng.claude-usage-widget", category: "ClaudeApps")

    init(isQA: Bool, defaults: UserDefaults) {
        self.isQA = isQA
        self.defaults = defaults
        paths = ClaudeAppPaths(home: isQA ? URL(fileURLWithPath: "/ClaudeApps-QA") : FileManager.default.homeDirectoryForCurrentUser)
        installer = ClaudeAppInstaller(paths: paths, defaults: defaults)
        watchdogEnabled = isQA || defaults.object(forKey: "claudeAppsWatchdog") == nil || defaults.bool(forKey: "claudeAppsWatchdog")
        shownPermissions = isQA ? [:] : defaults.dictionary(forKey: "claudeAppsPermissionsShown") as? [String: String] ?? [:]
        if isQA { loadSamples() }
    }

    private func loadSamples() {
        profiles = [ClaudeAppProfile(id: "work", name: "Work", badge: .glyph("star-fill"), colorHex: "FF8A00"),
                    ClaudeAppProfile(id: "personal", name: "Personal", badge: .letters("PH"), colorHex: "3E63DD")]
        rows = [ClaudeAppRow(id: "main", name: String(localized: "Claude"), profile: nil, legacy: nil,
                             bundlePath: ClaudeAppDisk.source.path, dataDirectory: paths.mainData.path,
                             menuBarEnabled: true, running: true, version: "19.9904.0", signedIn: true,
                             bundleIdentifier: ClaudeAppDisk.bundleID)]
        sourceVersion = "19.9904.0"
        for profile in profiles {
            rows.append(ClaudeAppRow(id: profile.id, name: profile.name, profile: profile, legacy: nil,
                                     bundlePath: paths.bundle(profile).path, dataDirectory: paths.data(profile.id).path,
                                     menuBarEnabled: profile.id != "work", running: profile.id == "work", version: "19.9903.1",
                                     signedIn: profile.id == "work", signature: .adhocOK, sourceVersion: "19.9903.1", updateReady: true,
                                     bundleIdentifier: ClaudeAppSigning.bundleIdentifier(slug: profile.id), signingMode: "adhoc",
                                     permissionsRevision: "qa-\(profile.id)", permissionsNeeded: profile.id == "work"))
        }
        let old = ClaudeLegacyApp(name: "Team", bundlePath: paths.applications.appendingPathComponent("Claude (Team).app").path,
                                  dataDirectory: paths.data("team").path, slug: "team", error: nil)
        rows.append(ClaudeAppRow(id: old.id, name: old.name, profile: nil, legacy: old, bundlePath: old.bundlePath,
                                 dataDirectory: old.dataDirectory, menuBarEnabled: true, running: false, version: "—"))
    }

    func configureQA(target: String?) {
        guard isQA else { return }
        if target == "settings-claude-apps-empty" { profiles = []; rows = rows.filter(\.isMain) }
        if target == "claude-app-permissions" { permissionsProfile = profiles.first }
        if target == "add-claude-app-progress" { qaProgress = true; installStep = .signing }
    }

    func loadIcons() async {
        let profiles = profiles
        let isQA = isQA
        let rendered = await Task.detached {
            var result: [String: CGImage] = [:]
            result["main"] = try? isQA ? ClaudeAppIcon.sampleBase() : ClaudeAppIcon.largestImage(at: ClaudeAppIcon.sourceIcon)
            for profile in profiles {
                result[profile.id] = try? ClaudeAppIcon.render(badge: profile.badge, colorHex: profile.colorHex, isQA: isQA)
            }
            result["sample"] = try? ClaudeAppIcon.render(badge: .glyph("star-fill"), colorHex: "FF8A00", isQA: isQA)
            return result
        }.value
        icons = rendered.mapValues { NSImage(cgImage: $0, size: NSSize(width: 128, height: 128)) }
    }

    func start() {
        if isQA { Task { await loadIcons() }; return }
        guard monitor == nil else { return }
        monitor = ClaudeAppMonitor(model: self)
        monitor?.start()
        Task { await refresh(); await repair() }
    }

    func refresh() async {
        guard !isQA else { return }
        // A save must wait for an older snapshot, then load its own committed data.
        while loading {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        loading = true
        defer { loading = false }
        let disk = installer.disk
        do {
            let loaded = try await Task.detached {
                let profiles = try ClaudeAppStore.read(from: disk.paths.store)
                let legacy = try disk.legacyApps()
                let sourceVersion = disk.version(at: ClaudeAppDisk.source)
                var rows: [ClaudeAppRow] = []
                func row(id: String, name: String, profile: ClaudeAppProfile?, legacy: ClaudeLegacyApp?, bundle: URL, directory: URL?) -> ClaudeAppRow {
                    var enabled = true
                    var error = legacy?.error
                    if let directory {
                        do { enabled = try ClaudeDesktopConfig.menuBarEnabled(in: directory) }
                        catch let failure { error = failure.localizedDescription }
                    }
                    let stamp = profile.flatMap { disk.stamp($0.id) }
                    return ClaudeAppRow(id: id, name: name, profile: profile, legacy: legacy, bundlePath: bundle.path,
                                        dataDirectory: directory?.path, menuBarEnabled: enabled, running: false,
                                        version: disk.version(at: bundle), error: error,
                                        signedIn: ClaudeAppSignIn.isSignedIn(config: directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("config.json")) }),
                                        signature: profile == nil ? .missing : disk.signature(at: bundle), sourceVersion: stamp?.sourceVersion,
                                        updateReady: profile != nil && sourceVersion != "—" && stamp?.sourceVersion != sourceVersion,
                                        bundleIdentifier: try? disk.info(at: bundle)["CFBundleIdentifier"] as? String,
                                        signingMode: stamp?.signingMode, permissionsRevision: stamp?.permissionsRevision)
                }
                rows.append(row(id: "main", name: String(localized: "Claude"), profile: nil, legacy: nil,
                                bundle: ClaudeAppDisk.source, directory: disk.paths.mainData))
                for profile in profiles where !legacy.contains(where: { $0.bundlePath == disk.paths.bundle(profile).path }) {
                    rows.append(row(id: profile.id, name: profile.name, profile: profile, legacy: nil,
                                    bundle: disk.paths.bundle(profile), directory: disk.paths.data(profile.id)))
                }
                for launcher in legacy {
                    rows.append(row(id: launcher.id, name: launcher.name, profile: nil, legacy: launcher,
                                    bundle: URL(fileURLWithPath: launcher.bundlePath), directory: launcher.dataDirectory.map { URL(fileURLWithPath: $0) }))
                }
                return (profiles, rows, sourceVersion, try disk.removedApps())
            }.value
            let iconsChanged = profiles != loaded.0 || sourceVersion != loaded.2 || icons.isEmpty
            profiles = loaded.0
            sourceVersion = loaded.2
            removedApps = loaded.3
            rows = loaded.1.map { row in
                var row = row
                row.permissionsNeeded = row.permissionsRevision.map { shownPermissions[row.id] != $0 } ?? false
                let profile = row.profile ?? row.legacy?.slug.map { ClaudeAppProfile(id: $0, name: row.name, badge: .glyph("star-fill"), colorHex: "FF8A00") }
                row.running = (row.isMain || profile != nil ? !ClaudeAppRuntime.applications(profile: profile, paths: paths).isEmpty : false) ||
                    (!row.isMain && ClaudeAppRuntime.bundleIsRunning(URL(fileURLWithPath: row.bundlePath)))
                return row
            }
            restartNeeded = restartNeeded.filter { id in rows.contains { $0.id == id && $0.running } }
            error = nil
            if iconsChanged { await loadIcons() }
            presentNextPermissions()
        } catch { self.error = error.localizedDescription }
    }

    func save(_ profile: ClaudeAppProfile, menuBarEnabled: Bool, openWhenReady: Bool, quitAndApply: Bool) async -> Bool {
        guard !busy else { return false }
        busy = true
        error = nil
        defer { installStep = nil; finishOperation() }
        do {
            if isQA { return true }
            // Reject malformed existing preferences before committing a new bundle.
            _ = try ClaudeDesktopConfig.menuBarEnabled(in: paths.data(profile.id))
            let previous = profiles.first { $0.id == profile.id } ?? profile
            if quitAndApply {
                let running = ClaudeAppRuntime.applications(profile: previous, paths: paths)
                for app in running { _ = app.terminate() }
                guard await ClaudeAppRuntime.waitForExit(running, seconds: 15) else {
                    throw ClaudeAppFailure(String(localized: "Claude did not quit within 15 seconds. Quit it manually, then open it again."))
                }
            }
            try await installer.install(profile) { [weak self] step in self?.installStep = step }
            try await writeMenuBar(menuBarEnabled, directory: paths.data(profile.id))
            if openWhenReady { try await ClaudeAppRuntime.open(profile, paths: paths) }
            await refresh()
            highlightedID = profile.id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.highlightedID == profile.id { self?.highlightedID = nil }
            }
            return true
        } catch { await refresh(); self.error = error.localizedDescription; return false }
    }

    func rebuild(_ profile: ClaudeAppProfile) async {
        await perform { if !self.isQA { try await self.installer.install(profile) } }
    }

    func updateStoppedApps() async {
        await perform {
            guard !self.isQA else { return }
            for row in self.rows where row.updateReady && !row.running {
                if let profile = row.profile { try await self.installer.install(profile) }
            }
        }
    }

    func convert(_ legacy: ClaudeLegacyApp) async {
        await perform {
            guard !self.isQA else { return }
            try await self.installer.convert(legacy)
        }
    }

    func remove(_ profile: ClaudeAppProfile) async {
        await perform {
            guard !self.isQA else { return }
            try await self.installer.remove(profile)
        }
    }

    func open(_ profile: ClaudeAppProfile?) async {
        await perform {
            guard !self.isQA else { return }
            try await ClaudeAppRuntime.open(profile, paths: self.paths)
        }
    }

    func restart(_ row: ClaudeAppRow) async {
        await perform {
            guard !self.isQA else { return }
            let profile = row.profile ?? row.legacy?.slug.map { ClaudeAppProfile(id: $0, name: row.name, badge: .glyph("star-fill"), colorHex: "FF8A00") }
            if let legacy = row.legacy, let profile {
                // Until conversion, restart the original executable with this
                // launcher's data directory; do not run the applet a second time.
                let running = ClaudeAppRuntime.applications(profile: profile, paths: self.paths)
                for app in running { _ = app.terminate() }
                guard await ClaudeAppRuntime.waitForExit(running, seconds: 15) else {
                    throw ClaudeAppFailure(String(localized: "Claude did not quit within 15 seconds. Quit it manually, then open it again."))
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.arguments = ["--user-data-dir=\(legacy.dataDirectory ?? self.paths.data(profile.id).path)"]
                _ = try await NSWorkspace.shared.openApplication(at: ClaudeAppDisk.source, configuration: configuration)
            } else if let profile {
                let running = ClaudeAppRuntime.applications(profile: profile, paths: self.paths)
                for app in running { _ = app.terminate() }
                guard await ClaudeAppRuntime.waitForExit(running, seconds: 15) else {
                    throw ClaudeAppFailure(String(localized: "Claude did not quit within 15 seconds. Quit it manually, then open it again."))
                }
                let disk = self.installer.disk
                let signing = try await self.installer.signingChoice()
                if try await Task.detached(operation: { try disk.needsRepair(profile, signingMode: signing.mode) }).value {
                    try await self.installer.install(profile)
                }
                try await ClaudeAppRuntime.open(profile, paths: self.paths)
            } else { try await ClaudeAppRuntime.restart(nil, paths: self.paths) }
            self.restartNeeded.remove(row.id)
        }
    }

    func setMenuBar(_ enabled: Bool, row: ClaudeAppRow) async {
        await perform {
            guard let directory = row.dataDirectory else { return }
            if !self.isQA {
                try await self.writeMenuBar(enabled, directory: URL(fileURLWithPath: directory))
            } else if let index = self.rows.firstIndex(where: { $0.id == row.id }) { self.rows[index].menuBarEnabled = enabled }
            if row.running { self.restartNeeded.insert(row.id) }
        }
    }

    private func writeMenuBar(_ enabled: Bool, directory: URL) async throws {
        let disk = installer.disk
        try await Task.detached {
            let lock = try ClaudeAppMutationLock(disk: disk)
            defer { lock.unlock() }
            try disk.requireSafe(ClaudeDesktopConfig.file(in: directory))
            try ClaudeDesktopConfig.setMenuBarEnabled(enabled, in: directory)
        }.value
    }

    /// Called only after the confirmation has displayed this exact snapshot.
    func recycle(_ copies: [ClaudeRemovedApp]) async {
        await perform {
            guard !self.isQA else { return }
            let lock = try ClaudeAppMutationLock(disk: self.installer.disk)
            defer { lock.unlock() }
            for copy in copies {
                try self.installer.disk.requireSafe(copy.url)
                guard copy.url.deletingLastPathComponent() == self.paths.removed, copy.url.pathExtension == "app",
                      !ClaudeAppRuntime.bundleIsRunning(copy.url) else {
                    throw ClaudeAppFailure(String(localized: "An old copy cannot be moved to Trash right now."))
                }
            }
            _ = try await NSWorkspace.shared.recycle(copies.map(\.url))
        }
    }

    func showSignInFolder(_ row: ClaudeAppRow) {
        guard !isQA, let path = row.dataDirectory else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func showAppsFolder() {
        guard !isQA else { return }
        NSWorkspace.shared.open(paths.applications)
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { finishOperation() }
        do { try await action(); await refresh() }
        catch { await refresh(); self.error = error.localizedDescription }
    }

    private func finishOperation() {
        busy = false
        presentNextPermissions()
        if repairPending {
            repairPending = false
            Task { await repair() }
        }
    }

    func repair() async {
        guard !isQA else { return }
        guard !busy else { repairPending = true; return }
        busy = true
        defer { finishOperation() }
        let disk = installer.disk
        do {
            let profiles = try ClaudeAppStore.read(from: paths.store)
            let signing = try await installer.signingChoice()
            var failures: [String] = []
            for profile in profiles {
                guard !ClaudeAppRuntime.bundleIsRunning(paths.bundle(profile)),
                      ClaudeAppRuntime.applications(profile: profile, paths: paths).isEmpty else { continue }
                do {
                    if try await Task.detached(operation: { try disk.needsRepair(profile, signingMode: signing.mode) }).value {
                        try await installer.install(profile)
                        logger.info("Rebuilt Claude app: \(profile.id, privacy: .public)")
                    }
                } catch {
                    failures.append(error.localizedDescription)
                    logger.error("Claude Apps repair failed for \(profile.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
            await refresh()
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        } catch {
            self.error = error.localizedDescription
            logger.error("Claude Apps repair failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func showPermissions(_ profile: ClaudeAppProfile) {
        permissionsProfile = profile
    }

    func permissionsShown(_ profile: ClaudeAppProfile) {
        guard let index = rows.firstIndex(where: { $0.id == profile.id }),
              let revision = rows[index].permissionsRevision else { return }
        shownPermissions[profile.id] = revision
        rows[index].permissionsNeeded = false
        if !isQA { defaults.set(shownPermissions, forKey: "claudeAppsPermissionsShown") }
    }

    func presentNextPermissions() {
        guard !isQA, onPermissionsNeeded != nil, !busy, !showAddSheet, editing == nil, permissionsProfile == nil,
              let profile = rows.first(where: { $0.permissionsNeeded })?.profile else { return }
        onPermissionsNeeded?()
        permissionsProfile = profile
    }

    func showInFinder(_ profile: ClaudeAppProfile) {
        guard !isQA else { return }
        NSWorkspace.shared.activateFileViewerSelecting([paths.bundle(profile)])
    }
}

@MainActor
private final class ClaudeAppMonitor: NSObject {
    weak var model: ClaudeAppsModel?
    private var repairTimer: Timer?
    private var lastRedirect: [String: ContinuousClock.Instant] = [:]
    private var redirecting = Set<String>()
    private let logger = Logger(subsystem: "com.heng.claude-usage-widget", category: "ClaudeAppsWatchdog")

    init(model: ClaudeAppsModel) { self.model = model }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(launched), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminated), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        repairTimer = Timer.scheduledTimer(timeInterval: 600, target: self, selector: #selector(periodicRepair), userInfo: nil, repeats: true)
        repairTimer?.tolerance = 10
    }

    @objc private func periodicRepair() { Task { await model?.refresh(); await model?.repair() } }

    @objc private func terminated(_ notification: Notification) {
        guard let model, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let managed = model.profiles.first { model.paths.bundle($0).standardizedFileURL == app.bundleURL?.standardizedFileURL }
        Task {
            await model.refresh()
            if managed != nil, !redirecting.contains(managed?.id ?? "") { await model.repair() }
        }
    }

    @objc private func launched(_ notification: Notification) {
        guard let model, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let profile = model.profiles.first { model.paths.bundle($0).standardizedFileURL == app.bundleURL?.standardizedFileURL }
        Task {
            if let profile, model.watchdogEnabled { await redirectIfNeeded(app, profile: profile, model: model) }
            await model.refresh()
        }
    }

    private func redirectIfNeeded(_ app: NSRunningApplication, profile: ClaudeAppProfile, model: ClaudeAppsModel) async {
        guard !redirecting.contains(profile.id) else { return }
        let now = ContinuousClock.now
        if let last = lastRedirect[profile.id], now - last < .seconds(10) { return }
        do {
            // A fast single-instance-lock exit can happen before argv is readable.
            // It still needs a relaunch. Other argv failures must not kill an app.
            var arguments: [String]?
            for _ in 0..<3 {
                if app.isTerminated { break }
                if let read = try? ClaudeAppRuntime.arguments(of: app.processIdentifier) { arguments = read; break }
                try await Task.sleep(for: .milliseconds(100))
            }
            if let arguments {
                guard ClaudeProcessArguments.userDataDirectory(in: arguments) == nil else { return }
            } else if !app.isTerminated {
                throw ClaudeAppFailure(String(localized: "Could not read the Claude process arguments."))
            }
            lastRedirect[profile.id] = now
            redirecting.insert(profile.id)
            defer { redirecting.remove(profile.id) }
            if !app.isTerminated { _ = app.forceTerminate() }
            guard await ClaudeAppRuntime.waitForExit([app], seconds: 3) else {
                throw ClaudeAppFailure(String(localized: "Claude did not stop in time to reopen the correct profile."))
            }
            try await ClaudeAppRuntime.open(profile, paths: model.paths)
        } catch {
            model.error = error.localizedDescription
            logger.error("Claude Apps watchdog: \(error.localizedDescription, privacy: .public)")
        }
    }
}
