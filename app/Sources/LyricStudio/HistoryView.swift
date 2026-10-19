import SwiftUI

/// Earlier versions of the open song, with a Restore button on each.
struct HistoryView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let song: Song
    @State private var versions: [SongBackup] = []
    @State private var pending: SongBackup?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Version history")
            Text("The app keeps a copy of this song as you work. Restoring one keeps today's version in this list too, so you can change your mind.")
                .font(.caption).foregroundStyle(.secondary)
            if versions.isEmpty {
                ContentUnavailableView("No earlier versions yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("A copy appears here after you change the song and it saves."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(versions) { v in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Self.relativeDate(v.date, now: Date())).font(.callout.weight(.semibold))
                            Text(v.firstLine.isEmpty ? "No lyrics" : "“\(v.firstLine)”")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Badge(text: v.lineCount == 1 ? "1 line" : "\(v.lineCount) lines", color: v.lineCount == 0 ? .secondary : Theme.accent)
                        Button("Restore…") { pending = v }
                    }
                    .padding(.vertical, 3)
                    .help(v.date.formatted(date: .complete, time: .standard))
                }
            }
            HStack {
                Button("Show in Finder") {
                    NSWorkspace.shared.open(library.backups(for: song).folder)
                }
                .disabled(versions.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460, height: 400)
        .onAppear {
            library.save(song)   // so the newest edits are in the list too
            reload()
        }
        .confirmationDialog(
            "Restore this version?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { v in
            Button("Restore") {
                library.restore(v, for: song)
                reload()
                dismiss()   // so you see the restored song right away
            }
            Button("Cancel", role: .cancel) {}
        } message: { v in
            Text("The song goes back to how it was on \(v.date.formatted(date: .abbreviated, time: .shortened)). What you have now stays in this list.")
        }
    }

    /// "Yesterday, 9:12 PM", "Today, 3:05 PM", or "Oct 3, 9:12 PM" for older copies.
    static func relativeDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return "Yesterday, \(time)" }
        return date.formatted(.dateTime.month(.abbreviated).day()) + ", " + time
    }

    private func reload() { versions = library.backups(for: song).list() }
}
