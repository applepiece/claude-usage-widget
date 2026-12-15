import AppKit
import SwiftUI
import UsageKit

@MainActor
struct ClaudeAppSheet: View {
    let model: ClaudeAppsModel
    let profile: ClaudeAppProfile?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @FocusState private var focusedGlyph: String?
    @State private var name: String
    @State private var slug: String
    @State private var symbolMode: Bool
    @State private var glyph: String
    @State private var letters: String
    @State private var colorHex: String
    @State private var menuBarEnabled: Bool
    @State private var openWhenReady = true
    @State private var preview: NSImage?
    @State private var previewError: String?
    @State private var saveError: String?
    @State private var signInExists = false
    @State private var details = false
    @State private var attemptedSave = false

    init(model: ClaudeAppsModel, profile: ClaudeAppProfile?) {
        self.model = model
        self.profile = profile
        _name = State(initialValue: profile?.name ?? (model.isQA ? "Research" : ""))
        _slug = State(initialValue: profile?.id ?? (model.isQA ? "research" : ""))
        if case let .letters(value) = profile?.badge {
            _letters = State(initialValue: value)
            _symbolMode = State(initialValue: false)
            _glyph = State(initialValue: "star-fill")
        } else {
            _letters = State(initialValue: "")
            _symbolMode = State(initialValue: true)
            if case let .glyph(value) = profile?.badge { _glyph = State(initialValue: value) }
            else { _glyph = State(initialValue: "star-fill") }
        }
        _colorHex = State(initialValue: profile?.colorHex ?? "#FF8A00")
        _menuBarEnabled = State(initialValue: model.rows.first { $0.id == profile?.id }?.menuBarEnabled ?? false)
    }

    private var draft: ClaudeAppProfile {
        ClaudeAppProfile(id: slug, name: name, badge: symbolMode ? .glyph(glyph) : .letters(letters), colorHex: colorHex)
    }

    private var validation: String? {
        do {
            _ = try draft.validated()
            try ClaudeAppStore.validate(model.profiles.filter { $0.id != profile?.id } + [draft])
            if model.rows.contains(where: { $0.legacy != nil && ($0.name.caseInsensitiveCompare(draft.name) == .orderedSame || $0.legacy?.slug == draft.id) }) {
                return String(localized: "This name or profile belongs to an old launcher. Use Convert in the app list.")
            }
            return nil
        } catch { return error.localizedDescription }
    }

