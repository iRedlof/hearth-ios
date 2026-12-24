#if DEBUG
import SwiftUI
import HearthKit

/// The tap-matrix release gate's seams (DEBUG only, Simulator only; docs/tap-matrix/).
///
/// - `-tapMatrixStub https://127.0.0.1:<port>`: points this install's Home Assistant (and so Hearth
///   Brain, which is the HA base URL + `/api/hearth_brain/sandbox/…`) at the loopback stub
///   (`scripts/tap-matrix/stub_server.py`). The app and the widget extension share the App Group
///   config, so every widget tap's command reaches the stub. Any host but 127.0.0.1 / localhost
///   is refused, so production and the real sandbox are unreachable by construction.
/// - `-tapMatrixStubOff`: removes it (and the stub's HA config).
/// - While a stub is set, every URL Hearth is asked to open (`onOpenURL`, `openFirst`) is posted to
///   the stub (`POST /_stub/event`), so "opens ChargePoint app" is proven on a Simulator that has
///   no ChargePoint app.
/// - `-tapMatrixRoutine`, `-tapMatrixDays`: settings lent to one case (`lendSettings`).
/// - `-tapMatrixFourthTile systemMedium`: three favourites, then the fourth without a reload (`addFourthTile`).
/// - `-tapMatrixGoodnight` (with a stub): runs the app's own `RunGoodnightIntent` once, as Shortcuts would, so that its real
///   notices can be tapped (N-GOODNIGHT). It never runs against anything but the loopback stub.
/// - `-tapMatrixExport`: writes the stub's data to Documents/tap-matrix/: each card stage's brain
///   snapshot (`stages/<id>.json`, the phone view exactly as the stage catalog's) and the demo
///   house's Home Assistant answers (`ha.json`).
enum TapMatrixSeams {
    static let stubFlag = "-tapMatrixStub"
    static let stubOffFlag = "-tapMatrixStubOff"
    static let placeholderFlag = "-tapMatrixPlaceholder"
    static let noDoorFlag = "-tapMatrixNoDoor"
    static let noAlarmFlag = "-tapMatrixNoAlarm"
    static let noGarageFlag = "-tapMatrixNoGarage"
    static let signedOutFlag = "-tapMatrixSignedOut"
    static let signInAfterFlag = "-tapMatrixSignInAfter"
    static let exportFlag = "-tapMatrixExport"
    static let goodnightFlag = "-tapMatrixGoodnight"
    static let fourthTileFlag = "-tapMatrixFourthTile"
    static let routineFlag = "-tapMatrixRoutine"
    static let daysFlag = "-tapMatrixDays"
    private static let stubKey = "tapMatrix.stub"
    private static let routineLentKey = "tapMatrix.routineLent"
    private static let daysLentKey = "tapMatrix.daysLent"
    static let stubToken = "tap-matrix-stub-token"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static var exportRequested: Bool { arguments.contains(exportFlag) }

    /// The stub's URL when it is a loopback HTTPS origin with no path; nil for anything else.
    static func loopbackStub(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host,
              host == "127.0.0.1" || host == "localhost",
              url.path.isEmpty || url.path == "/", url.query == nil, url.user == nil else { return nil }
        return url
    }

    static var stubURL: URL? { defaults?.string(forKey: stubKey).flatMap(loopbackStub) }

