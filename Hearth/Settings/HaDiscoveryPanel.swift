import SwiftUI
import HearthKit

/// What the Wi-Fi search heard, under an address field (Android's set-up Find step): a quiet
/// "Looking…" line, the one server found (and its two https addresses when it has both), several to
/// pick from, one that has only a home Wi-Fi address, nothing found, or Local Network not allowed.
/// Picking a row hands its address to `onPick` (the Connect screen signs in with it straight away).
struct HaDiscoveryPanel: View {
    @ObservedObject var search: HaLanSearch
    /// The address field's text, to tick the row it matches.
    let address: String
    /// Offer "Search again" after nothing / not allowed (the Settings sheet has its own button).
    var showsRetry = true
    let onPick: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.smallPadding) {
            switch search.phase {
            case .idle:
                EmptyView()
            case .searching:
                searchingLine
            case .found(let found):
                // Only https addresses are offered (sign-in accepts no other); a server with only a
                // home Wi-Fi (http) address is named with what to do instead.
                let usable = found.filter { !$0.homeWifiOnly }
                if !usable.isEmpty {
                    HearthFootnote(HaDiscoveryText.found(found), icon: "checkmark.circle")
                    if usable.count == 1 {
                        choicesGroup(usable[0])
                    } else {
                        serversGroup(usable)
                    }
                }
                ForEach(found.filter(\.homeWifiOnly)) { ha in
                    HearthFootnote("\(HaDiscoveryText.homeWifiOnly(ha.name)). \(HaDiscoveryText.homeWifiOnlyDetail)",
                                   icon: "lock.open")
                }
            case .none:
                HearthFootnote("\(HaDiscoveryText.notFound). \(HaDiscoveryText.notFoundDetail)", icon: "wifi.slash")
                retry
            case .denied:
                HearthFootnote("\(HaDiscoveryText.denied). \(HaDiscoveryText.deniedDetail)", icon: "lock")
                retry
            }
        }
        .animation(.easeOut(duration: 0.2), value: search.phase)
    }

    private var searchingLine: some View {
        HStack(spacing: HearthMetrics.mediumPadding) {
            ProgressView().controlSize(.small)
            Text(HaDiscoveryText.searching)
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.sub(scheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.labelInset)
        .accessibilityElement(children: .combine)
    }

    /// One server: its addresses as choices, only when there are two to choose between.
    @ViewBuilder
    private func choicesGroup(_ ha: FoundHa) -> some View {
        if ha.choices.count > 1 {
            HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                ForEach(ha.choices) { choice in
                    row(choice.label, subtitle: choice.host, address: choice.address)
                }
            }
        }
    }

    private func serversGroup(_ found: [FoundHa]) -> some View {
        HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
            ForEach(found) { ha in
                if let fill = ha.fillAddress {
                    row(ha.name, subtitle: haAddressHost(fill), address: fill)
                }
            }
        }
    }

    private func row(_ title: String, subtitle: String, address choice: String) -> some View {
        Button { onPick(choice) } label: {
            HearthChoiceRow(title, subtitle: subtitle, selected: Self.same(address, choice))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var retry: some View {
        if showsRetry {
            Button(HaDiscoveryText.searchAgain) { search.start() }
                .hearthInkSmall()
                .padding(.horizontal, HearthMetrics.groupInset)
        }
    }

    private static func same(_ typed: String, _ choice: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmedSlash
            == choice.lowercased().trimmedSlash
    }
}

private extension String {
    var trimmedSlash: String {
        var text = self
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

/// Starts the Wi-Fi search by itself when the address field is empty, fills in the one server found
/// (never over typed text), and stops looking as soon as the person types. Coming back to the app
/// after nothing was found or Local Network was off (e.g. from Settings) looks again.
struct HaAutoDiscover: ViewModifier {
    @ObservedObject var search: HaLanSearch
    @Binding var text: String
    @Environment(\.scenePhase) private var scenePhase

    private var fieldEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if fieldEmpty && search.phase == .idle { search.start() }
            }
            .onDisappear { search.stop() }
            .onChange(of: search.phase) { _, phase in
                guard case .found(let found) = phase,
                      let fill = haDiscoveryFill(found: found, typed: text) else { return }
                text = fill
            }
            .onChange(of: text) { _, _ in
                // Our own fill lands after the search ended, so a change while searching is typing.
                if search.isSearching { search.stop() }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, fieldEmpty, search.phase == .none || search.phase == .denied else { return }
                search.start()
            }
    }
}

extension View {
    func haAutoDiscover(_ search: HaLanSearch, text: Binding<String>) -> some View {
        modifier(HaAutoDiscover(search: search, text: text))
    }
}
