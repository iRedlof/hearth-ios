#if DEBUG
import SwiftUI
import HearthKit

/// DEBUG render fixture for the ChargePoint Live Activity, as `ParityStateScreen` is for widgets:
/// `-cpLiveFixture <phase>-<surface>` draws one presentation as a plain SwiftUI view, with the
/// same views the activity uses, on a magenta key pinned to the top-left for cropping.
/// Phases: in_line offer held snoozed charging done. Surfaces: lockscreen island-compact
/// island-expanded island-minimal. `-cpLiveStart <phase>` also starts a real activity.
/// `-cpLiveAutoOff` draws the person in line without Auto (a plain Join).
struct CpLiveActivityFixtureScreen: View {
    let fixture: CpLiveFixture
    @State private var drawnFor = Date()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 1, green: 0, blue: 1).ignoresSafeArea()   // crop key; appears nowhere in the stage
            stage.allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            if let phase = CpLiveFixture.launchStartPhase() {
                // `-cpLiveKeepOthers` adds a second activity, so iOS shows both as minimal.
                if !ProcessInfo.processInfo.arguments.contains("-cpLiveKeepOthers") { await CpLiveActivityController.endAll() }
                var content = CpLiveFixture.content(phase, now: drawnFor)
                if ProcessInfo.processInfo.arguments.contains("-cpLiveProbeExtension") { content.site = CpLiveActivityController.probeSite }
                // `-cpLiveFixtureOrigin`: the keys carry a made-up origin, so their two-step can be
                // driven; an answer is refused as a changed card and nothing is sent.
                if ProcessInfo.processInfo.arguments.contains("-cpLiveFixtureOrigin") { content.origin = "render-fixture" }
                // `-cpLiveFixtureStateAge <seconds>`: the content carries a Hearth Brain state time that
                // many seconds before now (negative: after), so its updates take #146's ordered path.
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "-cpLiveFixtureStateAge"), i + 1 < args.count, let age = Double(args[i + 1]) {
                    content.updatedAt = Date(timeIntervalSince1970: (drawnFor.timeIntervalSince1970 - age).rounded(.down))
                }
                // `-cpLiveFixtureTokenless`: started as the brain's push-start lands on this Simulator
                // (no update token, not recorded as the app's own), for the account the brain shows, so
                // the app's next foreground sync meets it as QA-03's tokenless activity.
                if ProcessInfo.processInfo.arguments.contains("-cpLiveFixtureTokenless") {
                    CpLiveActivityController.startTokenlessForTest(content)
                } else {
                    CpLiveActivityController.start(content, accountName: CpLiveFixture.account)
                }
            }
        }
    }

    /// With a made-up origin, so its keys are a real card's and not the one Open app (QA-543); no tap reaches it.
    private var content: CpLiveContent {
        var drawn = CpLiveFixture.content(fixture.phase, now: drawnFor)
        drawn.origin = CpCardStageCatalog.origin
        return drawn
    }

    @ViewBuilder private var stage: some View {
        switch fixture.surface {
        case .lockscreen:
            wallpaper(height: 186) {
                CpCardView(card: CpCardModel.live(content, account: CpLiveFixture.account, now: drawnFor),
                           drawnFor: drawnFor)
                    .frame(height: CpCardView.lockScreenHeight)
                    .frame(width: Self.lockScreenWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.top, 13)
            }
        case .islandCompact:
            wallpaper(height: 64) {
                HStack(spacing: 0) {
                    CpLiveCompactLeading(content: content)
                    Spacer(minLength: Self.cameraWidth)
                    CpLiveCompactTrailing(content: content, drawnFor: drawnFor)
                }
                .padding(.horizontal, 12)
                .frame(height: Self.islandHeight)
                .fixedSize(horizontal: true, vertical: false)
                .background(Capsule().fill(.black))
                .padding(.top, 11)
            }
        case .islandMinimal:
            wallpaper(height: 64) {
                HStack(spacing: 6) {
                    // Another app's activity holds the island; ChargePoint sits beside it.
                    Capsule().fill(.black).frame(width: Self.cameraWidth, height: Self.islandHeight)
                    CpLiveMinimal(content: content, drawnFor: drawnFor, staticRing: true)
                        .padding(5)
                        .frame(width: Self.islandHeight, height: Self.islandHeight)
                        .background(Circle().fill(.black))
                }
                .padding(.leading, Self.islandHeight + 6)
                .padding(.top, 11)
            }
        case .islandExpanded:
            wallpaper(height: 182) {
                expanded.padding(.top, 11)
            }
        }
    }

    /// The expanded island as ActivityKit lays out its regions: leading and trailing beside the
    /// camera, the bottom across the width.
    private var expanded: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                CpLiveExpandedLeading(content: content, drawnFor: drawnFor)
                Spacer(minLength: 8)
                CpLiveExpandedTrailing(content: content)
            }
            CpLiveExpandedBottom(content: content, drawnFor: drawnFor)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 16)
        // As tall as its content, up to ActivityKit's 160.
        .frame(width: Self.expandedWidth).fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 44, style: .continuous).fill(.black))
        .frame(maxHeight: Self.expandedHeight, alignment: .top)
    }

    /// A dark Lock Screen wallpaper the width of the phone.
    private func wallpaper<Content: View>(height: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.20), Color(red: 0.04, green: 0.05, blue: 0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content()
        }
        .frame(width: Self.phoneWidth, height: height)
    }

    /// iPhone 14 Pro Max, as measured on the real activity in the Simulator: 430 pt wide; the
    /// Lock Screen activity 402 wide; the expanded island 406 × 160.
    private static let phoneWidth: CGFloat = 430
    private static let lockScreenWidth: CGFloat = 402
    private static let expandedWidth: CGFloat = 406
    private static let expandedHeight: CGFloat = 160
    private static let cameraWidth: CGFloat = 126
    private static let islandHeight: CGFloat = 37
}