    static func applyLaunchArguments() {
        #if targetEnvironment(simulator)
        if arguments.contains(stubOffFlag) {
            lendSettings()
            defaults?.removeObject(forKey: stubKey)
            do { try HaConfigStore.clear() } catch { NSLog("[TapMatrix] clearing the stub config failed: \(error)") }
            WidgetReloads.all(.app)
            return
        }
        guard let index = arguments.firstIndex(of: stubFlag), index + 1 < arguments.count else { return }
        let raw = arguments[index + 1]
        guard let url = loopbackStub(raw) else {
            NSLog("[TapMatrix] refused stub \(raw): only https://127.0.0.1 or https://localhost")
            return
        }
        lendSettings()
        // CPB-PLACEHOLDER: the ChargePoint widget draws its placeholder entry while this seed lasts;
        // any other stub launch removes it, so it never outlives its case.
        if arguments.contains(placeholderFlag) {
            CpWidgetStageSeam(id: CpWidgetStageSeam.placeholderID, snap: .sample, state: nil,
                              until: Date().addingTimeInterval(CpWidgetStageSeam.lifetime)).save()
        } else if CpWidgetStageSeam.load(now: Date())?.id == CpWidgetStageSeam.placeholderID {
            CpWidgetStageSeam.clear()
        }
        var config = DemoHouseCatalog.config
        config.baseUrl = url.absoluteString.hasSuffix("/") ? String(url.absoluteString.dropLast()) : url.absoluteString
        config.token = stubToken
        if arguments.contains(signedOutFlag) { config.refreshToken = "" }   // APP-HOME-BANNER: HA needs sign-in
        if arguments.contains(noDoorFlag) {   // W-ALARM-NODOOR: no lock and no garage chosen
            config.lockId = ""; config.garageId = nil
            config.doorIdsJson = #"["binary_sensor.back_door","binary_sensor.patio_door"]"#
        }
        if arguments.contains(noAlarmFlag) { config.entityId = "" }   // APP-GOODNIGHT-ADDALARM: connected, no alarm chosen
        // W-NEAR-*: the alarm card's single door row. "" is None; nil is "never chosen", and Hearth then takes the one garage in Doors.
        // It leaves Doors too: there, a garage that isn't the card's own is a plain "Garage" line of the door table.
        if arguments.contains(noGarageFlag) {
            config.garageId = ""
            config.doorIdsJson = #"["binary_sensor.back_door","binary_sensor.patio_door"]"#
        }
        let fourthTile = arguments.firstIndex(of: fourthTileFlag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        if fourthTile != nil { config.favouriteIdsJson = DemoHouseCatalog.json(Array(DemoHouseCatalog.favouriteIDs.prefix(3))) }
        do {
            try HaConfigStore.save(config)
            defaults?.set(config.baseUrl, forKey: stubKey)
        } catch {
            NSLog("[TapMatrix] saving the stub config failed: \(error)")
        }
        forgetBrainCommand()
        WidgetReloads.all(.app)
        noteScope()
        runGoodnight()
        if let fourthTile { addFourthTile(size: fourthTile, launched: Date()) }
        // APP-HOME-TOAST: HA needs sign-in at launch, then is signed in again N s later (as a finished
        // web sign-in leaves it), while Home is showing.
        if let i = arguments.firstIndex(of: signInAfterFlag), i + 1 < arguments.count, let delay = Double(arguments[i + 1]) {
            var again = config
            again.refreshToken = DemoHouseCatalog.config.refreshToken
            let signedIn = again
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                do { try HaConfigStore.save(signedIn); WidgetReloads.all(.app) } catch {
                    NSLog("[TapMatrix] signing in again failed: \(error)")
                }
            }
        }
        #else
        NSLog("[TapMatrix] seams run on the Simulator only")
        #endif
    }

