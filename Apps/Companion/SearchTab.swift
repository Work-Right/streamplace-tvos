import StreamplaceKit
import SwiftUI

/// Find streamers on this node by handle. With no query, lists who's live.
struct SearchTab: View {
    @Environment(CompanionModel.self) private var model
    @Binding var path: NavigationPath
    @State private var query = ""
    @State private var results: [ProfileRef] = []
    @State private var profiles: [String: Author] = [:]
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Live now") {
                        ForEach(model.streams) { stream in
                            row(stream.author, avatar: model.avatars[stream.author.did])
                        }
                    }
                    .listRowBackground(Brand.surface)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if results.isEmpty, !searching {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(results) { actor in
                        row(actor, avatar: profiles[actor.did])
                    }
                    .listRowBackground(Brand.surface)
                }
            }
            .brandBackground()
            .overlay { if searching, results.isEmpty { ProgressView() } }
            .navigationTitle("Search")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Handle, like alice.bsky.social")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .task(id: query) { await search() }
            .streamplaceDestinations()
            #if DEBUG
            // -SPSearch <text>: prefill the query (simulator screenshots).
            .onAppear { if let q = UserDefaults.standard.string(forKey: "SPSearch"), query.isEmpty { query = q } }
            #endif
        }
    }

    private func row(_ actor: ProfileRef, avatar: Author?) -> some View {
        let live = model.streams.first { $0.author.did == actor.did }
        return NavigationLink(value: actor) {
            HStack(spacing: 12) {
                AvatarView(url: avatar?.avatar, name: avatar?.name ?? actor.handle, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(avatar?.name ?? actor.handle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("@\(actor.handle)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let live {
                        Text(live.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if live != nil { LiveBadge() }
            }
        }
    }

    /// Typeahead: waits briefly so each keystroke doesn't hit the node.
    private func search() async {
        let q = query
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            results = []
            error = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await model.api.searchActors(q)
            guard !Task.isCancelled else { return }
            results = found
            error = nil
            let missing = found.map(\.did).filter { profiles[$0] == nil }
            if !missing.isEmpty, let more = try? await model.api.profiles(dids: missing) {
                profiles.merge(more) { _, new in new }
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
