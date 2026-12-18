import Foundation

/// The live session's extras the brain sends beside its phone view (`phone.charging`, brain 0.3.9;
/// `phone.chargingNumbersUnavailable`, brain 0.3.29): the power, when the site says to move, and
/// whether ChargePoint gives no numbers for the session. The Lock Screen widgets draw them; the
/// Home Screen card already has them in its words (`CpSnapshot.portNote`).
public struct CpBrainCharging: Codable, Sendable, Equatable {
    /// The session's power now, kW; nil before a read.
    public let kw: Double?
    /// Session start plus the site's longest charge; nil when the limit is not known.
    public let moveBy: Date?
    /// ChargePoint gives no numbers for this session (QA-45).
    public let numbersUnavailable: Bool

    public init(kw: Double?, moveBy: Date?, numbersUnavailable: Bool = false) {
        self.kw = kw; self.moveBy = moveBy; self.numbersUnavailable = numbersUnavailable
    }
}

public extension CpBrainViewDecoder {
    /// The snapshot's `phone.charging` and `phone.chargingNumbersUnavailable`. nil when neither is
    /// there (not charging, or a brain before them). A part that cannot be read is left out, never
    /// guessed: a power that is not a finite number is nil.
    static func charging(_ data: Data) -> CpBrainCharging? {
        guard let phone = (try? decoder.decode(ChargingBody.self, from: data))?.phone else { return nil }
        let unavailable = phone.chargingNumbersUnavailable == true
        guard phone.charging != nil || unavailable else { return nil }
        let kw = phone.charging?.kw.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return CpBrainCharging(kw: kw, moveBy: phone.charging?.moveBy, numbersUnavailable: unavailable)
    }

    private struct ChargingBody: Decodable {
        struct Charging: Decodable {
            let kw: Double?
            let moveBy: Date?
            private enum Keys: String, CodingKey { case kw, moveBy }
            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: Keys.self)
                kw = try? container.decodeIfPresent(Double.self, forKey: .kw)
                moveBy = try? container.decodeIfPresent(Date.self, forKey: .moveBy)
            }
        }
        struct Phone: Decodable {
            let charging: Charging?
            let chargingNumbersUnavailable: Bool?
            private enum Keys: String, CodingKey { case charging, chargingNumbersUnavailable }
            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: Keys.self)
                charging = try? container.decodeIfPresent(Charging.self, forKey: .charging)
                chargingNumbersUnavailable = try? container.decodeIfPresent(Bool.self, forKey: .chargingNumbersUnavailable)
            }
        }
        let phone: Phone?
        private enum Keys: String, CodingKey { case phone }
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            phone = try? container.decodeIfPresent(Phone.self, forKey: .phone)
        }
    }
}