    /// W-TILE-MOVED: once the Favourites card of `size` has drawn three tiles for over 3 s, the fourth is a favourite again, and nothing
    /// reloads the card: its next read, a tap on ↻, draws a tile that has just come back. The stub is told when. Only while Hearth is in front.
    private static func addFourthTile(size: String, launched: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // The launch's own reload reads the three picks first: the card's record alone can be from before it.
            guard Date().timeIntervalSince(launched) > 5, tilesDrawn(size: size).map({ $0.count == 3 && Date().timeIntervalSince($0.from) > 3.5 }) == true,
                  let scope = HaConfigStore.context()?.scope else {
                if Date().timeIntervalSince(launched) < 40 { addFourthTile(size: size, launched: launched) }
                return
            }
            do {
                _ = try HaConfigStore.editConfig(expectedScope: scope) { $0.favouriteIdsJson = DemoHouseCatalog.json(DemoHouseCatalog.favouriteIDs) }
                note(["kind": "picks", "favourites": "\(HaConfigStore.load()?.favouriteIds.count ?? 0)"])
            } catch { NSLog("[TapMatrix] the fourth favourite wasn't added: \(error)") }
        }
    }

    /// How many tiles the Favourites card of `size` drew last, and since when (its App Group record, `TileCardHistoryStore`).
    private static func tilesDrawn(size: String) -> (count: Int, from: Date)? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup),
              let data = try? Data(contentsOf: container.appendingPathComponent("Library/Application Support/TileRuns/tile-cards.json")),   // not there yet: asked again
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let last = ((all["com.rohit.hearth.favourites|\(size)"] as? [String: Any])?["steps"] as? [[String: Any]])?.last,
              let names = (last["drawn"] as? [String: Any])?["names"] as? [Any], let from = last["from"] as? Double else { return nil }
        return (names.count, Date(timeIntervalSinceReferenceDate: from))
    }

    /// APP-SWITCH-ROUTINES-* and -COMMUTE-DAYS / -LASTDAY: what such a case changes on this phone is only lent. `-tapMatrixRoutine`
    /// turns Routines on with one routine learned; `-tapMatrixDays` lets the commute days stay as they were tapped. The first launch
    /// with the stub flag, or the stub-off one, that doesn't ask for it puts back what was there before, ahead of any widget's read, however the case ended.
    private static func lendSettings() {
        // What was there before: kept once, at the first launch that borrows it.
        if arguments.contains(routineFlag) {
            if defaults?.object(forKey: routineLentKey) == nil {
                do {
                    let history = try JSONEncoder().encode(ActionHistoryStore.load())
                    defaults?.set(["on": HouseFeaturesStore.routinesEnabled, "history": history] as [String: Any], forKey: routineLentKey)
                } catch { return NSLog("[TapMatrix] no routine lent, what was there can't be kept: \(error)") }
            }
            HouseFeaturesStore.routinesEnabled = true
            ActionHistoryStore.save(learnedRoutine(now: Date()))
        } else if let was = defaults?.dictionary(forKey: routineLentKey) {
            HouseFeaturesStore.routinesEnabled = was["on"] as? Bool ?? false
            do { ActionHistoryStore.save(try JSONDecoder().decode([ActionHistoryRecord].self, from: was["history"] as? Data ?? Data())) } catch {
                NSLog("[TapMatrix] the history before can't be read, none is left: \(error)")
                ActionHistoryStore.save([])
            }
            defaults?.removeObject(forKey: routineLentKey)
        }
        if arguments.contains(daysFlag) {
            if defaults?.object(forKey: daysLentKey) == nil { defaults?.set(CommuteStore.window.days.sorted(), forKey: daysLentKey) }
        } else if let was = defaults?.array(forKey: daysLentKey) as? [Int] {
            var window = CommuteStore.window
            window.days = Set(was)
            CommuteStore.window = window
            defaults?.removeObject(forKey: daysLentKey)
        }
    }

    /// The same two lights at 9:00 on each of the last six days: more than the four in seven that RoutinesSuggester asks for.
    private static func learnedRoutine(now: Date) -> [ActionHistoryRecord] {
        (1...6).compactMap { ago in
            Calendar.current.date(byAdding: .day, value: -ago, to: now)
                .flatMap { Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
                .map { ActionHistoryRecord(timestamp: $0, entityIDs: ["light.kitchen", "light.living_room"], sourceKey: "tapMatrix") }
        }
    }

    /// A seed starts a new case: the ChargePoint command of the one before, if its end was never heard, is not what this one's
    /// first command repeats (QA-312). Before the cards are drawn again. A command still waiting then writes nothing either.
    private static func forgetBrainCommand() {
        do { try CpBrainCommands.feedbackStore?.clear() } catch { NSLog("[TapMatrix] clearing the last brain command failed: \(error)") }
    }

    /// N-GOODNIGHT: the app's own action, nothing of it skipped or changed. Only with the flag, and only while the saved home
    /// is the loopback stub this launch named. As iOS does for an action, the app may go on for a while in the background.
    private static func runGoodnight() {
        guard arguments.contains(goodnightFlag) else { return }
        guard let stub = stubURL, let home = HaConfigStore.load()?.baseUrl, loopbackStub(home) == stub else {
            return NSLog("[TapMatrix] refused Goodnight: the saved home isn't the loopback stub")
        }
        Task {
            let held = await beginGoodnight()
            note(["kind": "goodnight", "run": "started"])
            do {
                _ = try await RunGoodnightIntent().perform()
                note(["kind": "goodnight", "run": "ended"])
            } catch {
                note(["kind": "goodnight", "run": "failed: \(error)"])
            }
            await endGoodnight(held)
        }
    }

    /// The run's background task, ended once: by the run, or by iOS when its time is over, which the stub is told.
    private final class Held: @unchecked Sendable { var id = UIBackgroundTaskIdentifier.invalid }

    @MainActor private static func beginGoodnight() -> Held {
        let held = Held()
        held.id = UIApplication.shared.beginBackgroundTask(withName: "tapMatrix.goodnight") {
            note(["kind": "goodnight", "run": "expired"]) { Task { @MainActor in endGoodnight(held) } }
        }
        return held
    }

    @MainActor private static func endGoodnight(_ held: Held) {
        guard held.id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(held.id)
        held.id = .invalid
    }

    /// The id of a notice the person tapped, told to the stub before anything is done about it: a banner shows no id.
    static func noteNotice(_ id: String) { note(["kind": "notice", "id": id]) }

    /// One opened URL, told to the stub (fire and forget: the harness reads the stub's log).
    static func noteOpened(_ url: URL, via: String) {
        note(["kind": "open", "url": url.absoluteString, "via": via])
    }

    /// DL-CONFIRM: the request scope this stub config was saved under, so the harness can build the
    /// brain-mode origin a legacy confirm link carries (CpBrainKeyOrigin). Loopback stub only.
    static func noteScope() {
        guard let scope = HaConfigStore.context()?.scope, !scope.isEmpty else { return }
        note(["kind": "scope", "scope": scope])
    }

    /// `done`: once the stub has it, or it can't be told (2 s at most).
    private static func note(_ body: [String: String], done: (@Sendable () -> Void)? = nil) {
        guard let stub = stubURL else { done?(); return }
        var request = URLRequest(url: stub.appendingPathComponent("_stub/event"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if done != nil { request.timeoutInterval = 2 }
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            done?()
            return NSLog("[TapMatrix] open note not encoded: \(error)")
        }
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error { NSLog("[TapMatrix] open note not delivered: \(error.localizedDescription)") }
            done?()
        }.resume()
    }
}

