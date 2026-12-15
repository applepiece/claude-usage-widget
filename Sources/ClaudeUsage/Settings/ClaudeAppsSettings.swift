import AppKit
import SwiftUI
import UsageKit

/// Custom chrome uses the same bundled Remixicon font as the badges.
struct ClaudeAppGlyph: View {
    let character: String
    var body: some View { Text(verbatim: character).font(.custom("remixicon", size: 16)).accessibilityHidden(true) }
}

struct ClaudeAppArtwork: View {
    let image: NSImage?
    let size: CGFloat
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high) }
            else { RoundedRectangle(cornerRadius: size * 0.22).fill(.quaternary) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
    }
}

@MainActor
struct ClaudeAppsSettings: View {
    @Bindable var model: ClaudeAppsModel
    @State private var removing: ClaudeAppProfile?
    @State private var trashCopies: [ClaudeRemovedApp] = []
    @State private var showTrashConfirmation = false
    @State private var advanced = false

    var body: some View {
        SettingsPage {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Claude Apps")).font(.title2.weight(.semibold))
                    Text(String(localized: "One Claude for each account, each with its own icon."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                newAppButton.buttonStyle(.borderedProminent)
            }
            banner
            SettingsItemList(count: model.rows.count, limit: 5, rowHeight: 52) {
                VStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                        ClaudeAppSettingsRow(model: model, row: row, remove: { removing = $0 })
                            .padding(.horizontal, 12).frame(height: 52)
                            .background(model.highlightedID == row.id ? Color.accentColor.opacity(0.12) : .clear)
                            .overlay(alignment: .top) { if index > 0 { Divider().padding(.leading, 60) } }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator.opacity(0.4)))
            if model.profiles.isEmpty {
                VStack(spacing: 10) {
                    ClaudeAppArtwork(image: model.icons["sample"], size: 48)
                    Text(String(localized: "Add a Claude for another account")).font(.headline)
                    newAppButton
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            if let error = model.error {
                SettingsError(message: error)
            }
            DisclosureGroup(String(localized: "Advanced"), isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle(String(localized: "Reopen Dock and Finder launches with the correct profile"), isOn: $model.watchdogEnabled)
                        SettingsHelp(text: String(localized: "Keep Claude Usage running to protect Dock and Finder launches. Each app keeps its own sign-in folder."))
                    }
                    if !model.removedApps.isEmpty {
                        HStack {
                            Text(verbatim: oldCopiesLabel).foregroundStyle(.secondary)
                            Spacer()
                            Button(String(localized: "Move to Trash…")) {
                                trashCopies = model.removedApps
                                showTrashConfirmation = true
                            }
                        }
                    }
                    Button(String(localized: "Open apps folder")) { model.showAppsFolder() }
                }.font(.callout).controlSize(.small).padding(.top, 8)
            }.font(.callout).foregroundStyle(.secondary)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.busy)
        .task { try? ClaudeAppIcon.registerFont(); await model.refresh(); if model.icons.isEmpty { await model.loadIcons() } }
        .sheet(isPresented: $model.showAddSheet, onDismiss: model.presentNextPermissions) { ClaudeAppSheet(model: model, profile: nil) }
        .sheet(item: $model.editing, onDismiss: model.presentNextPermissions) { profile in ClaudeAppSheet(model: model, profile: profile) }
        .sheet(item: $model.permissionsProfile, onDismiss: model.presentNextPermissions) { profile in
            ClaudeAppPermissionsSheet(model: model, profile: profile)
        }
        .sheet(isPresented: $showTrashConfirmation) { trashConfirmation }
        .alert(String(localized: "Remove Claude App?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(String(localized: "Cancel"), role: .cancel) { removing = nil }
            Button(String(localized: "Remove"), role: .destructive) {
                if let profile = removing { Task { await model.remove(profile) } }
                removing = nil
            }
        } message: {
            if let profile = removing {
                Text(String(localized: "The app moves to removed/ (\(model.paths.removed.path)). The sign-in folder \(model.paths.data(profile.id).path) stays."))
            }
        }
    }

    private var newAppButton: some View {
        Button { model.showAddSheet = true } label: {
            HStack(spacing: 5) { ClaudeAppGlyph(character: "\u{ea13}"); Text(String(localized: "New App")) }
        }
    }

    @ViewBuilder private var banner: some View {
        let legacy = model.rows.compactMap(\.legacy)
        let updates = model.rows.filter(\.updateReady)
        let problems = model.rows.filter { $0.profile != nil && !$0.signature.isValid }
        if !legacy.isEmpty {
            bannerRow(legacy.count == 1 ? String(localized: "1 old launcher found") : String(localized: "\(legacy.count) old launchers found"),
                      action: String(localized: "Convert")) {
                if let launcher = legacy.first { Task { await model.convert(launcher) } }
            }
        } else if !updates.isEmpty {
            bannerRow(updates.count == 1 ? String(localized: "Claude \(model.sourceVersion) ready for 1 app") :
                        String(localized: "Claude \(model.sourceVersion) ready for \(updates.count) apps"), action: String(localized: "Update now")) {
                Task { await model.updateStoppedApps() }
            }
        } else if !problems.isEmpty {
            bannerRow(String(localized: "A Claude app needs repair"), action: String(localized: "Repair")) { Task { await model.repair() } }
        }
    }

    private func bannerRow(_ title: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ClaudeAppGlyph(character: "\u{eca1}").foregroundStyle(Color.accentColor)
            Text(verbatim: title).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action, action: perform).controlSize(.small)
        }.padding(12).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var oldCopiesLabel: String {
        let gigabytes = (Double(model.removedApps.reduce(Int64(0)) { $0 + $1.bytes }) / 1_000_000_000)
            .formatted(.number.precision(.fractionLength(2)))
        return String(localized: "Old copies: \(model.removedApps.count) · \(gigabytes) GB")
    }

