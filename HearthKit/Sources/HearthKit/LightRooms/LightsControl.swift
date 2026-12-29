import Foundation

/// What a control of the Lights widget carries, as text in its intent: the place its drawing showed. Working the place
/// out again at the tap could hold an order nobody saw (L-7).
public struct LightsControl: Codable, Equatable, Sendable {
    public let place: LightsPlace
    /// Where the tap leads; nil on a light's tile.
    public let move: LightsMove?

    public init(place: LightsPlace, move: LightsMove? = nil) { self.place = place; self.move = move }

    /// Nil for text this version can't read: a drawing from another version of Hearth may still be up.
    public init?(text: String) {
        guard let control = try? JSONDecoder().decode(LightsControl.self, from: Data(text.utf8)) else { return nil }
        self = control
    }

    /// The same drawing always gives the same text.
    public func text() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

// MARK: - The stored place

public typealias LightsPlaceRecord = LockedRecord<LightsPlace>

public extension LockedRecord where Value == LightsPlace {
    /// The medium widget's place. Two widgets of one size share it (ruling R6).
    init(lightsDirectory: URL) { self.init(directory: lightsDirectory, name: "lights-place-medium") }

    /// Saves where a move leads. Needs no network.
    func moved(_ control: LightsControl, now: Date) throws {
        guard let move = control.move else { return }
        try update { $0 = lightsPlace(control.place, after: move, now: now).switchedAsStored($0) }
    }

    /// A tap on light `id`, before anything is sent for it: why it may not send (nothing is stored then), or nil.
    func switched(_ id: String, _ control: LightsControl, now: Date) throws -> LightsTapRefusal? {
        try update { stored in
            if let refusal = lightsTapRefusal(control.place, id: id, stored: stored, now: now) { return refusal }
            stored = lightsPlace(control.place, switching: id, stored: stored, now: now)
            return nil
        }
    }

    /// The place to draw. One that no longer holds is removed, so a clock set back can't bring it back. One that holds gets
    /// the lights that joined its room. Both are worked out again from the record under its lock: a tap that came in
    /// between stays, and is drawn.
    func toDraw(rooms: [LightRoom], clock: () -> Date = { .now }) -> LightsPlace {
        // The time is taken after the record is read. Before it, a tap saved in between would look like one from the
        // future, and be forgotten.
        func kept(_ stored: LightsPlace, _ drawn: LightsPlace) -> LightsPlace? { drawn.isHeld ? stored.keeping(drawn) : nil }
        guard let stored = loadToDraw() else { return resolvedLightsPlace(nil, rooms: rooms, now: clock()) }
        let place = resolvedLightsPlace(stored, rooms: rooms, now: clock())
        guard kept(stored, place) != stored else { return place }
        do {
            return try update { current in
                let place = resolvedLightsPlace(current, rooms: rooms, now: clock())
                current = current.flatMap { kept($0, place) }
                return place
            }
        } catch {
            recordLogger.error("Couldn't store a Lights place: \(error.localizedDescription, privacy: .public)")
            return place
        }
    }
}

private extension LightsPlace {
    /// The drawing may be older than the last command: what was switched comes from the record.
    func switchedAsStored(_ stored: LightsPlace?) -> LightsPlace {
        LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: roomOrder, roomRows: roomRows, touchedAt: touchedAt,
                    wasHeld: wasHeld, tapped: tapped, switched: stored?.justSwitched(at: touchedAt) ?? [:], openedAt: openedAt)
    }
}
