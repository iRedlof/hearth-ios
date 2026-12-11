import Foundation
import Testing
@testable import BrainCore

/// The request DTOs are the one validator the 0.3 routes decode with: each rule today's `APIInput`
/// applies is applied by the DTO, refused with today's message (`WireBodyRefusal`).
extension WireContractTests {
    /// The refusal's message; "malformed" for any other decoding error; nil when the body decodes.
    static func refusal<T: WireBody>(_ type: T.Type, _ json: String) -> String? {
        do {
            _ = try T.decoded(from: Data(json.utf8))
            return nil
        } catch let refused as WireBodyRefusal {
            return refused.message
        } catch {
            return "malformed"
        }
    }

    static let locationId = "loc-00000000fa4e0001"
    static let watchBase = #""command":"watchOnlyOff","confirmed":true,"#
        + #""requestId":"00000000-0000-4000-8000-000000000001","source":"iphone""#

    // MARK: - The shared decoder

    @Test func brainDecoderTakesOnlyNumericOffsetDates() throws {
        struct Stamp: Decodable { let at: Date }
        let decoder = BrainJSON.decoder()
        #expect(try decoder.decode(Stamp.self, from: Data(#"{"at":"2026-12-08T09:00:00-08:00"}"#.utf8)).at == t0)
        #expect(try decoder.decode(Stamp.self, from: Data(#"{"at":"2026-12-08T17:00:00+00:00"}"#.utf8)).at == t0)
        for bad in ["2026-12-08T17:00:00Z", "2026-12-08T17:00:00", "2026-12-08T17:00:00.5+00:00", "1796749200",
                    "2026-12-08 17:00:00+00:00", "2026-12-08T17:00:00+0000"] {
            #expect(throws: (any Error).self, "\(bad)") {
                try decoder.decode(Stamp.self, from: Data(#"{"at":"\#(bad)"}"#.utf8))
            }
        }
        #expect(throws: (any Error).self) { try decoder.decode(Stamp.self, from: Data(#"{"at":1796749200}"#.utf8)) }
    }

    // MARK: - Nicknames

    @Test func nicknameCountsCharactersAfterTrimming() throws {
        #expect(AccountCreateRequest.nickname("  Main \n") == "Main")
        let family = String(repeating: "👨‍👩‍👧", count: 40) // 40 Characters, 200 scalars
        #expect(AccountCreateRequest.nickname(family) == family)
        #expect(AccountCreateRequest.nickname(" " + String(repeating: "a", count: 40) + " ") != nil)
        for bad in ["", "   ", String(repeating: "a", count: 41), "Ma\u{7}in", "Line\none"] {
            #expect(AccountCreateRequest.nickname(bad) == nil, "\(bad.debugDescription)")
        }
        let create = try AccountCreateRequest.decoded(from: Data(#"{"nickname":"  Friend  "}"#.utf8))
        #expect(create.nickname == "Friend")
    }

    @Test func everyNicknameBodyRefusesABadNickname() {
        let rule = AccountCreateRequest.nicknameRule
        let long = String(repeating: "a", count: 41)
        for nickname in ["", "  ", long] {
            #expect(Self.refusal(AccountCreateRequest.self, #"{"nickname":"\#(nickname)"}"#) == rule)
            #expect(Self.refusal(AccountPatchRequest.self, #"{"nickname":"\#(nickname)"}"#) == rule)
            #expect(Self.refusal(PhoneLinkRequest.self,
                                 #"{"appVersion":"1","create":{"nickname":"\#(nickname)"},"deviceModel":"m"}"#) == rule)
        }
        #expect(Self.refusal(AccountCreateRequest.self, #"{"nickname":7}"#) == rule)
        #expect(Self.refusal(AccountCreateRequest.self, "{}") == rule)
    }

    // MARK: - Phone link and account patch

    @Test func phoneLinkRefusesABadDeviceModelOrVersion() {
        let rule = PhoneLinkRequest.deviceRule
        let long = String(repeating: "x", count: 65)
        for (model, version) in [("", "1.4.0"), ("iPhone17,1", ""), (long, "1.4.0"), ("iPhone17,1", long)] {
            let json = #"{"accountId":"acc_FAKE0002","appVersion":"\#(version)","deviceModel":"\#(model)"}"#
            #expect(Self.refusal(PhoneLinkRequest.self, json) == rule, "\(json)")
        }
        #expect(Self.refusal(PhoneLinkRequest.self, #"{"accountId":"acc_FAKE0002","deviceModel":"m"}"#) == rule)
        #expect(Self.refusal(PhoneLinkRequest.self, #"{"appVersion":"1","deviceModel":"m"}"#) == PhoneLinkRequest.choiceRule)
    }

    @Test func accountPatchRefusesEmptyUnknownOrMistypedBodies() {
        #expect(Self.refusal(AccountPatchRequest.self, "{}") == AccountPatchRequest.nothingToChange)
        #expect(Self.refusal(AccountPatchRequest.self, #"{"test":true}"#) == AccountPatchRequest.unknownKey)
        #expect(Self.refusal(AccountPatchRequest.self, #"{"paused":1}"#) == AccountPatchRequest.pausedRule)
        #expect(Self.refusal(AccountPatchRequest.self, #"{"paused":null}"#) == AccountPatchRequest.pausedRule)
        #expect(Self.refusal(AccountPatchRequest.self, #"{"nickname":null}"#) == AccountCreateRequest.nicknameRule)
        #expect(Self.refusal(AccountPatchRequest.self, #"{"paused":false}"#) == nil)
    }

    // MARK: - Credentials, as today's route

    @Test func credentialsFollowTodaysRoute() throws {
        let required = "email and password are required"
        #expect(Self.refusal(CredentialsRequest.self, #"{"password":"p"}"#) == required)
        #expect(Self.refusal(CredentialsRequest.self, #"{"email":"a@b.co"}"#) == required)
        #expect(Self.refusal(CredentialsRequest.self, #"{"email":7,"password":"p"}"#) == required)
        #expect(Self.refusal(CredentialsRequest.self, #"{"email":"a@b.co","password":null}"#) == required)
        for email in ["nope", "@example.invalid", "a@b", "a@b.", "a b@c.de", "a@@b.co"] {
            #expect(Self.refusal(CredentialsRequest.self, #"{"email":"\#(email)","password":"p"}"#)
                == "Enter a valid email address", "\(email)")
        }
        let passwordRule = "The password must be 1 to 256 characters"
        for password in ["", String(repeating: "p", count: 257)] {
            #expect(Self.refusal(CredentialsRequest.self, #"{"email":"a@b.co","password":"\#(password)"}"#)
                == passwordRule)
        }
        let longest = String(repeating: "p", count: 256)
        let saved = try CredentialsRequest.decoded(from: Data(
            #"{"email":"  fake.owner@example.invalid \n","password":"\#(longest)"}"#.utf8))
        #expect(saved.email == "fake.owner@example.invalid" && saved.password == longest, "the email is trimmed")
    }

    // MARK: - Settings, as today's route

    @Test func settingsFollowTodaysRoute() {
        #expect(Self.refusal(SettingsRequest.self, #"{"watchOnly":false}"#) == APIInput.watchOnlyRefusal)
        #expect(Self.refusal(SettingsRequest.self, #"{"acceptMode":"rightAway","watchOnly":false}"#)
            == APIInput.watchOnlyRefusal)
        #expect(Self.refusal(SettingsRequest.self, #"{"other":1}"#) == "Unknown setting")
        #expect(Self.refusal(SettingsRequest.self, "{}") == APIInput.nothingToChange)
        for location in [#"{"id":"\#(Self.locationId)","name":"x"}"#, #"{"id":"nope"}"#, #"{"id":7}"#, "{}",
                         #""\#(Self.locationId)""#, "[]", #"{"id":"loc-00000000FA4E0001"}"#] {
            #expect(Self.refusal(SettingsRequest.self, #"{"location":\#(location)}"#) == APIInput.locationRule,
                    "\(location)")
        }
        for mode in [#""later""#, "1", "null"] {
            #expect(Self.refusal(SettingsRequest.self, #"{"acceptMode":\#(mode)}"#) == APIInput.acceptModeRule)
        }
        for alerts in ["{}", #"{"bogus":true}"#, #"{"offer":1}"#, #"{"offer":"true"}"#, #"{"offer":null}"#, "[]",
                       "null"] {
            #expect(Self.refusal(SettingsRequest.self, #"{"alerts":\#(alerts)}"#) == APIInput.alertsRule, "\(alerts)")
        }
        #expect(Self.refusal(SettingsRequest.self, #"{"location":null}"#) == nil)
        let every = AlertsChange.names.map { #""\#($0.name)":true"# }.joined(separator: ",")
        #expect(Self.refusal(SettingsRequest.self, #"{"alerts":{\#(every)}}"#) == nil)
    }

    // MARK: - watchOnlyOff, as today's command plus confirmed

    @Test func watchOnlyOffFollowsTodaysCommandRules() throws {
        let none = try PhoneWatchOnlyOffRequest.decoded(from: Data("{\(Self.watchBase),\"deviceId\":null}".utf8))
        #expect(none.deviceId == nil, "a null deviceId is none")
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(Self.watchBase),\"target\":null}") == nil)
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(Self.watchBase),\"minutes\":10}")
            == APIInput.minutesOnlySnooze)
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(Self.watchBase),\"minutes\":null}")
            == APIInput.minutesOnlySnooze)
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(Self.watchBase),\"target\":{\"phase\":\"X\"}}")
            == APIInput.targetOnlyOffers)
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(Self.watchBase),\"deviceId\":\"nope\"}")
            == "deviceId must be a UUID")
        let badId = Self.watchBase.replacingOccurrences(of: "00000000-0000-4000-8000-000000000001", with: "x")
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(badId)}") == "requestId must be a UUID")
        let dashboard = Self.watchBase.replacingOccurrences(of: "iphone", with: "dashboard")
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(dashboard)}") == PhoneWatchOnlyOffRequest.sourceRule)
        let unconfirmed = Self.watchBase.replacingOccurrences(of: "true", with: "false")
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(unconfirmed)}") == PhoneWatchOnlyOffRequest.confirmRule)
        let on = Self.watchBase.replacingOccurrences(of: "watchOnlyOff", with: "watchOnlyOn")
        #expect(Self.refusal(PhoneWatchOnlyOffRequest.self, "{\(on)}") == PhoneWatchOnlyOffRequest.commandRule)
    }

    @Test func phoneCommandDeviceMustMatchTheInstallHeader() throws {
        let install = UUID()
        #expect(PhoneWatchOnlyOffRequest(requestId: UUID()).matches(installId: install), "none named")
        #expect(PhoneWatchOnlyOffRequest(requestId: UUID(), deviceId: install).matches(installId: install))
        #expect(!PhoneWatchOnlyOffRequest(requestId: UUID(), deviceId: UUID()).matches(installId: install))
        let upper = try PhoneWatchOnlyOffRequest.decoded(
            from: Data("{\(Self.watchBase),\"deviceId\":\"\(install.uuidString.uppercased())\"}".utf8))
        #expect(upper.matches(installId: install), "ids compare in any case")
    }

    // MARK: - Relay and link reply

    @Test func ipHoldRelayIsRefusedFromTheReceiversOwnRole() {
        let fromProduction = IpHoldRelayRequest(until: t0, source: .production)
        #expect(fromProduction.isRelayable(to: .sandbox))
        #expect(!fromProduction.isRelayable(to: .production))
        #expect(IpHoldRelayRequest(until: t0, source: .sandbox).isRelayable(to: .production))
        #expect(!IpHoldRelayRequest(until: t0, source: .sandbox).isRelayable(to: .sandbox))
    }

    @Test func phoneLinkReplyRequiresTheAccountKey() {
        #expect(throws: (any Error).self) {
            try PhoneLink.decoded(from: Data(#"{"accounts":[],"bound":false,"canCreate":true}"#.utf8))
        }
        #expect((try? PhoneLink.decoded(from: Data(#"{"account":null,"accounts":[],"bound":false,"canCreate":true}"#
            .utf8))) != nil)
    }
}
