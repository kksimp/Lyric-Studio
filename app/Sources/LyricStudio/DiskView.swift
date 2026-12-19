import SwiftUI

/// What's taking space: the downloaded AI models, each song's files, and the tools. Deleting
/// always asks first and says what stops working.
struct DiskView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var items: [DiskItem] = []
    @State private var scanning = true
    @State private var free: Int64?
    @State private var pending: DiskItem?
    @State private var failure: String?
    /// Only the newest scan may show its results (a slow older one must not overwrite them).
    @State private var scanID = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Disk and models").font(.headline)
                Spacer()
                if scanning { ProgressView().controlSize(.small) }
            }
            Text(summary).font(.caption).foregroundStyle(.secondary)
            if items.isEmpty && !scanning {
                ContentUnavailableView("Nothing found", systemImage: "internaldrive",
                                       description: Text("No models or song files were found. If the engine lives somewhere else, set its folder in Settings."))
            }
            List {
                ForEach(DiskItem.Group.allCases, id: \.self) { group in
                    let rows = items.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section(group.title) {
                            ForEach(rows) { row($0) }
                        }
                    }
                }
            }
            HStack {
                Button("Rescan") { scan() }.disabled(scanning).help("Measure everything again")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 600, height: 560)
        .onAppear(perform: scan)
        .confirmationDialog(
            pending.map { "\(verb($0)) “\($0.title)”?" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { item in
            Button(verb(item), role: .destructive) { remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("\(DiskUsage.format(item.bytes)). \(item.consequence)")
        }
        .alert("Couldn't delete that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func verb(_ item: DiskItem) -> String {
        item.removal == DiskItem.Removal.trash ? "Move to Trash" : "Delete"
    }

    private var summary: String {
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        let freeText = free.map { " · \(DiskUsage.format($0)) free on this Mac" } ?? ""
        return scanning && items.isEmpty ? "Measuring…" : "\(DiskUsage.format(total)) used by Lyric Studio\(freeText)"
    }

    private func row(_ item: DiskItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(DiskUsage.format(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
            if item.removal != nil {
                Button(role: .destructive) { pending = item } label: { Image(systemName: "trash") }
                    .help(verb(item) + "…")
            } else {
                Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "magnifyingglass") }
                    .help("Show in Finder")
            }
        }
    }

    /// Folders the app may delete from: the engine, its own data folder, and the shared download cache.
    private var allowedRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [Engine.folder, library.appDataFolder, home.appendingPathComponent(".cache/huggingface")]
    }

    private func scan() {
        scanning = true
        scanID += 1
        let myScan = scanID
        let engine = Engine.folder, appData = library.appDataFolder
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task {
            let found = await Task.detached(priority: .utility) {
                DiskUsage.scan(engine: engine, appData: appData, home: home)
            }.value
            guard myScan == scanID else { return }
            items = found
            free = DiskUsage.freeSpace(at: appData)
            scanning = false
        }
    }

    private func remove(_ item: DiskItem) {
        pending = nil
        do { try DiskUsage.remove(item, allowedRoots: allowedRoots) } catch { failure = error.localizedDescription }
        scan()
    }
}
