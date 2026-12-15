import AppKit
import SwiftUI
import UsageKit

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
    @State private var selected: String?
    @State private var removing: ClaudeAppProfile?
    @State private var showTrashConfirmation = false
    @State private var advanced = false

    private var diagnostic: String? {
        if let error = model.error { return error }
        if let row = model.rows.first(where: { $0.error != nil }), let error = row.error {
            return row.name + ": " + error
        }
        if let row = model.rows.first(where: { $0.profile != nil && !$0.signature.isValid }) {
            return row.name + ": " + String(localized: "Signature needs repair")
        }
        return nil
    }

    var body: some View {
        SettingsForm {
            Section {
                VStack(spacing: 4) {
                    HStack {
                        Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Menu bar").frame(width: 68)
                        Text("Open").frame(width: 64)
                        Text("Actions").frame(width: 72)
                    }.font(.footnote)
                    List(selection: $selected) {
                        ForEach(model.rows) { row in
                            ClaudeAppSettingsRow(model: model, row: row, remove: { removing = $0 })
                                .tag(row.id).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        }
                    }.settingsList(count: model.rows.count, limit: 5, rowHeight: 52)
                    SettingsListButtons(add: {
                        Button("New App…", systemImage: "plus") { model.showAddSheet = true }
                    }, canRemove: selectedProfile != nil, remove: { removing = selectedProfile })
                }
            } header: { Text("Apps") }
            Section {
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Reopen Dock and Finder launches with the correct profile", isOn: $model.watchdogEnabled)
                        if !model.removedApps.isEmpty {
                            HStack {
                                Text(verbatim: oldCopiesLabel)
                                Spacer()
                                Button("Move to Trash…") { showTrashConfirmation = true }
                            }
                        }
                        Button("Open apps folder") { model.showAppsFolder() }
                    }.padding(.top, 8)
                }
            } footer: {
                if advanced { Text("Keep Claude Usage running to reopen each app with its own sign-in folder.") }
            }
            if let diagnostic { Section { SettingsError(message: diagnostic) } }
        }
        .disabled(model.busy)
        .task { try? ClaudeAppIcon.registerFont(); await model.refresh(); if model.icons.isEmpty { await model.loadIcons() } }
        .sheet(isPresented: $model.showAddSheet, onDismiss: model.presentNextPermissions) { ClaudeAppSheet(model: model, profile: nil) }
        .sheet(item: $model.editing, onDismiss: model.presentNextPermissions) { profile in ClaudeAppSheet(model: model, profile: profile) }
        .sheet(item: $model.permissionsProfile, onDismiss: model.presentNextPermissions) { profile in
            ClaudeAppPermissionsSheet(model: model, profile: profile)
        }
        .alert("Move old copies to Trash?", isPresented: $showTrashConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Move to Trash", role: .destructive) { Task { await model.recycle(model.removedApps) } }
        } message: {
            Text(String(localized: "Old app copies move to Trash; sign-in folders stay. You can restore the copies from Trash.") + "\n" +
                 model.removedApps.map { $0.url.lastPathComponent }.joined(separator: "\n"))
        }
        .alert("Remove Claude App?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Cancel", role: .cancel) { removing = nil }
            Button("Remove", role: .destructive) {
                if let profile = removing { Task { await model.remove(profile) } }
                removing = nil
            }
        } message: {
            if let profile = removing {
                Text(String(localized: "The app moves to removed/ (\(model.paths.removed.path)). The sign-in folder \(model.paths.data(profile.id).path) stays.") + " " +
                     String(localized: "Add the same profile again to restore it."))
            }
        }
    }

    private var selectedProfile: ClaudeAppProfile? {
        model.rows.first { $0.id == selected && !$0.running }?.profile
    }

    private var oldCopiesLabel: String {
        let gigabytes = (Double(model.removedApps.reduce(Int64(0)) { $0 + $1.bytes }) / 1_000_000_000)
            .formatted(.number.precision(.fractionLength(2)))
        return String(localized: "Old copies: \(model.removedApps.count) · \(gigabytes) GB")
    }
}

@MainActor
private struct ClaudeAppSettingsRow: View {
    let model: ClaudeAppsModel
    let row: ClaudeAppRow
    let remove: (ClaudeAppProfile) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ClaudeAppArtwork(image: model.icons[row.id] ?? model.icons["main"], size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.name).lineLimit(1).help(row.name)
                if let status { Text(verbatim: status).font(.footnote).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Menu bar", isOn: Binding(get: { row.menuBarEnabled }, set: { value in
                Task { await model.setMenuBar(value, row: row) }
            }))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini).frame(width: 68)
            .disabled(row.error != nil || row.dataDirectory == nil)
            if let legacy = row.legacy {
                Button("Convert") { Task { await model.convert(legacy) } }
                    .frame(width: 64).disabled(legacy.slug == nil || row.running)
            } else {
                Button(row.running ? String(localized: "Show") : String(localized: "Open")) {
                    Task { await model.open(row.profile) }
                }.frame(width: 64)
            }
            Menu {
                if let error = row.error { Text(verbatim: error) }
                if model.restartNeeded.contains(row.id) {
                    Button("Restart to apply") { Task { await model.restart(row) } }
                }
                if let profile = row.profile {
                    Button("Edit…") { model.editing = profile }
                    Button("Permissions…") { model.showPermissions(profile) }
                    Button("Rebuild") { Task { await model.rebuild(profile) } }.disabled(row.running)
                    Button("Remove…", role: .destructive) { remove(profile) }.disabled(row.running)
                }
                Button("Show in Finder") {
                    if let profile = row.profile { model.showInFinder(profile) }
                    else if !model.isQA { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.bundlePath)]) }
                }
                Button("Open Sign-in Folder") { model.showSignInFolder(row) }
            } label: { Text("…") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 72)
            .accessibilityLabel(Text("App actions"))
        }.frame(height: 52)
    }

    private var status: String? {
        if row.legacy != nil { return String(localized: "Old launcher") }
        if row.permissionsNeeded { return String(localized: "Needs permissions") }
        if row.updateReady || model.restartNeeded.contains(row.id) {
            return String(localized: "Update ready")
        }
        return row.running ? String(localized: "Running") : nil
    }
}
