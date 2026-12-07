import Foundation
import Testing
@testable import HearthKit

@Suite("Picker words: no HTTP codes, no raw ids")
struct PickerTextTests {
    private func scratch() -> UserDefaults {
        let name = "picker-text-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("door states in Android's words")
    func doorStates() {
        #expect(doorPickerStateWord(entityID: "binary_sensor.deck", state: "off") == "Shut")
        #expect(doorPickerStateWord(entityID: "binary_sensor.deck", state: "on") == "Open")
        #expect(doorPickerStateWord(entityID: "cover.garage", state: "closed") == "Shut")
        #expect(doorPickerStateWord(entityID: "cover.garage", state: "opening") == "Opening…")
        #expect(doorPickerStateWord(entityID: "lock.front", state: "locked") == "Locked")
        #expect(doorPickerStateWord(entityID: "lock.front", state: "unavailable") == "No signal")
        #expect(doorPickerStateWord(entityID: "lock.front", state: nil) == nil)
    }

    @Test("a server error never shows its status code")
    func failures() {
        #expect(pickerFailureText(HaError("Home Assistant replied 500", code: 500)) == "Can't reach Home Assistant")
        #expect(pickerFailureText(URLError(.cannotConnectToHost)) == "Can't reach Home Assistant")
        #expect(pickerFailureText(HaError("Signed out: sign in again", code: 401)) == "Signed out: sign in again")
        #expect(pickerFailureText(HaError("Your account changed. Reopen Settings to continue."))
                == "Your account changed. Reopen Settings to continue.")
        #expect(!pickerFailureText(HaError("Not found: check the entity", code: 404)).contains("404"))
    }

    @Test("an id alone reads as a name")
    func readable() {
        #expect(readableEntityName("cover.garage_door") == "Garage door")
        #expect(readableEntityName("binary_sensor.shed_door") == "Shed door")
        #expect(readableEntityName("plain") == "Plain")
    }

    @Test("last-known names outlive the list")
    func cache() {
        let defaults = scratch()
        PickerNameCache.remember([HaEntity(id: "binary_sensor.back_door", name: "Main door"),
                                  HaEntity(id: "cover.x", name: "cover.x")], defaults: defaults)
        #expect(PickerNameCache.displayName("binary_sensor.back_door", defaults: defaults) == "Main door")
        #expect(PickerNameCache.displayName("cover.x", defaults: defaults) == "X")
        #expect(PickerNameCache.displayName("binary_sensor.shed_door", defaults: defaults) == "Shed door")
    }

    @Test("entities carry their state")
    func entityState() {
        let json = #"[{"entity_id":"binary_sensor.deck","state":"off","attributes":{"friendly_name":"Deck door"}}]"#
        #expect(parseEntities(json).first?.state == "off")
    }
}

@Suite("Home Assistant contact record")
struct HaContactTests {
    private func scratch() -> UserDefaults {
        let name = "ha-contact-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("paused since is set once and cleared on sign-in")
    func pausedSince() {
        let defaults = scratch()
        let first = Date(timeIntervalSince1970: 1000)
        #expect(HaContactStore.syncPaused(.needsSignIn, now: first, defaults: defaults) == first)
        #expect(HaContactStore.syncPaused(.needsSignIn, now: first.addingTimeInterval(600), defaults: defaults) == first)
        #expect(HaContactStore.syncPaused(.connected, now: first, defaults: defaults) == nil)
        #expect(HaContactStore.pausedSince(defaults: defaults) == nil)
    }

    @Test("home name and contact round-trip; clear forgets them")
    func roundTrip() {
        let defaults = scratch()
        HaContactStore.saveHomeName("  Our Home ", defaults: defaults)
        HaContactStore.recordContact(Date(timeIntervalSince1970: 5), defaults: defaults)
        #expect(HaContactStore.homeName(defaults: defaults) == "Our Home")
        #expect(HaContactStore.lastContact(defaults: defaults) == Date(timeIntervalSince1970: 5))
        HaContactStore.clear(defaults: defaults)
        #expect(HaContactStore.homeName(defaults: defaults) == nil)
        #expect(HaContactStore.lastContact(defaults: defaults) == nil)
    }

    @Test("location_name from /api/config")
    func locationName() {
        #expect(haLocationName(configJson: #"{"location_name":"Our Home","version":"2026.1"}"#) == "Our Home")
        #expect(haLocationName(configJson: "<html>") == nil)
        #expect(haLocationName(configJson: #"{"location_name":""}"#) == nil)
    }

    @Test("discovered address prefers https, then the server's own URL, then host:port")
    func discovered() {
        #expect(haDiscoveredAddress(txt: ["internal_url": "http://192.168.1.5:8123", "external_url": "https://home.example.com/"],
                                    host: nil, port: nil) == "https://home.example.com")
        #expect(haDiscoveredAddress(txt: ["base_url": "http://ha.local:8123"], host: nil, port: nil) == "http://ha.local:8123")
        #expect(haDiscoveredAddress(txt: [:], host: "homeassistant.local.", port: 8123) == "http://homeassistant.local:8123")
        #expect(haDiscoveredAddress(txt: [:], host: nil, port: nil) == nil)
    }
}
