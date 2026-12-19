import StreamplaceKit
import SwiftUI

/// Picks another live stream for the multiview.
struct StreamPicker: View {
    /// Streamers already showing, by DID.
    let excluding: Set<String>
    let pick: (ProfileRef) -> Void
    @Environment(TVAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 40), count: 4)

    private var streams: [LivestreamView] { model.streams.filter { !excluding.contains($0.author.did) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text("Add a Stream").font(.title2).fontWeight(.bold)
                if streams.isEmpty {
                    ContentUnavailableView {
                        Label("Nobody else is live right now", systemImage: "video.slash")
                    } actions: {
                        Button("Close") { dismiss() }
                    }
                    .padding(.top, 80)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
                        ForEach(streams) { stream in
                            StreamCard(stream: stream, avatar: model.avatars[stream.author.did], api: model.api) {
                                pick(stream.author)
                                dismiss()
                            } menu: {
                                EmptyView()
                            }
                        }
                    }
                }
            }
            .padding(60)
        }
        .frame(minWidth: 1600, minHeight: 800)
    }
}
