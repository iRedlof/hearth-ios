import Foundation

/// The account's email as the snapshot may show it (`account.hint`): one letter of the name and
/// of the domain, then the last part of the domain: "rohit@gmail.com" → "r•••@g•••.com". Never
/// the full address.
enum AccountHint {
    static let dots = "•••"

    static func mask(_ email: String) -> String {
        let parts = email.trimmingCharacters(in: .whitespaces).split(separator: "@", maxSplits: 1,
                                                                       omittingEmptySubsequences: false)
        guard parts.count == 2 else { return dots }
        let name = parts[0].first.map { "\($0)\(dots)" } ?? dots
        let labels = parts[1].split(separator: ".")
        guard let first = labels.first?.first else { return "\(name)@\(dots)" }
        let tail = labels.count > 1 ? ".\(labels[labels.count - 1])" : ""
        return "\(name)@\(first)\(dots)\(tail)"
    }
}