    private var trashConfirmation: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "Move old copies to Trash?")).font(.headline)
            Text(String(localized: "Only these old app copies will move to Trash. Your sign-in folders stay."))
            SettingsPages(items: trashCopies, id: \.id, pageSize: 5) { copy in
                Text(verbatim: copy.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .help(copy.url.lastPathComponent).textSelection(.enabled).frame(height: 28)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { showTrashConfirmation = false }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Move to Trash"), role: .destructive) {
                    let copies = trashCopies
                    showTrashConfirmation = false
                    Task { await model.recycle(copies) }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 440)
    }
}

@MainActor
private struct ClaudeAppSettingsRow: View {
    let model: ClaudeAppsModel
    let row: ClaudeAppRow
    let remove: (ClaudeAppProfile) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ClaudeAppArtwork(image: model.icons[row.id] ?? model.icons["main"], size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.name).font(.body).lineLimit(1).help(row.name)
                HStack(spacing: 5) {
                    Circle().fill(row.running ? Color.green : Color.secondary)
                        .frame(width: 5, height: 5).accessibilityHidden(true)
                    Text(verbatim: status).font(.caption)
                        .foregroundStyle(row.error != nil || (row.profile != nil && !row.signature.isValid) ? Color.red : Color.secondary)
                        .lineLimit(1).help(status)
                    if row.permissionsNeeded, let profile = row.profile {
                        Button(String(localized: "Permissions")) { model.showPermissions(profile) }
                            .buttonStyle(.link).font(.caption).fixedSize()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                ClaudeAppGlyph(character: "\u{eea1}").foregroundStyle(.secondary)
                Toggle(String(localized: "Show in menu bar"), isOn: Binding(get: { row.menuBarEnabled }, set: { value in
                    Task { await model.setMenuBar(value, row: row) }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .accessibilityLabel(String(localized: "Show in menu bar"))
            }
            .help(String(localized: "Show in menu bar"))
            .disabled(row.error != nil || row.dataDirectory == nil)
            if let legacy = row.legacy {
                Button(String(localized: "Convert")) { Task { await model.convert(legacy) } }
                    .controlSize(.small).frame(width: 64).disabled(legacy.slug == nil || row.running)
                Color.clear.frame(width: 20)
            } else {
                Button(model.restartNeeded.contains(row.id) ? String(localized: "Restart") :
                       (row.running ? String(localized: "Show") : String(localized: "Open"))) {
                    Task {
                        if model.restartNeeded.contains(row.id) { await model.restart(row) }
                        else { await model.open(row.profile) }
                    }
                }.controlSize(.small).frame(width: 64)
                Menu {
                    Button(row.running ? String(localized: "Show") : String(localized: "Open")) {
                        Task { await model.open(row.profile) }
                    }
                    if let profile = row.profile {
                        Button(String(localized: "Edit…")) { model.editing = profile }
                        Button(String(localized: "Permissions…")) { model.showPermissions(profile) }
                    }
                    Button(String(localized: "Show in Finder")) {
                        if let profile = row.profile { model.showInFinder(profile) }
                        else if !model.isQA { NSWorkspace.shared.activateFileViewerSelecting([ClaudeAppDisk.source]) }
                    }
                    Button(String(localized: "Open Sign-in Folder")) { model.showSignInFolder(row) }
                    if let profile = row.profile {
                        Button(String(localized: "Rebuild")) { Task { await model.rebuild(profile) } }.disabled(row.running)
                        Divider()
                        Button(String(localized: "Remove…"), role: .destructive) { remove(profile) }.disabled(row.running)
                    }
                } label: { ClaudeAppGlyph(character: "\u{ef78}") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20)
                .accessibilityLabel(String(localized: "App actions"))
                .help(String(localized: "App actions"))
            }
        }
    }

    private var status: String {
        if let error = row.error { return error }
        if row.profile != nil && !row.signature.isValid { return String(localized: "Signature needs repair") }
        if model.restartNeeded.contains(row.id) { return String(localized: "Restart to apply") }
        if row.updateReady && row.running { return String(localized: "Update ready · applies when you quit") }
        let state = row.running ? String(localized: "Running") : String(localized: "Not running")
        if row.isMain { return String(localized: "Main app") + " · " + state }
        if row.legacy != nil { return String(localized: "Launcher (old)") + " · " + state }
        let signIn = row.signedIn ? String(localized: "Signed in") : String(localized: "Not signed in yet")
        return String(localized: "\(state) · \(signIn)")
    }
}
