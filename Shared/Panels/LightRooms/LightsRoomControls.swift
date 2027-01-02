import SwiftUI
import AppIntents
import os.log
import HearthKit

/// The intents of one drawing's controls. Each carries the place the drawing shows (`LightsControl`).
struct LightsRoomControls {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsRoomControls")

    let place: LightsPlace
    /// For the light tiles: the view stays.
    private let light: String

    init(place: LightsPlace) {
        self.place = place
        light = Self.text(LightsControl(place: place))
    }

    func open(_ room: LightRoomID, from place: LightsPlace) -> LightsPlaceIntent { move(.open(.room(room)), from: place) }
    var back: LightsPlaceIntent { move(.back, from: place) }
    func page(_ page: Int) -> LightsPlaceIntent { move(.page(page), from: place) }
    /// For what looks like a key or a tile but has nothing to do: it keeps its tap, which iOS would otherwise give to the
    /// light beside it.
    var stay: LightsPlaceIntent { page(place.page) }
    func toggle(_ id: String, turnOn: Bool) -> LightToggleIntent { LightToggleIntent(id, on: turnOn, control: light) }

    private func move(_ move: LightsMove, from place: LightsPlace) -> LightsPlaceIntent {
        LightsPlaceIntent(control: Self.text(LightsControl(place: place, move: move)))
    }

    /// Without its text a light's tile still works, but forgets its place.
    private static func text(_ control: LightsControl) -> String {
        do { return try control.text() } catch {
            logger.error("Couldn't write a Lights control: \(error.localizedDescription, privacy: .public)")
            return LightToggleIntent.unreadableControl
        }
    }
}
