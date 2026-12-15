import AppKit
import SwiftUI

enum SettingsGeometry {
    static let width: CGFloat = 640
}

/// Measure the form with an unconstrained height, but give its native scroll view
/// only the available window height. No second scroll view or row-height estimate.
struct SettingsForm<Content: View>: View {
    var clearSelection: () -> Void = {}
    @ViewBuilder var content: Content
    @State private var naturalHeight: CGFloat = 0

    var body: some View {
        SettingsFormLayout(measured: { height in
            if abs(naturalHeight - height) > 0.5 { naturalHeight = height }
        }) {
            Form { content }
                .formStyle(.grouped)
                .contentShape(Rectangle())
                .onTapGesture(perform: clearSelection)
                .onExitCommand(perform: clearSelection)
        }
        .preference(key: SettingsHeightKey.self, value: naturalHeight)
    }
}

private struct SettingsFormLayout: Layout {
    let measured: @MainActor (CGFloat) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let form = subviews.first else { return .zero }
        let width = proposal.width ?? SettingsGeometry.width
        let natural = form.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: min(natural.height, proposal.height ?? natural.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let form = subviews.first else { return }
        // Publish only for the actual placement width, not speculative layout probes.
        let natural = form.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        if natural.height.isFinite, natural.height > 0 {
            Task { @MainActor in measured(natural.height) }
        }
        form.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// Keep a bordered list and its controls in one Form row so grouped-form
/// padding is applied once, rather than around every item.
struct SettingsList<Content: View, Buttons: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var buttons: Buttons
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(spacing: 0) { content }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1 / displayScale)
                        .allowsHitTesting(false)
                }
            buttons
        }
    }
}

/// Separators are overlays so each item, including restore and disclosure
/// rows, occupies exactly 24 points at either display scale.
struct SettingsListRow<Content: View>: View {
    var separator = false
    @ViewBuilder var content: Content
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        content
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 24)
            .overlay(alignment: .top) {
                if separator {
                    Color(nsColor: .separatorColor).frame(height: 1 / displayScale)
                        .padding(.horizontal, 8).allowsHitTesting(false)
                }
            }
    }
}

/// A disclosure's label and children use the same compact rows as the list.
struct SettingsListDisclosure<Content: View>: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    var separator = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            SettingsListRow(separator: separator) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .frame(width: 10).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(title)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            }
            if isExpanded { content }
        }
    }
}

/// The row owns its click gesture, so the form's empty-space gesture cannot
/// immediately clear a selection. Controls within the row keep their own actions.
struct SettingsSelectableRow<Content: View>: View {
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder var content: Content
    @FocusState private var focused: Bool
    @Environment(\.controlActiveState) private var controlActiveState

    private var selectionColor: Color {
        controlActiveState == .inactive ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : .accentColor
    }

    var body: some View {
        content
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .settingsRowForeground()
            .environment(\.settingsRowSelected, isSelected)
            .background {
                if isSelected { RoundedRectangle(cornerRadius: 5).fill(selectionColor) }
            }
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onTapGesture { focused = true; select() }
            .onKeyPress(.space) { select(); return .handled }
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityAction { select() }
    }
}

private struct SettingsRowSelectedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var settingsRowSelected: Bool {
        get { self[SettingsRowSelectedKey.self] }
        set { self[SettingsRowSelectedKey.self] = newValue }
    }
}

private struct SettingsRowForeground: ViewModifier {
    let normal: Color
    @Environment(\.settingsRowSelected) private var selected
    @Environment(\.controlActiveState) private var controlActiveState

    private var color: Color {
        guard selected else { return normal }
        return controlActiveState == .inactive ? Color(nsColor: .unemphasizedSelectedTextColor) : .white
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(color)
    }
}

extension View {
    func settingsRowForeground(_ normal: Color = .primary) -> some View {
        modifier(SettingsRowForeground(normal: normal))
    }

    func settingsSecondaryColumn() -> some View { settingsRowForeground(.secondary) }
}

/// All right-hand form controls share one column, including toggles.
struct SettingsControl<Content: View>: View {
    let title: LocalizedStringKey
    var controlWidth: CGFloat = 260
    @ViewBuilder var content: Content

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            content.frame(width: controlWidth, alignment: .trailing)
        }.frame(minHeight: 24)
    }
}

/// Secondary row actions use the same quiet, accessible menu in every list.
struct SettingsActions<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("Actions"))
    }
}

struct SettingsListButtons<Add: View>: View {
    @ViewBuilder var add: Add
    let canRemove: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ControlGroup {
                add
                Button("Remove", systemImage: "minus", action: remove).disabled(!canRemove)
            }.fixedSize()
            Spacer()
        }
    }
}

/// Auxiliary collections use pages so expanded sections and sheets stay bounded.
struct SettingsPages<Item, ID: Hashable, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    var pageSize = 3
    @ViewBuilder var row: (Item) -> Row
    @State private var page = 0

    private var lastPage: Int { max(0, (items.count - 1) / pageSize) }
    private var currentPage: Int { min(page, lastPage) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.dropFirst(currentPage * pageSize).prefix(pageSize)), id: id) { row($0) }
            if items.count > pageSize {
                HStack {
                    Button("Previous page") { page = max(0, currentPage - 1) }
                        .disabled(currentPage == 0).accessibilityLabel(Text("Previous page"))
                    Text("Page \(currentPage + 1) of \(lastPage + 1)").font(.footnote).foregroundStyle(.secondary)
                    Button("Next page") { page = min(lastPage, currentPage + 1) }
                        .disabled(currentPage == lastPage).accessibilityLabel(Text("Next page"))
                }.controlSize(.mini).frame(maxWidth: .infinity).padding(.top, 6)
            }
        }
    }
}

/// Long diagnostics stay available without making a sheet exceed its parent.
struct SettingsError: View {
    let message: String
    @State private var details = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: message).font(.footnote).foregroundStyle(.red).lineLimit(2).help(message)
            Spacer(minLength: 0)
            Button(String(localized: "Show Details")) { details.toggle() }.controlSize(.small)
                .popover(isPresented: $details) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: message).font(.footnote).textSelection(.enabled)
                        Button(String(localized: "Copy details")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message, forType: .string)
                        }
                    }.padding(16).frame(width: 360)
                }
        }
    }
}
