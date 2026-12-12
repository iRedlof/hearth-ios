import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Brain 0.3.7 (#169): an offer at an excluded charger, while Auto is on, is let lapse. The brain's
/// card already has no Accept and says so; its phone view flags it (`phone.offerExcluded`). The
/// phone keeps the flag with the brain's answer, so its own Live Activity update of that offer
/// (`cpLiveDecide` / `cpLiveFollowUp` from the record) is built with it and Accept never comes back.
@Suite struct CpBrainOfferExcludedTests {
    typealias F = CpBrainFixture

    static func body(_ state: CpState, offerExcluded: Bool?) throws -> Data {
        let view = CpBrainPhoneView(state: state, display: F.iPhoneDisplay(state, now: F.t0), observedAt: F.t0)
        var phone = try #require(try F.phoneJson(view) as? [String: Any])
        if let offerExcluded { phone["offerExcluded"] = offerExcluded }
        return try F.brainBody(now: F.t0, phone: phone)
    }

    static func store() -> CpBrainViewStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-offer-excluded-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return F.viewStore(url)
    }

    @Test func theFlagIsKeptWithTheBrainsAnswer() async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, offerExcluded: true), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil))
        #expect(record.offerExcluded == true)
        // A failed read after it keeps the flag: the activity is then marked stale over the same offer.
        try store.markFailed(scope: F.scope, at: F.t0.addingTimeInterval(5))
        #expect(store.current(scope: F.scope, since: nil)?.offerExcluded == true)
    }

    @Test(arguments: [nil, false] as [Bool?])
    func anOrdinaryOfferHasNoFlag(flag: Bool?) async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, offerExcluded: flag), store: store)
        #expect(try #require(store.current(scope: F.scope, since: nil)).offerExcluded == nil)
    }

    /// What the controller builds from the kept answer: the offer with no Accept, as the brain's push.
    @Test func thePhonesOwnLiveUpdateFromTheKeptAnswerHasNoAccept() async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, offerExcluded: true), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil))
        let state = try #require(record.state)
        let content = try #require(cpLiveContent(state, offerExcluded: record.offerExcluded == true))
        #expect(content.offerExcluded == true)
        #expect(!content.keys.contains { $0.command == "accept" })
    }

    @Test func aRecordFromBeforeTheFlagReadsAsAnOrdinaryOffer() throws {
        let record = F.record(F.offered)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["offerExcluded"] = nil
        let old = try JSONDecoder().decode(CpBrainViewRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.offerExcluded == nil)
    }
}
