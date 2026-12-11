import Foundation

/// A minimal actor reference as returned inside Streamplace views.
public struct ProfileRef: Codable, Hashable, Sendable, Identifiable {
    public let did: String
    public let handle: String

    public var id: String { did }

    public init(did: String, handle: String) {
        self.did = did
        self.handle = handle
    }
}

/// An atproto blob reference (`{"$type":"blob","ref":{"$link":"bafk..."},...}`).
public struct BlobRef: Codable, Hashable, Sendable {
    public struct Link: Codable, Hashable, Sendable {
        public let link: String
        enum CodingKeys: String, CodingKey { case link = "$link" }
    }

    public let ref: Link
    public let mimeType: String?
    public let size: Int?

    public var cid: String { ref.link }
}

/// `place.stream.livestream` record.
public struct LivestreamRecord: Codable, Hashable, Sendable {
    /// `place.stream.defs#activityLabel` (`label`) or `#activityGame` (`name`).
    public struct Activity: Codable, Hashable, Sendable {
        public let label: String?
        public let name: String?
    }

    public let title: String?
    public let createdAt: String?
    public let lastSeenAt: String?
    public let endedAt: String?
    public let url: String?
    public let thumb: BlobRef?
    public let tags: [String]?
    public let activity: Activity?
}

extension LivestreamRecord {
    /// A short human label for what the stream is doing ("Just Chatting", a game name).
    public var activityText: String? {
        if let name = activity?.name?.nilIfEmpty { return name }
        return activity?.label.map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
    }

    /// Tags without the `lang:` metadata entries.
    public var displayTags: [String] {
        (tags ?? []).filter { !$0.hasPrefix("lang:") }
    }
}

/// `place.stream.livestream#livestreamView`.
public struct LivestreamView: Codable, Hashable, Sendable, Identifiable {
    public struct ViewerCount: Codable, Hashable, Sendable {
        public let count: Int
    }

    public let uri: String
    public let cid: String
    public let author: ProfileRef
    public let record: LivestreamRecord
    public let indexedAt: String?
    public let viewerCount: ViewerCount?

    public var id: String { uri }
    public var title: String { record.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "@\(author.handle)" }
    public var viewers: Int { viewerCount?.count ?? 0 }
    public var activityLabel: String? { record.activityText }
}

public struct LiveUsersResponse: Codable, Sendable {
    public let streams: [LivestreamView]
    public let cursor: String?
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