/// `-tapMatrixExport`: writes the stub's data and says how many stages it wrote.
struct TapMatrixExportScreen: View {
    @State private var status = "tap-matrix exporting"

    var body: some View {
        Text(status).font(.caption.monospaced()).padding().accessibilityIdentifier("tap-matrix-export")
            .task { status = Self.export() }
    }

    static func export() -> String {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return "tap-matrix export failed: no Documents"
        }
        let root = documents.appendingPathComponent("tap-matrix", isDirectory: true)
        let stagesDir = root.appendingPathComponent("stages", isDirectory: true)
        let now = Date()
        do {
            try? FileManager.default.removeItem(at: root)   // a fresh export each time; absent is fine
            try FileManager.default.createDirectory(at: stagesDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let inputs = CpCardStageInputs.all(now: now)
            var written = 0
            for input in inputs + extraInputs(now: now) {
                let view = Self.phoneView(input, now: now)
                let phone = try JSONSerialization.jsonObject(with: encoder.encode(view))
                let snapshot: [String: Any] = [
                    "now": ISO8601DateFormatter().string(from: now), "phone": phone, "requests": [],
                    "health": "ok", "spot": NSNull(), "watchOnly": false,
                    "target": target(input.state) ?? NSNull(),
                    "capabilities": ["auto": true, "stop": true, "widgetPush": true, "joinAuto": true],
                ]
                let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                try data.write(to: stagesDir.appendingPathComponent("\(input.id).json"))
                written += 1
            }
            // The brain's notice cards (CpBrainView's heads): phone absent (brain too old), null (not
            // read yet), another version (update Hearth), from the offer's snapshot.
            if let offer = try? Data(contentsOf: stagesDir.appendingPathComponent("04-offer.json")),
               let base = try JSONSerialization.jsonObject(with: offer) as? [String: Any] {
                var tooOld = base; tooOld.removeValue(forKey: "phone")
                var waiting = base; waiting["phone"] = NSNull()
                var newer = base
                if var phone = newer["phone"] as? [String: Any] { phone["version"] = 99; newer["phone"] = phone }
                for (id, body) in [("X-update-brain", tooOld), ("X-waiting", waiting), ("X-update-hearth", newer)] {
                    try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
                        .write(to: stagesDir.appendingPathComponent("\(id).json"))
                    written += 1
                }
            }
            let ha: [String: Any] = [
                "config": ["location_name": "Our Home", "components": ["hearth_brain", "api", "http"],
                           "unit_system": ["temperature": "°F"], "version": "2026.12.0"],
                "states": DemoHouseCatalog.allStateObjects,
                "templates": ["car": DemoHouseCatalog.carTemplateResult, "lights": DemoHouseCatalog.lightsTemplateResult,
                              "battery": DemoHouseCatalog.batteryTemplateResult],
                "logbook": DemoHouseCatalog.logbookResult,
            ]
            try JSONSerialization.data(withJSONObject: ha, options: [.sortedKeys])
                .write(to: root.appendingPathComponent("ha.json"))
            return "tap-matrix exported \(written)"
        } catch {
            return "tap-matrix export failed: \(error.localizedDescription)"
        }
    }

