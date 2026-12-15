import AppKit
import SwiftUI
import UsageKit

@MainActor
struct ClaudeAppPermissionsSheet: View {
    let model: ClaudeAppsModel
    let profile: ClaudeAppProfile
    @Environment(\.dismiss) private var dismiss
    @State private var icon: NSImage?
    @State private var openedSettings = false
    @State private var error: String?

    private var row: ClaudeAppRow? { model.rows.first { $0.id == profile.id } }
    private var appName: String { "Claude (\(profile.name))" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ClaudeAppDragTile(bundle: model.paths.bundle(profile), name: appName,
                                  icon: icon ?? model.icons[profile.id], isQA: model.isQA)
                    .frame(width: 80, height: 80)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Let Claude (\(profile.name)) use your Mac"))
                        .font(.headline).lineLimit(2).help(appName)
                    Text(String(localized: "Drag the icon into the list, or click + and choose it."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(ClaudeAppPrivacyPane.allCases) { pane in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: pane.title).font(.callout.weight(.medium))
                            Text(verbatim: pane.explanation).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1).help(pane.title + " · " + pane.explanation)
                        Spacer(minLength: 0)
                        Button(String(localized: "Open Settings")) {
                            error = nil
                            if model.isQA { openedSettings = true; return }
                            do {
                                try ClaudeAppPermissions.open(pane, bundle: model.paths.bundle(profile))
                                openedSettings = true
                            } catch { self.error = error.localizedDescription }
                        }.controlSize(.small).fixedSize()
                            .accessibilityLabel(String(localized: "Open \(pane.title) Settings"))
                    }
                    .frame(height: 44)
                    .overlay(alignment: .bottom) { if pane != .allFiles { Divider() } }
                }
            }
            if row?.signingMode == "adhoc" {
                Text(String(localized: "This Mac has no signing certificate, so you will need to add it again after Claude updates."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = error ?? model.error { SettingsError(message: error) }
            Divider()
            HStack {
                Button(String(localized: "Copy app path")) {
                    guard !model.isQA else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.paths.bundle(profile).path, forType: .string)
                }
                Spacer()
                if openedSettings {
                    Button {
                        if let row { Task { await model.restart(row) } }
                    } label: {
                        Text(String(localized: "Restart Claude (\(profile.name))")).lineLimit(1).truncationMode(.middle)
                    }
                    .help(String(localized: "Restart Claude (\(profile.name))"))
                    .disabled(model.busy || row == nil)
                }
                Button(String(localized: "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }.controlSize(.small)
        }
        .padding(20).frame(width: 520)
        .onExitCommand { dismiss() }
        .onAppear {
            if !model.isQA { icon = NSWorkspace.shared.icon(forFile: model.paths.bundle(profile).path) }
            model.permissionsShown(profile)
        }

    }
}

/// A real file-URL drag source, which System Settings privacy lists accept.
/// QA deliberately has no pasteboard or filesystem effects.
@MainActor
private struct ClaudeAppDragTile: NSViewRepresentable {
    let bundle: URL
    let name: String
    let icon: NSImage?
    let isQA: Bool

    func makeNSView(context: Context) -> Tile { Tile() }
    func updateNSView(_ view: Tile, context: Context) {
        view.bundle = bundle
        view.name = name
        view.icon = icon
        view.isQA = isQA
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(name)
        view.setAccessibilityHelp(String(localized: "Drag the icon into the list, or click + and choose it."))
        view.needsDisplay = true
    }

    final class Tile: NSView, NSDraggingSource {
        var bundle: URL?
        var name = ""
        var icon: NSImage?
        var isQA = false
        private var mouseDownPoint: NSPoint?
        private var iconFrame: NSRect {
            NSRect(x: (bounds.width - 64) / 2, y: (bounds.height - 64) / 2, width: 64, height: 64)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            icon?.draw(in: iconFrame)

        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) { mouseDownPoint = convert(event.locationInWindow, from: nil) }
        override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }
        override func mouseDragged(with event: NSEvent) {
            guard !isQA, let bundle, let start = mouseDownPoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
            mouseDownPoint = nil
            let item = NSDraggingItem(pasteboardWriter: bundle as NSURL)
            item.setDraggingFrame(iconFrame, contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    }
}
