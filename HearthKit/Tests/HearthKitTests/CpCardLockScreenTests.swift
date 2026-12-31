import Foundation
import Testing
@testable import HearthKit

/// The Live Activity's card on the Lock Screen has no key at any stage; the Dynamic Island keeps its own.
@Suite("ChargePoint card on the Lock Screen")
struct CpCardLockScreenTests {
    typealias Island = CpLiveIslandKeysTests
    static let now = CpCardModelTests.now
    static let until = now.addingTimeInterval(20)

    static func offer(snoozes: Int = 1) throws -> CpLiveContent {
        try #require(Island.content(CpCardSurfaceParityTests.state("ACCEPT_PENDING", snoozes: snoozes)))
    }

    /// The offer whose keys include `command`: Leave takes Snooze's place once no snooze is left.
    static func offer(asking command: String) throws -> CpLiveContent { try offer(snoozes: command == "leave" ? 0 : 1) }

    static func asked(_ command: String) throws -> CpLiveContent {
        cpLiveStepContent(shown: try offer(asking: command), stored: nil, step: CpLiveStep(kind: command, token: "t"),
                          origin: "origin-x", until: until)
    }

    static func running() throws -> CpLiveContent {
        try #require(cpLiveWorkingContent(shown: try offer(), stored: nil, answer: "perform:accept", origin: "origin-x",
                                          token: "t", until: until))
    }

    static func card(_ c: CpLiveContent) -> CpCardModel { CpCardModel.lockScreen(c, account: "alex", now: now) }

    @Test("Every stage: nothing to tap, and the state, times and numbers of the card with keys",
          arguments: Island.states.indices)
    func noKeys(index: Int) throws {
        let (name, state, failed) = Island.states[index]
        let c = try #require(Island.content(state, autoSnoozeFailed: failed), "\(name)")
        let card = Self.card(c), live = CpCardModel.live(c, account: "alex", now: Self.now)
        #expect(card.keys.isEmpty && card.working == nil, "\(name)")
        #expect(card.surface == .liveActivity, "\(name): the widget's refresh ring is drawn on the widget only")
        #expect(!live.keys.isEmpty, "\(name): the key rule itself is unchanged")
        #expect(card.rail == live.rail && card.tracker == live.tracker && card.site == live.site, "\(name)")
        #expect(card.checked == live.checked && card.deadline == live.deadline, "\(name)")
        #expect(card.body.label == live.body.label && card.body.note == live.body.note, "\(name)")
        if live.elapsed == nil { #expect(card.body == live.body, "\(name)") }
    }

    @Test("A question asked in the island changes nothing on the card", arguments: ["accept", "snooze", "leave"])
    func questionStaysInTheIsland(command: String) throws {
        // Also beside the port's note, whose row a question takes where it is asked.
        for note in [nil, CpPortNote("Shared · Slower now", slowed: true)] {
            var offer = try Self.offer(asking: command)
            offer.portNote = note
            #expect(offer.keys.contains { $0.command == command }, "the key is there to ask with")
            let asked = cpLiveStepContent(shown: offer, stored: nil, step: CpLiveStep(kind: command, token: "t"),
                                          origin: "origin-x", until: Self.until)
            #expect(asked.pendingStep != nil)
            #expect(Self.card(asked) == Self.card(offer) && Self.card(asked).body.note == note)
            #expect(!cpLiveIslandKeys(asked, now: Self.now).keys.isEmpty, "the island asks it")
        }
    }

    @Test("A running command, a failure and no answer stay as one line, without a key's word")
    func commandLines() throws {
        let running = try Self.running()
        #expect(Self.card(running).caption == CpCardCaption(text: "Accepting…", warn: false))
        let failed = try #require(cpLiveFailedContent(shown: running, answer: "perform:accept", token: "t", until: Self.until))
        let title = try #require(cpLiveFailedButtons(failed)?.title)
        #expect(Self.card(failed).caption == CpCardCaption(text: title, warn: true))
        #expect(!title.lowercased().contains("try again"))
        var unanswered = running
        unanswered.pendingStep = cpLiveNoAnswerStep(try #require(running.pendingStep))
        #expect(Self.card(unanswered).caption == CpCardCaption(text: cpCardNoAnswerCaption, warn: true))
        for c in [running, failed, unanswered] { #expect(Self.card(c).keys.isEmpty && Self.card(c).working == nil) }
    }

    @Test("A running command whose time ran out, as the Live Activity draws it once stale: no answer, and no key")
    func staleRunning() throws {
        let running = try Self.running()
        #expect(Self.card(cpLiveDrawn(running, stale: false)).caption == CpCardCaption(text: "Accepting…", warn: false))
        let card = Self.card(cpLiveDrawn(running, stale: true))
        #expect(card.caption == CpCardCaption(text: cpCardNoAnswerCaption, warn: true))
        #expect(card.keys.isEmpty && card.working == nil)
        // A question whose time ran out leaves the card as it was.
        #expect(Self.card(cpLiveDrawn(try Self.asked("accept"), stale: true)) == Self.card(try Self.offer()))
    }

    @Test("What only a key said is said on the card: a lapsed sign-in, no deadline, Auto's failed snooze, and a time that ran out")
    func wordsInsteadOfKeys() throws {
        typealias S = CpCardSurfaceParityTests
        let lapsed = try #require(Island.content(S.state("CHARGING", charging: S.session, signedOut: true)))
        #expect(Self.card(lapsed).caption == CpCardCaption(text: "Sign in to ChargePoint", warn: true))
        let open = try #require(Island.content(S.state("ACCEPT_PENDING", unknownDeadline: true)))
        #expect(Self.card(open).caption == CpCardCaption(text: "Deadline unknown", warn: true))
        let held = S.state("PENDING_PLUG_IN")
        #expect(Self.card(try #require(Island.content(held, autoSnoozeFailed: true))).caption
                == CpCardCaption(text: "Couldn't snooze", warn: true))
        #expect(Self.card(try #require(Island.content(held))).caption == nil)
        let over = try #require(Island.content(S.state("ACCEPT_PENDING", until: -30)))
        #expect(Self.card(over).body.kind == .status(title: CpElapsedKind.offer.title, line: "Open Hearth"))
        #expect(Self.card(try Self.offer()).caption == nil)
    }

    @Test("Every other stage says nothing extra", arguments: Island.states.indices)
    func nothingExtra(index: Int) throws {
        let (name, state, failed) = Island.states[index]
        let c = try #require(Island.content(state, autoSnoozeFailed: failed), "\(name)")
        let said = ["offer, deadline unknown", "hold, Auto's snooze failed", "charging, sign-in lapsed"].contains(name)
        #expect((Self.card(c).caption != nil) == said, "\(name)")
    }

    @Test("The Live Activity draws this card on the Lock Screen, and a tap on it opens Hearth")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("HearthWidgets/CpLiveActivityWidget.swift"), encoding: .utf8)
        let parts = source.components(separatedBy: "dynamicIsland:")
        #expect(parts.count == 2)
        #expect(parts[0].contains("CpCardModel.lockScreen(") && !parts[0].contains("CpCardModel.live("))
        #expect(parts[0].contains(".widgetURL(cpDetailsLink)"))
        #expect(parts[1].contains("CpLiveExpandedBottom("))
    }
}
