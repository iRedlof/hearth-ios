import Foundation

/// Goodnight's one notification, as it reads now.
public struct GoodnightNotice: Sendable, Equatable {
    public let title: String
    public let body: String

    init(title: String = GoodnightAlert.title, body: String) { self.title = title; self.body = body }
}
