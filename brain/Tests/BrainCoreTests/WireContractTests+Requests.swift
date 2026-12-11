import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The 0.3 request bodies the integration and the phone send. Each fixture decodes into its DTO
/// and re-encodes byte for byte; a body that breaks a rule the DTO owns does not decode.
extension WireContractTests {
    static let requestFixtures = [
        "request-phone-link-create", "request-phone-link-pick", "request-account-create", "request-account-patch",
        "request-ip-hold", "request-credentials", "request-phone-settings", "request-phone-watch-only-off",
        "request-phone-command",
    ]

    static func decodes<T: WireBody>(_ type: T.Type, _ json: String) -> Bool {
        (try? T.decoded(from: Data(json.utf8))) != nil
    }

    @Test func phoneLinkRequestsRoundTrip() throws {
        let create = try Self.roundTrips(PhoneLinkRequest.self, "request-phone-link-create")
        #expect(create == PhoneLinkRequest(choice: .create(nickname: "Main"), deviceModel: "iPhone17,1",
                                           appVersion: "1.4.0"))
        let pick = try Self.roundTrips(PhoneLinkRequest.self, "request-phone-link-pick")
        #expect(pick.choice == .pick(try #require(AccountId(rawValue: "acc_FAKE0002"))))
    }

    @Test func phoneLinkRequestNamesExactlyOneChoice() {
        let both = #"{"accountId":"acc_FAKE0002","appVersion":"1","create":{"nickname":"x"},"deviceModel":"m"}"#
        let neither = #"{"appVersion":"1","deviceModel":"m"}"#
        let badId = #"{"accountId":"acc_fake0002","appVersion":"1","deviceModel":"m"}"#
        let noModel = #"{"accountId":"acc_FAKE0002","appVersion":"1"}"#
        for json in [both, neither, badId, noModel] {
            #expect(!Self.decodes(PhoneLinkRequest.self, json), "\(json)")
        }
    }

    @Test func accountRequestsRoundTrip() throws {
        #expect(try Self.roundTrips(AccountCreateRequest.self, "request-account-create").nickname == "Friend")
        #expect(AccountCreateRequest.nicknameLength == 1...40)
        let patch = try Self.roundTrips(AccountPatchRequest.self, "request-account-patch")
        #expect(patch == AccountPatchRequest(nickname: "Friend's car", paused: true))
    }

    @Test func accountPatchLeavesOutWhatItDoesNotChange() throws {
        let data = try BrainJSON.encoder(timeZone: .gmt).encode(AccountPatchRequest(nickname: nil, paused: false))
        #expect(String(decoding: data, as: UTF8.self) == #"{"paused":false}"#)
        #expect(try AccountPatchRequest.decoded(from: Data(#"{"paused":false}"#.utf8))
            == AccountPatchRequest(nickname: nil, paused: false))
    }

    @Test func ipHoldRelayRoundTrips() throws {
        let relay = try Self.roundTrips(IpHoldRelayRequest.self, "request-ip-hold")
        #expect(relay == IpHoldRelayRequest(until: t0 + 600, source: .production))
        #expect(relay.hold == IpHold(until: t0 + 600, cause: IpHold.dataDome, source: .production))
        #expect(!Self.decodes(IpHoldRelayRequest.self, #"{"source":"production","until":"2026-12-08T17:10:00Z"}"#),
                "dates carry a numeric offset")
        #expect(!Self.decodes(IpHoldRelayRequest.self, #"{"source":"staging","until":"2026-12-08T09:10:00-08:00"}"#))
    }

    @Test func credentialsRequestRoundTripsAndNeverPrintsThePassword() throws {
        let body = try Self.roundTrips(CredentialsRequest.self, "request-credentials")
        #expect(body.email.hasSuffix("@example.invalid"), "the fixture's email is reserved and fake")
        #expect(body.password == "not-a-real-password")
        for text in ["\(body)", String(describing: body), String(reflecting: body)] {
            #expect(!text.contains(body.password) && !text.contains(body.email), "\(text)")
        }
    }

    @Test func phoneSettingsRequestRoundTrips() throws {
        let body = try Self.roundTrips(SettingsRequest.self, "request-phone-settings")
        #expect(body == SettingsRequest(location: .offered(id: "loc-00000000fa4e0001"), acceptMode: .lastTwoMinutes,
                                        alerts: ["offer": true, "move": false]))
    }

    @Test func settingsRequestTellsANullLocationFromALeftOutOne() throws {
        let encoder = BrainJSON.encoder(timeZone: .gmt)
        let cleared = try encoder.encode(SettingsRequest(location: .clear, acceptMode: nil, alerts: nil))
        #expect(String(decoding: cleared, as: UTF8.self) == #"{"location":null}"#)
        let untouched = try encoder.encode(SettingsRequest(location: nil, acceptMode: .rightAway, alerts: nil))
        #expect(String(decoding: untouched, as: UTF8.self) == #"{"acceptMode":"rightAway"}"#)
        #expect(try dashboardDecoder().decode(SettingsRequest.self, from: cleared).location == .clear)
        #expect(try dashboardDecoder().decode(SettingsRequest.self, from: untouched).location == nil)
        #expect(!Self.decodes(SettingsRequest.self, #"{"watchOnly":false}"#), "watch-only is a command, not a setting")
        #expect(!Self.decodes(SettingsRequest.self, #"{"acceptMode":"later"}"#))
    }

    @Test func watchOnlyOffNeedsConfirmed() throws {
        let body = try Self.roundTrips(PhoneWatchOnlyOffRequest.self, "request-phone-watch-only-off")
        #expect(body == PhoneWatchOnlyOffRequest(
            requestId: try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001")), via: .settings))
        let base = #""command":"watchOnlyOff","requestId":"00000000-0000-4000-8000-000000000001","source":"iphone""#
        #expect(Self.decodes(PhoneWatchOnlyOffRequest.self, "{\(base),\"confirmed\":true}"))
        for refused in ["{\(base)}", "{\(base),\"confirmed\":false}", "{\(base),\"confirmed\":\"true\"}",
                        "{\(base),\"confirmed\":1}"] {
            #expect(!Self.decodes(PhoneWatchOnlyOffRequest.self, refused), "\(refused)")
        }
        let otherCommand = base.replacingOccurrences(of: "watchOnlyOff", with: "watchOnlyOn")
        #expect(!Self.decodes(PhoneWatchOnlyOffRequest.self, "{\(otherCommand),\"confirmed\":true}"))
        let dashboard = base.replacingOccurrences(of: "iphone", with: "dashboard")
        #expect(!Self.decodes(PhoneWatchOnlyOffRequest.self, "{\(dashboard),\"confirmed\":true}"))
        // `via` (0.3.2) is optional; a word outside the fixed set is dropped, never refused.
        let noVia = try PhoneWatchOnlyOffRequest.decoded(from: Data("{\(base),\"confirmed\":true}".utf8))
        #expect(noVia.via == nil)
        let unknown = try PhoneWatchOnlyOffRequest.decoded(
            from: Data("{\(base),\"confirmed\":true,\"via\":\"fridge\"}".utf8))
        #expect(unknown.via == nil)
    }

    /// A phone command names where on the phone it came from (`via`, 0.3.2); the iPhone's
    /// `HaBrain.commandBody` sends exactly this body (HaBrainAccountTests).
    @Test func aPhoneCommandCarriesItsVia() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Self.fixture("request-phone-command"))
            as? [String: Any])
        let command = try #require(try APIInput.command(object: object).get().command)
        #expect(command.kind == .join && command.source == .iphone && command.via == .card)
        #expect(command.requestId == UUID(uuidString: "00000000-0000-4000-8000-000000000002"))
    }

    @Test func watchOnlyOffWritesALowercaseRequestId() throws {
        let id = UUID()
        let data = try BrainJSON.encoder(timeZone: .gmt).encode(PhoneWatchOnlyOffRequest(requestId: id))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(id.uuidString.lowercased()) && !text.contains(id.uuidString))
    }
}
