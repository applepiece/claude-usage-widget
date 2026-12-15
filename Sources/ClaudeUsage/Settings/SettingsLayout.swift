import AppKit
import SwiftUI

enum SettingsGeometry {
    static let width: CGFloat = 640
}

/// Intrinsic content, including its insets, is measured once by the window host.
/// These cards retain the grouped Settings appearance without a scrolling Form.
struct SettingsPage<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator.opacity(0.4)))
    }
}

/// Only account and Claude App lists may scroll, and only above their limits.
struct SettingsItemList<Content: View>: View {
    let count: Int
    let limit: Int
    let rowHeight: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        if count > limit {
            ScrollView { content }
                .frame(height: CGFloat(limit) * rowHeight)
        } else {
            content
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
                    Button { page = max(0, currentPage - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(currentPage == 0).accessibilityLabel(Text("Previous page"))
                    Text("Page \(currentPage + 1) of \(lastPage + 1)").font(.caption).foregroundStyle(.secondary)
                    Button { page = min(lastPage, currentPage + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(currentPage == lastPage).accessibilityLabel(Text("Next page"))
                }.controlSize(.mini).frame(maxWidth: .infinity).padding(.top, 6)
            }
        }
    }
}

struct SettingsHelp: View {
    let text: String
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: { Image(systemName: "questionmark.circle") }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel(Text("Help"))
            .popover(isPresented: $presented) {
                Text(verbatim: text).font(.callout).padding(16).frame(width: 300)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}

/// Long diagnostics stay available without making a sheet exceed its parent.
struct SettingsError: View {
    let message: String
    @State private var details = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: message).font(.caption).foregroundStyle(.red).lineLimit(2).help(message)
            Spacer(minLength: 0)
            Button(String(localized: "Details")) { details.toggle() }.controlSize(.small)
                .popover(isPresented: $details) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: message).font(.caption).textSelection(.enabled)
                        Button(String(localized: "Copy details")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message, forType: .string)
                        }
                    }.padding(16).frame(width: 360)
                }
        }
    }
}
