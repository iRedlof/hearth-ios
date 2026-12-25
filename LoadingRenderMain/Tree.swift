import SwiftUI

/// Main has no `drawsKeysOnly`: its loading card is drawn with working keys.
@MainActor enum Tree {
    static let name = "main"
    static func loading(_ content: some View) -> some View { content }
}
