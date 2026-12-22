import SwiftUI
import UsageKit

struct OtherMacsSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [HostDraft] = []
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Other Macs").font(.headline)
            Text("Account changes go to these Macs. Sign in to Codex separately on each Mac.")
                .foregroundStyle(.secondary)
            SettingsPages(items: rows, id: \.id, pageSize: 4) { row in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Host name", text: Binding(get: { row.name }, set: { name in
                            if let current = rows.firstIndex(where: { $0.id == row.id }) { rows[current].name = name }
                        }))
                        .focused($focused, equals: row.id)
                        if let host = model.hosts.first(where: { $0.host == row.name }) {
                            if let error = host.error, !error.isEmpty {
                                Text(verbatim: accountMessage(error))
                                    .foregroundStyle(.red).lineLimit(2).help(accountMessage(error))
                            } else if host.pending == 0 {
                                Text("Up to date").foregroundStyle(.secondary)
                            } else {
                                Text("\(host.pending) pending").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Remove Mac", systemImage: "minus") { rows.removeAll { $0.id == row.id } }
                        .labelStyle(.iconOnly).accessibilityLabel(Text("Remove Mac"))
                }
                .frame(minHeight: 44, alignment: .topLeading)
                .padding(.vertical, 4)
            }
            .id(rows.first?.id)
            if HostDraft.validated(rows) == nil && !rows.contains(where: { $0.name.isEmpty }) {
                Text("Use a different host name for each Mac. Check for spaces or a leading hyphen.")
                    .foregroundStyle(.red)
            }
            if let error { SettingsError(message: error) }
            HStack {
                Button("Add", systemImage: "plus") {
                    let row = HostDraft()
                    rows.insert(row, at: 0)
                    focused = row.id
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let hosts = HostDraft.validated(rows) else { return }
                    saving = true
                    Task {
                        error = await model.save(.hosts(hosts))
                        saving = false
                        if error == nil { dismiss() }
                    }
                }.keyboardShortcut(.defaultAction).disabled(HostDraft.validated(rows) == nil || model.setup == nil)
            }
        }.padding(20).frame(width: 480).disabled(saving).interactiveDismissDisabled(saving)
            .task {
                if model.setup == nil { await model.loadAccountDetails() }
                error = model.setupError
                rows = model.hosts.map { HostDraft($0.host) }
                if rows.isEmpty { rows = [HostDraft()] }
            }
    }
}