    /// A stage's phone view, with the brain's extra flags the tap-matrix stages need (`X-*`).
    private static func phoneView(_ input: CpCardStageInput, now: Date) -> CpBrainPhoneView {
        let v = CpCardStageInputs.brainView(input, now: now)
        var display = v.display
        if input.id == "B-idle-open" { display.showOpen = true }
        if input.id == "B-zero" { display.zeroIncluded = true }
        if input.id == "B-idle-paused" { display.autoControl = .resume }   // a resumable run, paused
        return CpBrainPhoneView(state: v.state, display: display, observedAt: v.observedAt, updatedAt: v.updatedAt,
                                offerExcluded: v.offerExcluded, charging: v.charging,
                                signInLapsed: input.id == "X-lapsed" ? true : v.signInLapsed,
                                autoSnoozeFailed: input.id == "X-snooze-now" ? true : v.autoSnoozeFailed)
    }

    /// The catalog's audit-only stages, by their inputs (`extraStages` builds them the same way), and
    /// the Beacon card's states (`B-*`: idle, ChargePoint signed out, no place set).
    private static func extraInputs(now: Date) -> [CpCardStageInput] {
        let idle = CpCardStageInputs.state(nil, auto: false, now: now)
        let signedOut = CpState(signedOut: true, account: cpAccount(hasSession: false, expired: false),
                                location: idle.location, now: idle.now, waitlist: .notQueued, charging: nil,
                                autoOn: false, floors: idle.floors, snoozesLeft: nil)
        let noPlace = CpState(signedOut: false, account: idle.account, location: nil, now: nil,
                              waitlist: .notQueued, charging: nil, autoOn: false, floors: [], snoozesLeft: nil)
        let st = { (status: String?, untilIn: TimeInterval?) in CpCardStageInputs.state(status, untilIn: untilIn, now: now) }
        var noStop = CpCardStageInputs.state(nil, charging: CpCardStageInputs.session(kwh: 7.4, kw: 6.6), now: now)
        if let c = noStop.charging {
            noStop.charging = CpCharging(sessionId: c.sessionId, powerKw: c.powerKw, energyKwh: c.energyKwh, minutes: c.minutes,
                                         canStop: false, miles: c.miles, vehicle: c.vehicle, charger: c.charger)
        }
        let charging = CpCardStageInputs.state(nil, charging: CpCardStageInputs.session(kwh: 7.4, kw: 6.6), now: now)
        let beacon = [("B-idle", "Idle, not in line", idle), ("B-signed-out", "ChargePoint signed out", signedOut),
                      ("B-setup", "No place set", noPlace),
                      ("B-idle-auto", "Idle, Auto on", CpCardStageInputs.state(nil, auto: true, now: now)),
                      ("B-idle-open", "Idle, with Open app", idle), ("B-zero", "Every charger excluded", idle),
                      ("B-idle-paused", "Idle, Auto paused (resumable)", idle),
                      // Before the waitlist opens the brain sends the idle card (no opens-later state, Q7).
                      ("B-soon", "Waitlist not open yet", idle),
                      // The run stages the catalog doesn't have yet (intent table §1c and LA-X-*).
                      ("X-offer-no-deadline", "Offer, deadline unknown", st("ACCEPT_PENDING", nil)),
                      ("X-snooze-now", "Offer, Auto's snooze failed", st("ACCEPT_PENDING", 1687)),
                      ("X-lapsed", "Charging, sign-in lapsed", charging),
                      ("X-canstop-false", "Charging, canStop false", noStop),
                      ("X-hold-up", "Hold time ran out", st("PENDING_PLUG_IN", -30)),
                      ("X-snooze-up", "Snooze ended", st("PASS", -30)),
                      ("X-prompt-up", "Not charging past its deadline", st("CHARGING_FAULT", -30)),
                      ("X-late-prompt", "Not charging, 20 s before its deadline", st("CHARGING_FAULT", 20)),
                      ("X-pending", "In line, pending", CpCardStageInputs.state("PENDING", untilIn: nil, now: now))]
        return CpCardStageCatalog.extraStages(now: now).map(\.input)
            + beacon.map { CpCardStageInput(id: $0.0, title: $0.1, caption: "tap-matrix Beacon state", state: $0.2) }
    }

    /// The offer the brain names in its snapshot (`HaBrainTarget`'s wire keys), from the state.
    private static func target(_ state: CpState) -> [String: Any]? {
        guard case let .inLine(_, status, _, offer, _) = state.waitlist else { return nil }
        var body: [String: Any] = ["phase": status,
                                   "stationIds": Array((state.location?.deviceIds ?? []).prefix(HaBrainTarget.maxStations))]
        if let offer {
            body["deviceId"] = offer.deviceId; body["port"] = offer.port; body["startMs"] = offer.startMs
        } else {
            body["deviceId"] = NSNull(); body["port"] = NSNull(); body["startMs"] = NSNull()
        }
        return body
    }
}
#endif