    private var running: Bool { model.rows.first { $0.id == profile?.id }?.running == true }
    private var working: Bool { model.busy || model.qaProgress }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(profile == nil ? String(localized: "New Claude App") : String(localized: "Edit Claude App"))
                .font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    previewCard
                    if let message = saveError ?? previewError ?? (attemptedSave || !name.isEmpty ? validation : nil) {
                        SettingsError(message: message)
                    }
                }.frame(width: 180)
                editor.frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(working)
            Divider()
            if working { progress }
            else {
                HStack {
                    if running {
                        SettingsHelp(text: String(localized: "Quit this app to apply your changes."))
                    }
                    Spacer()
                    Button(String(localized: "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(running ? String(localized: "Quit and apply") : (profile == nil ? String(localized: "Create") : String(localized: "Save"))) {
                        attemptedSave = true
                        Task {
                            if await model.save(draft, menuBarEnabled: menuBarEnabled, openWhenReady: openWhenReady, quitAndApply: running) { dismiss() }
                            else { saveError = model.error }
                        }
                    }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(validation != nil || preview == nil || previewError != nil)
                }
            }
        }
        .padding(20).frame(width: 600).interactiveDismissDisabled(working)
        .onAppear { try? ClaudeAppIcon.registerFont(); nameFocused = true }
        .task(id: draft) {
            let draft = draft
            let isQA = model.isQA
            do {
                let image = try await Task.detached {
                    try ClaudeAppIcon.render(badge: draft.badge, colorHex: draft.colorHex, isQA: isQA)
                }.value
                guard !Task.isCancelled else { return }
                preview = NSImage(cgImage: image, size: NSSize(width: 128, height: 128))
                previewError = nil
            } catch { if !Task.isCancelled { previewError = error.localizedDescription } }
            if isQA { signInExists = draft.id == "work" || draft.id == "personal" }
            else if ClaudeAppProfile.validSlug(draft.id) {
                signInExists = FileManager.default.fileExists(atPath: model.paths.data(draft.id).path)
            } else { signInExists = false }
        }
    }

    private var previewCard: some View {
        VStack(spacing: 18) {
            ClaudeAppArtwork(image: preview, size: 96)
                .accessibilityHidden(false).accessibilityLabel(String(localized: "App icon preview"))
            HStack(spacing: 12) {
                ClaudeAppArtwork(image: model.icons["main"], size: 32)
                ClaudeAppArtwork(image: preview, size: 32)
            }
            .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .ignore).accessibilityLabel(String(localized: "Dock preview"))
        }
        .padding(.vertical, 24).frame(width: 180)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "Name")).font(.callout.weight(.medium))
                TextField(String(localized: "Work, Personal, pho…"), text: $name).focused($nameFocused)
                    .accessibilityLabel(String(localized: "Name"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: name) { old, value in
                        if profile == nil, slug.isEmpty || slug == ClaudeAppProfile.slug(from: old) { slug = ClaudeAppProfile.slug(from: value) }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker(String(localized: "Badge"), selection: $symbolMode) {
                    Text(String(localized: "Symbol")).tag(true)
                    Text(String(localized: "Letters")).tag(false)
                }.pickerStyle(.segmented)
                if symbolMode { glyphGrid }
                else {
                    TextField(String(localized: "Letters (1–2)"), text: $letters)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: letters) { _, value in
                            let normalized = String(value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().prefix(2))
                            if letters != normalized { letters = normalized }
                        }
                        .frame(height: 102, alignment: .top)
                }
            }
            HStack(spacing: 10) {
                ForEach(ClaudeAppPalette.colors, id: \.self) { value in
                    Button { colorHex = value } label: {
                        Circle().fill(Color(cgColor: ClaudeAppIcon.color(value))).frame(width: 22, height: 22)
                            .padding(2).overlay(Circle().stroke(colorHex == value ? Color.accentColor : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).accessibilityLabel(colorLabel(value))
                        .accessibilityAddTraits(colorHex == value ? .isSelected : []).help(colorLabel(value))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(String(localized: "Show Claude in the menu bar"), isOn: $menuBarEnabled)
                Toggle(String(localized: "Open when ready"), isOn: $openWhenReady)
            }.toggleStyle(.checkbox).font(.callout)
            DisclosureGroup(String(localized: "Details"), isExpanded: $details) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(String(localized: "Profile ID"), text: $slug).disabled(profile != nil)
                        .textFieldStyle(.roundedBorder).accessibilityLabel(String(localized: "Profile ID"))
                    Text(verbatim: model.paths.bundle(draft).path).lineLimit(1).truncationMode(.middle)
                        .help(model.paths.bundle(draft).path)
                    Text(verbatim: model.paths.data(slug).path).lineLimit(1).truncationMode(.middle)
                        .help(model.paths.data(slug).path)
                    if signInExists { Text(String(localized: "Existing sign-in found")).lineLimit(1) }
                }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 6)
            }.font(.callout).foregroundStyle(.secondary)

        }
    }

    private var glyphGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 8), alignment: .leading, spacing: 6) {
            ForEach(ClaudeAppPalette.glyphs) { item in
                Button { glyph = item.name; focusedGlyph = item.name } label: {
                    Text(verbatim: item.character).font(.custom("remixicon", size: 19))
                        .frame(width: 30, height: 30)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(glyph == item.name ? Color.accentColor : .clear, lineWidth: 2))
                }.buttonStyle(.plain).focused($focusedGlyph, equals: item.name)
                    .accessibilityLabel(glyphLabel(item.name))
                    .accessibilityAddTraits(glyph == item.name ? .isSelected : []).help(glyphLabel(item.name))
            }
        }.onMoveCommand { direction in
            let index = ClaudeAppPalette.glyphs.firstIndex { $0.name == (focusedGlyph ?? glyph) } ?? 0
            let next: Int
            switch direction {
            case .left: next = index % 8 == 0 ? index : index - 1
            case .right: next = index % 8 == 7 ? index : index + 1
            case .up: next = max(0, index - 8)
            case .down: next = min(23, index + 8)
            default: return
            }
            glyph = ClaudeAppPalette.glyphs[next].name
            focusedGlyph = glyph
        }
    }

    private var progress: some View {
        let current = model.installStep ?? .copying
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(current.rawValue), total: Double(ClaudeAppInstallStep.allCases.count))
                .accessibilityLabel(current.title)
            HStack(spacing: 16) {
                ForEach(ClaudeAppInstallStep.allCases, id: \.rawValue) { step in
                    HStack(spacing: 5) {
                        if step == current { ProgressView().controlSize(.mini) }
                        else if step.rawValue < current.rawValue { ClaudeAppGlyph(character: "\u{eb7b}") }
                        Text(verbatim: step.title).font(.caption)
                    }.foregroundStyle(step.rawValue <= current.rawValue ? Color.primary : Color.secondary)
                }
            }.accessibilityElement(children: .combine)
        }
    }
}

private func glyphLabel(_ name: String) -> String {
    switch name {
    case "star-fill": String(localized: "Star")
    case "heart-fill": String(localized: "Heart")
    case "flashlight-fill": String(localized: "Flashlight")
    case "leaf-fill": String(localized: "Leaf")
    case "fire-fill": String(localized: "Fire")
    case "moon-fill": String(localized: "Moon")
    case "sun-fill": String(localized: "Sun")
    case "briefcase-fill": String(localized: "Briefcase")
    case "home-fill": String(localized: "Home")
    case "flask-fill": String(localized: "Flask")
    case "graduation-cap-fill": String(localized: "Graduation cap")
    case "code-s-slash-fill": String(localized: "Code")
    case "rocket-fill": String(localized: "Rocket")
    case "shield-fill": String(localized: "Shield")
    case "user-fill": String(localized: "User")
    case "building-fill": String(localized: "Building")
    case "music-fill": String(localized: "Music")
    case "camera-fill": String(localized: "Camera")
    case "gamepad-fill": String(localized: "Gamepad")
    case "cup-fill": String(localized: "Cup")
    case "flag-fill": String(localized: "Flag")
    case "key-fill": String(localized: "Key")
    case "plant-fill": String(localized: "Plant")
    default: String(localized: "Earth")
    }
}

private func colorLabel(_ hex: String) -> String {
    switch hex {
    case "#FF8A00": String(localized: "Orange")
    case "#E5484D": String(localized: "Red")
    case "#D6409F": String(localized: "Pink")
    case "#8E4EC6": String(localized: "Purple")
    case "#3E63DD": String(localized: "Indigo")
    case "#0090FF": String(localized: "Blue")
    case "#12A594": String(localized: "Teal")
    default: String(localized: "Green")
    }
}
