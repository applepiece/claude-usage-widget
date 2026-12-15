import AppKit
import SwiftUI

enum SettingsGeometry {
    static let width: CGFloat = 640
}

/// Let the grouped form report its full content height, including native margins
/// and footers. The window measures this before applying the screen's height limit.
struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .controlSize(.small)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func settingsList(count: Int, limit: Int, rowHeight: CGFloat, additionalHeight: CGFloat = 0) -> some View {
        self.environment(\.defaultMinListRowHeight, rowHeight)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(count <= limit)
            .frame(height: CGFloat(max(1, min(count, limit))) * (rowHeight + 2) + 4 + additionalHeight)
    }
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
        }.controlSize(.small)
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