/// A fixture selector: `<phase>-<surface>`.
struct CpLiveFixture {
    enum Surface: String { case lockscreen, islandCompact = "island-compact", islandExpanded = "island-expanded", islandMinimal = "island-minimal" }
    let phase: CpLivePhase
    let surface: Surface

    static let account = "iredlof"

    static func launch() -> CpLiveFixture? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpLiveFixture"), i + 1 < args.count else {
            return launchStartPhase().map { CpLiveFixture(phase: $0, surface: .lockscreen) }
        }
        let value = args[i + 1]
        guard let dash = value.firstIndex(of: "-"),
              let phase = CpLivePhase(rawValue: String(value[..<dash])),
              let surface = Surface(rawValue: String(value[value.index(after: dash)...])) else { return nil }
        return CpLiveFixture(phase: phase, surface: surface)
    }

    /// `-cpLiveFixturePortNote offerFree|offerBusy|chargingFull|chargingSlowed`: the brain's speed
    /// line (brain 0.3.9) on the content, as HearthCore builds it.
    static func launchPortNote(now: Date) -> CpPortNote? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpLiveFixturePortNote"), i + 1 < args.count,
              let variant = CpAvoidSharedFixture.Variant(rawValue: args[i + 1]) else { return nil }
        return CpAvoidSharedFixture.portNote(variant, now: now)
    }

    static func launchStartPhase() -> CpLivePhase? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cpLiveStart"), i + 1 < args.count else { return nil }
        return CpLivePhase(rawValue: args[i + 1])
    }

    /// The approved widget's fixture (Amazon Day 1, SEA41-29 on P3, 28:07 left), through the
    /// production mapping. Its keys carry no origin, so a tap changes nothing.
    static func content(_ phase: CpLivePhase, now: Date) -> CpLiveContent {
        let status: String = switch phase {
        case .inLine: "WAITING"
        case .offer: "ACCEPT_PENDING"
        case .held: "PENDING_PLUG_IN"
        case .snoozed: "PASS"
        case .charging: "CHARGING"
        case .done: "PENDING_PLUG_OUT"
        }
        let offer = CpOffer(deviceId: 1, port: 1, charger: CpParityData.charger,
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        let charging = phase == .charging ? CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65,
            canStop: true, miles: 24, vehicle: "Tesla Model Y", charger: CpParityData.charger) : nil
        let autoOn = phase != .charging && !ProcessInfo.processInfo.arguments.contains("-cpLiveAutoOff")
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
            location: CpLocation(name: CpParityData.site, address: "", deviceIds: [1],
                                 bounds: cpBounds(lat: 0, lon: 0)),
            now: nil, waitlist: .inLine(place: 3, state: status, stations: 43, offer: offer, auto: autoOn),
            charging: charging, autoOn: autoOn, snoozesLeft: phase == .snoozed ? 0 : 1)
        // Read two minutes before the drawing, as a refresh would have.
        let checkedAt = now.addingTimeInterval(-120)
        return cpLiveContent(state, checkedAt: checkedAt, portNote: launchPortNote(now: now))
            ?? CpLiveContent(phase: phase, word: "", site: CpParityData.site, autoOn: false, checkedAt: checkedAt)
    }
}
#endif
