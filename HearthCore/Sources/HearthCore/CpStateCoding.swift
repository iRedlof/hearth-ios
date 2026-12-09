import Foundation

/// `CpState` on the wire: Hearth Brain sends the state it built with this package's mapping
/// (snapshot `phone.state`, ruling R22), and the iPhone decodes it back into the same value.
///
/// One flat object. The reading half — `waitlist`, `charging`, `availability` (the state's `now`),
/// `floors`, `snoozesLeft` — is `CpProviderReading`'s own wire, with its validation, so a value
/// the iPhone would refuse to keep is refused here too. Beside it: `signedOut`, `account`,
/// `location` (null when none) and `autoOn`. Nothing in it is a secret: no token, no cookie, no
/// email.
extension CpState: Codable {
    private enum CodingKeys: String, CodingKey { case signedOut, account, location, autoOn }

    private struct AccountWire: Codable {
        let text: String
        let signedIn: Bool
        let needsReauth: Bool
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let reading = try CpProviderReading(from: decoder)
        let account = try values.decode(AccountWire.self, forKey: .account)
        self.init(signedOut: try values.decode(Bool.self, forKey: .signedOut),
                  account: CpAccount(text: account.text, signedIn: account.signedIn,
                                     needsReauth: account.needsReauth),
                  location: try values.decodeIfPresent(CpLocation.self, forKey: .location),
                  now: reading.availability, waitlist: reading.waitlist, charging: reading.charging,
                  autoOn: try values.decode(Bool.self, forKey: .autoOn),
                  floors: reading.floors, snoozesLeft: reading.snoozesLeft)
    }

    public func encode(to encoder: Encoder) throws {
        try CpProviderReading(waitlist: waitlist, charging: charging, availability: now, floors: floors,
                              snoozesLeft: snoozesLeft).encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(signedOut, forKey: .signedOut)
        try values.encode(AccountWire(text: account.text, signedIn: account.signedIn,
                                      needsReauth: account.needsReauth), forKey: .account)
        // Written as an explicit null when there is no location.
        try values.encode(location, forKey: .location)
        try values.encode(autoOn, forKey: .autoOn)
    }
}
