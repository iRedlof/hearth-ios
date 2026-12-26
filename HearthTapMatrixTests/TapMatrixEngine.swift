import XCTest

/// The tap matrix's engine (docs/tap-matrix/plan.md): it runs `docs/tap-matrix/cases.json` against
/// the real SpringBoard, WidgetKit and ActivityKit, with every command answered by the loopback stub
/// (`scripts/tap-matrix/stub_server.py`). For each case it taps, then reads four things: which app
/// came forward, what the card draws now, what reached the stub (commands, HA services, re-reads)
/// and which URLs Hearth was asked to open. It never fails the XCTest itself for a product mismatch:
/// each case's verdict is a `TAPMATRIX-RESULT` line (and a JSONL row) the run's record is built from.
/// A harness fault (no stub, a widget it can't place) is an XCTest failure.
@MainActor
final class TapMatrix {
    struct Config {
        let stub: URL
        let cases: URL
        let results: URL?
        /// A scoped run's rows (scope_rows.py); nil: a full run, which taps everything.
        let scopeRows: URL?
        let apps: URL?
        /// PRACTICE ONLY (practice_cases.py): the cases a ChargePoint sweep's method taps, its sweep left out. Nil: every method runs whole.
        let onlyCases: Set<String>?
        /// TRIAL ONLY (`TAPMATRIX_TRIAL`): "press": in a ChargePoint sweep a judged tap on "Check again" brings the card's next read, instead of
        /// waiting for it. "groups": empty points far from every key and from all that moves are tapped five in a row; "planted": one of the first
        /// group's taps goes to a key, and the group must fail. Empty: off, as in every counted run.
        let trial: Set<String>

        static func load() -> Config? {
            let env = ProcessInfo.processInfo.environment
            guard let stub = env["TAPMATRIX_STUB"].flatMap(URL.init(string:)),
                  let cases = env["TAPMATRIX_CASES"].map(URL.init(fileURLWithPath:)) else { return nil }
            return Config(stub: stub, cases: cases, results: env["TAPMATRIX_RESULTS"].map(URL.init(fileURLWithPath:)),
                          scopeRows: env["TAPMATRIX_SCOPE_ROWS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) },
                          apps: env["TAPMATRIX_APPS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) },
                          onlyCases: practiceCases(env["TAPMATRIX_ONLY_CASES"]), trial: practiceCases(env["TAPMATRIX_TRIAL"]) ?? [])
        }

        /// Pure, self-tested: not set or empty means no switch at all.
        static func practiceCases(_ text: String?) -> Set<String>? {
            text.flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }
        }
    }

    let config: Config
    let doc: [String: Any]
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let hearth = XCUIApplication(bundleIdentifier: "com.rohit.hearth")
    private let others: [(String, XCUIApplication)] = [
        ("safari", XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")),
        ("appstore", XCUIApplication(bundleIdentifier: "com.apple.AppStore")),
    ]
    private var installed: [(String, XCUIApplication)] = []
    static let site = "Harbor Garage"

    init(config: Config) throws {
        self.config = config
        let data = try Data(contentsOf: config.cases)
        guard let doc = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "TapMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: "cases.json is not an object"])
        }
        self.doc = doc
        guard let url = config.scopeRows else { return }
        // A scope that can't be read fails the method: it never means "skip" or "tap everything" by accident.
        guard let lists = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let inside = lists["inScope"] as? [String], !inside.isEmpty, let outside = lists["outOfScope"] as? [String] else {
            throw NSError(domain: "TapMatrix", code: 2, userInfo: [NSLocalizedDescriptionKey: "scope-rows.json isn't a scope's rows"])
        }
        inScope = Set(inside); outOfScope = Set(outside)
        symptoms = lists["symptoms"] as? [String: [[String: Any]]] ?? [:]
    }

    // MARK: - A scoped run's rows

    private var inScope = Set<String>(), outOfScope = Set<String>()
    /// The one failure each known-failing row may have in this scope (symptoms.py): recorded as failed all the same.
    private var symptoms: [String: [[String: Any]]] = [:]
    private var scoped: Bool { !inScope.isEmpty }
    /// App launches by this method, counted as they happen (the Simulator renders black after about 20).
    private var launches = 0
    /// Every result written so far, and the failed ones that fail the method.
    private var written = 0, failed = 0, failures: [String] = []

    /// Not tapped only when the scope's own list says the row is out and nothing says it is in: a row in
    /// neither list (unknown, or a full run's empty lists) is tapped.
    static func skips(_ row: String, inScope: Set<String>, outOfScope: Set<String>) -> Bool {
        outOfScope.contains(row) && !inScope.contains(row)
    }

    /// A control whose row (already decided) is out of the run's scope: listed as not tapped, never as passed.
    private func skipped(gid: String, row: String, target: String) -> Bool {
        guard Self.skips(row, inScope: inScope, outOfScope: outOfScope) else { return false }
        write(gid: gid, row: row, target: target, result: "outOfScope", detail: "outOfScope, not tapped")
        return true
    }

    var groups: [[String: Any]] { doc["groups"] as? [[String: Any]] ?? [] }

    // MARK: - Running a test method's groups

    func run(method: String) {
        defer { finish(method: method) }
        methodMark = UUID().uuidString
        if let fault = loadApps() {
            record(gid: method, row: "*", target: "the Simulator's apps", pass: false, detail: "HARNESS FAULT: \(fault)"); return
        }
        Self.placedThisMethod = false
        if let fault = Self.resolverSelfTest() {
            record(gid: method, row: "*", target: "resolver self-test", pass: false, detail: fault); return
        }
        let mine = groups.filter { $0["method"] as? String == method }
        XCTAssertFalse(mine.isEmpty, "cases.json has no group for \(method)")
        if !mine.contains(where: { $0["neverAsked"] as? Bool == true }) { answerHearthPermissions(wait: 1) }   // there the ask is the case's own
        heardTo = stubSeq()
        for group in mine { runGroup(group) }
    }

    /// The method's end line (method_results.py: without it the method didn't finish), then its verdict:
    /// no result, or any recorded failure the scope doesn't allow, "*" included, fails the XCTest method.
    private func finish(method: String) {
        listenAfterTheLast()
        if holds > 0 { NSLog("TAPMATRIX-HOLDS %d taps waited for a planned read, %.0f s in all", holds, heldBack) }
        caseStart()   // nothing is left to start: what the last tap sent after its verdict
        if launches > Render.maxLaunchesPerTest {
            record(gid: method, row: "*", target: "app launches", pass: false, detail: "\(launches) launches, at most \(Render.maxLaunchesPerTest)")
        }
        var end: [String: Any] = ["method": method, "count": written, "failed": failed, "unexpected": failures.count, "launches": launches]
        if !silentSetup.isEmpty { end["setup"] = silentSetup }
        if let data = try? JSONSerialization.data(withJSONObject: end, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) {
            NSLog("TAPMATRIX-END %@", line)
        }
        if let why = Self.methodFault(written: written, failures: failures) { XCTFail("\(method): \(why)") }
    }

    static func methodFault(written: Int, failures: [String]) -> String? {
        if written == 0 { return "no result at all" }
        return failures.isEmpty ? nil : "\(failures.count) recorded failures: \(failures.prefix(10).joined(separator: "; "))"
    }

    /// Whether a result fails its method: every failed one does, except a row's one approved symptom in this scope.
    static func failsMethod(row: String, result: String, gid: String, target: String, facts: [String: Any]?,
                            symptoms: [String: [[String: Any]]]) -> Bool {
        result == "failed" && !(symptoms[row] ?? []).contains { isSymptom($0, gid: gid, target: target, facts: facts) }
    }

    /// symptoms.py's `matches`, on the same rule: every fact present and exactly as the rule says.
    static func isSymptom(_ rule: [String: Any], gid: String, target: String, facts: [String: Any]?) -> Bool {
        func full(_ pattern: String, _ text: String) -> Bool {
            text.range(of: "^(?:\(pattern))$", options: .regularExpression) == text.startIndex..<text.endIndex
        }
        guard let facts, facts["fault"] == nil,
              (rule["groups"] as? [String] ?? []).contains(gid), full(rule["target"] as? String ?? "", target),
              let tapped = facts["tapped"] as? Bool, tapped == rule["tapped"] as? Bool,
              let front = facts["front"] as? String, front == rule["front"] as? String,
              facts["screen"] as? String == rule["screen"] as? String,
              let sent = facts["sent"] as? [String], let opens = facts["opens"] as? [String],
              let want = rule["opens"] as? [String] else { return false }
        if !sent.isEmpty {
            guard rule["recheck"] as? Bool == true, sent == ["checkPlugs"], let checks = facts["rechecks"] as? [[String: Bool]],
                  checks == [["byApp": true, "afterHome": true]] else { return false }
        }
        guard opens.count == want.count, zip(want, opens).allSatisfy({ full($0, $1) }) else { return false }
        if let keys = rule["keys"] as? [String] { return facts["keys"] as? [String] == keys }
        return true
    }

    /// Hearth's own permission asks (notifications, Live Activities) sit over SpringBoard after a
    /// launch and would block every tap (dry run 2026-12-20: the notification ask hid the widget
    /// gallery, so the card was never placed). Only these are answered (Allow); any other alert is
    /// still refused by `systemOverlay`.
    @discardableResult
    private func launch(_ args: [String], appearance: Render.Appearance, demoHouse: Bool) -> XCUIApplication {
        launches += 1; launchedAt = Date().timeIntervalSince1970
        return Render.launch(args, appearance: appearance, demoHouse: demoHouse)
    }

    func answerHearthPermissions(wait: TimeInterval) { Self.answerHearthPermissions(springboard, wait: wait) }

    /// The one predicate any Allow is tapped under (review I7): an alert naming Hearth AND notifications
    /// or Live Activities. Nothing else is ever answered.
    static let hearthPermissionAsk = NSPredicate(format:
        "label CONTAINS[c] 'Hearth' AND (label CONTAINS[c] 'Notifications' OR label CONTAINS[c] 'Live Activities')")

    static func answerHearthPermissions(_ springboard: XCUIApplication, wait: TimeInterval) {
        let deadline = Date().addingTimeInterval(wait)
        repeat {
            if let allow = hearthAllow(springboard) {
                allow.tap(); Thread.sleep(forTimeInterval: 1)
            } else if Date() >= deadline { return } else { Thread.sleep(forTimeInterval: 0.5) }
        } while true
    }

    /// The Allow of Hearth's own ask, wherever SpringBoard draws it: an alert, or (the Lock Screen's
    /// "Allow Live Activities from Hearth?", re-review I-5) a card that isn't an XCUI alert. The ask is
    /// found only by the one predicate; its Allow is the single Allow button inside the ask's own
    /// container, never any Allow on screen.
    static func hearthAllow(_ springboard: XCUIApplication) -> XCUIElement? {
        let alert = springboard.alerts.matching(hearthPermissionAsk).firstMatch
        if alert.exists { let allow = alert.buttons["Allow"]; return allow.exists ? allow : nil }
        let ask = springboard.descendants(matching: .any).matching(hearthPermissionAsk).firstMatch
        guard ask.exists else { return nil }
        let container = springboard.otherElements.containing(hearthPermissionAsk)
        for i in 0..<min(container.count, 12) {
            let c = container.element(boundBy: i)
            guard let card = try? c.snapshot(), card.frame.height < 500 else { continue }   // the ask's own card, not the whole screen
            let allows = c.buttons.matching(NSPredicate(format: "label == 'Allow'"))
            if allows.count == 1, liveRead(allows.firstMatch, screen: springboard.frame)?.1 == true { return allows.firstMatch }
        }
        NSLog("TAPMATRIX Hearth's ask is drawn but its own Allow wasn't found: %@", ask.label)
        return nil
    }

    private func runGroup(_ group: [String: Any]) {
        let gid = group["id"] as? String ?? "?"
        let surface = group["surface"] as? String ?? ""
        let seed = group["seed"] as? [String: Any] ?? [:]
        NSLog("TAPMATRIX group %@ (%@)", gid, surface)
        currentCase = nil; runningGroup = gid; runningSurface = surface
        switch surface {
        case "cp-widget" where seed["placeholder"] as? Bool == true: runPlaceholder(group, gid: gid, seed: seed)
        case "cp-widget", "cp-near": runCard(group, gid: gid, seed: seed, place: { self.placeChargePoint() }, locate: { self.cardFrame() })
        case "cp-lock": runLiveActivity(group, gid: gid, seed: seed)
        case "cp-island": runIsland(group, gid: gid, seed: seed)
        case "cp-compact": runCompact(group, gid: gid, seed: seed)
        case "widget": runWidget(group, gid: gid, seed: seed)
        case "deeplink": runDeepLinks(group, gid: gid)
        case "app", "app-ask": runApp(group, gid: gid)
        case "probe": runProbe(group, gid: gid, seed: seed)
        default: XCTFail("unknown surface \(surface) in \(gid)")
        }
    }

    // MARK: - The ChargePoint card on the Home Screen

    private func runCard(_ group: [String: Any], gid: String, seed: [String: Any], place: () -> Void,
                         locate: @escaping () -> CGRect?) {
        scope = nil
        catcher = "chargePoint"; defer { catcher = nil }
        var placementFault: String?
        guard seedStage(seed) else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stage not seeded") }
        home()
        if waitForCard(locate, timeout: 8) == nil, !Self.placedThisMethod {
            Self.placedThisMethod = true
            placementFault = sentWhile(place)
            seedStage(seed); home()
        }
        if placementFault == nil, Self.placedThisMethod, let card = waitForCard(locate) { placementFault = notHearths(card) }
        if let fault = placementFault { return record(gid: gid, row: "*", target: "locate", pass: false, detail: "HARNESS FAULT: \(fault)") }
        guard let frame = waitForCard(locate) else {
            Render.shot("tapmatrix__\(gid)__missing", group: "tap-matrix", reached: gid, shows: "card missing", source: "SpringBoard")
            return record(gid: gid, row: "*", target: "locate", pass: false, detail: "the card isn't on the Home Screen")
        }
        let base = bodyHash(frame)
        // A slow command (stub: 50 s) goes through by itself: the base is waited for, never re-seeded away from under it.
        settleWait = seed["commandMode"] as? String == "slow" ? 70 : 12
        defer { settleWait = 12 }
        markerPrefix = true
        currentMarker = widgetFrame(containing: Self.site) != nil ? Self.site : "ChargePoint"
        startHomeBase(gid)
        signatureKeys = labels(in: frame).filter(\.isButton).map(\.label)
        baseSignature = liveSignature(frame); stillSaid = seed["mayStillSay"] as? String
        defer { currentMarker = nil; endHomeBase(); baseSignature = nil; stillSaid = nil }
        let explicit = group["cases"] as? [[String: Any]] ?? []
        var explicitLabels = Set<String>()
        // One frame for the group: re-located only after a case brought an app forward.
        cardCache = frame
        cardRelocate = { locate() }
        for c in explicit {
            if let target = c["target"] as? [String: Any], target["kind"] as? String == "key", let l = target["label"] as? String {
                explicitLabels.insert(l)
            }
            guard Self.practises(c, only: config.onlyCases) else { continue }
            runCase(c, gid: gid, frame: { self.cardCache ?? frame }, base: base, reseed: { self.seedStage(seed); self.home() })
        }
        if config.onlyCases != nil { NSLog("TAPMATRIX PRACTICE: %@ without its sweep, for no record", gid) }
        if config.onlyCases == nil, let rules = (group["discover"] as? [String: Any])?["rules"] as? [[String: Any]] {
            discover(rules: rules, gid: gid, frame: { self.cardCache ?? frame }, base: base, skip: explicitLabels,
                     reseed: { self.seedStage(seed); self.home() })
        }
        if let rules = group["near"] as? [[String: Any]] {
            near(rules: rules, identity: [], gid: gid, frame: { self.cardCache ?? frame }, base: base,
                 reseed: { self.seedStage(seed); self.home() })
        }
        cardRelocate = nil
    }

    /// Whether a case is tapped: every one, unless practice named some (pure, self-tested).
    static func practises(_ c: [String: Any], only: Set<String>?) -> Bool { only.map { $0.contains(c["id"] as? String ?? "") } ?? true }

    static var placedThisMethod = false

    /// CPB-PLACEHOLDER: the card is found on a live stage first (the skeleton has no accessible text),
    /// then the app seeds the provider's placeholder entry (`-tapMatrixPlaceholder`); it must redraw
    /// there, then every point of it is a no-op. The next stub launch removes the seed.
    private func runPlaceholder(_ group: [String: Any], gid: String, seed: [String: Any]) {
        scope = nil
        guard seedStage(seed) else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stage not seeded") }
        home()
        let placing = waitForCard({ self.cardFrame() }, timeout: 8) == nil
        let sent = placing ? sentWhile(placeChargePoint) : nil
        if placing { seedStage(seed); home() }
        guard let frame = waitForCard({ self.cardFrame() }) else {
            return record(gid: gid, row: "*", target: "locate", pass: false, detail: "the card isn't on the Home Screen")
        }
        if let fault = sent ?? (placing ? notHearths(frame) : nil) {
            return record(gid: gid, row: "*", target: "locate", pass: false, detail: "HARNESS FAULT: \(fault)")
        }
        let live = bodyHash(frame)
        let app = launch(["-tapMatrixStub", config.stub.absoluteString, "-tapMatrixPlaceholder"], appearance: .dark, demoHouse: false)
        Thread.sleep(forTimeInterval: 2.5); app.terminate(); home()
        var drawn = false
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !drawn {
            Thread.sleep(forTimeInterval: 1)
            drawn = bodyHash(frame) != live && widgetFrame(containing: Self.site) == nil
        }
        defer { seedStage(["stage": "B-idle"]) }   // a stub launch without the flag removes the seed
        guard drawn else {
            Render.shot("tapmatrix__\(gid)__no-placeholder", group: "tap-matrix", reached: gid, shows: "placeholder not drawn", source: "SpringBoard")
            return record(gid: gid, row: "*", target: "placeholder", pass: false, detail: "the placeholder entry wasn't drawn in 20 s")
        }
        let base = bodyHash(frame)
        currentMarker = "placeholder"; startHomeBase("placeholder"); catcher = "chargePoint"
        defer { currentMarker = nil; endHomeBase(); catcher = nil }
        cardCache = frame; cardRelocate = { frame }
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            runCase(c, gid: gid, frame: { frame }, base: base, reseed: {})
            if frontmost() != "springboard" { home() }
        }
    }

    private func waitForCard(_ locate: () -> CGRect?, timeout: TimeInterval = 25) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let f = locate() { return f }
            Thread.sleep(forTimeInterval: 1)
        }
        return nil
    }

    /// The ChargePoint card: the smallest SpringBoard element holding the stage's site text.
    func cardFrame() -> CGRect? {
        // The stage's site; a card with no place or a notice card titles itself "ChargePoint".
        let find = { self.widgetFrame(containing: Self.site) ?? self.widgetFrame(containing: "ChargePoint") }
        // The current page first, for a while: a widget redrawing (after Hearth's foreground reload)
        // drops out of the tree for a moment.
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let f = find() { return f }
            Thread.sleep(forTimeInterval: 0.5)
        }
        // Then from page 1 (Home goes there), leftwards only: a right swipe there is the Today view.
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.2)
        for page in 0..<5 {
            if let f = find() { return f }
            if springboard.descendants(matching: .any)["App Library"].exists { break }   // past the last page
            if page < 4 { springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.9) }
        }
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.2)
        logWidgets("ChargePoint card not found")
        return nil
    }

    /// What WidgetKit draws on this page, for a harness fault's evidence.
    func logWidgets(_ why: String) {
        let texts = (try? springboard.snapshot()).map { root -> [String] in
            var out: [String] = []
            func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText, !n.label.isEmpty { out.append(n.label) }; n.children.forEach(walk) }
            walk(root); return out
        } ?? []
        let probe = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Harbor' OR label CONTAINS[c] 'Leave'"))
        let line = "texts: " + texts.prefix(40).joined(separator: " | ") + "\nquery: " + String(probe.debugDescription.prefix(2500))
        NSLog("TAPMATRIX widgets (%@)\n%@", why, line)
        Render.shot("tapmatrix__widgets__\(Self.slug(why))", group: "tap-matrix", reached: why, shows: line, source: "SpringBoard")
    }

    // MARK: - One case

    private func runCase(_ c: [String: Any], gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) {
        currentCase = c["id"] as? String   // every runner's cases answer by id (re-review I-3: the CP card's did not)
        alertNote = nil; proofWords = []; proofBefore = nil   // a widget case never inherits an app case's proofs
        let row = c["row"] as? String ?? "?"
        let target = c["target"] as? [String: Any] ?? [:]
        var expect = c["expect"] as? [String: Any] ?? [:]
        if skipped(gid: gid, row: row, target: describe(target)) { return }
        if let why = Self.secondTapFault(target["steps"] as? [[String: Any]] ?? [], asks: Self.asks(runningSurface)) {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: why)
        }
        operations = Self.operations(of: target, expect: expect, keys: operationKeys)
        currentStepWords = expect["outcome"] as? String == "step" ? expect["all"] as? [String] : nil
        stepBefore = nil; keysBefore = nil; rehostFault = nil
        let restsFirst = (target["steps"] as? [[String: Any]])?.first?["atRest"] as? Bool == true   // a text tapped with no step before it
        if target["kind"] as? String == "point" || restsFirst, let why = waitFirst(expect, reseed: reseed) {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: \(why)")
        }
        guard ensureBase(frame: frame, base: base, reseed: reseed) else {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: \(baseFault ?? "base not shown")")
        }
        // Also a case that isn't judged clears the command it sent (fix run of 2026-12-23: a garage's step was left on the card by an opening
        // that ended NOT PROVEN, and the four after it failed on their base). After a judged case nothing is left, and nothing is done.
        defer { if let since = resetSeq { resetAlarm(since: since, gid: gid, frame: frame, reseed: reseed) } }
        // A case acts only on a settled card (the same picture twice, 0.8 s apart, up to 8 s) and never
        // on a read cached by an earlier case: a step drawn late, past the last judge's window, put its
        // answer key where the next case's key had been (rerun 1: an "Accept now" answered by "Snooze").
        readCache = nil
        if !base.isEmpty { settle(frame()) }
        if target["kind"] as? String == "point", expect["outcome"] as? String ?? "noop" == "noop", let why = expectCaught(&expect, reseed: reseed, measured: { self.ensureBase(frame: frame, base: base, reseed: reseed) }) {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: \(why)")
        }
        let f = frame()
        // The island has no pixel base (its time bar animates, and the system expands and collapses it):
        // there a no-op is judged by nothing sent, nothing opened and the Home Screen kept (rerun 1).
        let before = base.isEmpty ? "" : (expect["outcome"] as? String ?? "noop" == "noop" ? freshBodyHash(f) : bodyHash(f))
        // The card's own keys at its base, for a close's positive evidence (re-review I-4).
        caseBaseItems = labels(in: f)
        caseBaseKeys = caseBaseItems.filter(\.isButton).map(\.label)
        if expect["outcome"] as? String == "step", let all = expect["all"] as? [String] {
            stepBefore = liveDrawn(all, baseKeys: caseBaseKeys, in: f)   // nil (unread): no step passes
        }
        if expect["outcome"] as? String ?? "noop" == "noop" { keysBefore = liveKeys(in: f); sigBefore = cardSignature(f) }
        closeBaseSeen = expect["outcome"] as? String == "closes" && scope != nil ? Self.seenLines(rehostedText(f)) : nil
        guard stageShown else { return record(gid: gid, row: row, target: describe(target), pass: false, detail: Self.notShown) }
        guard base.isEmpty || stepClosed() else {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: the stub didn't forget the step before")
        }
        let seq = caseStart()
        lastAmbiguity = nil
        if let overlay = systemOverlay() {
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: "OVERLAY: \(overlay); no tap judged under it")
        }
        markSeq = nil; markHash = nil; caseSeq = seq; setupFault = nil; flowBlankTaps = nil; waitingBlankTaps = nil; waitingTaps = 1; waitingTapMade = false; rowLanding = nil; tileOpenings = nil; tileWords = []; flowReadsFrom = nil; heldTimes = nil
        textTapped = false; pictureBefore = nil; openStep = nil; workingText = nil; workingFault = nil; busyKeys = nil
        seenNote = nil; againPicture = nil; doubleTapGap = nil   // a case that ended before its verdict left its own (2026-12-24: "0.89 s apart" of the case before)
        touches = []; blindAt = nil; landingFault = nil; newKeyFrom = nil; blindRead = nil; seenDrawnAt = nil; doubleTapMarks = nil
        if target["kind"] as? String == "moved" { return judgeMoved(target, gid: gid, row: row, expect: expect, seq: seq, frame: frame) }
        if target["kind"] as? String == "overdue" { return judgeOverdue(target, gid: gid, row: row, expect: expect, seq: seq, frame: frame, reseed: reseed) }
        moving = (expect["moving"] as? [String: Any]).map(Moving.init)
        guard perform(target, frame: f) else {
            // A key that isn't drawn: what IS drawn, on a card proven at its base with nothing sent (QA-104's symptom).
            // The answer keys: every button but the header's one ↻.
            var keys = labels(in: frame()).filter(\.isButton).map(\.label).sorted()
            let refresh = keys.firstIndex(of: "Check again")
            if let refresh { keys.remove(at: refresh) }
            defer { if (target["steps"] as? [[String: Any]] ?? []).contains(where: { $0["stub"] != nil }) { reseed() } }   // what it changed goes back
            let front = frontmost(), log = provenLog(since: seq)
            let steps = target["steps"] as? [[String: Any]] ?? []
            // What the home got comes first, whatever kept the case from its verdict (2026-12-23: a disarm was only "NOT MADE").
            let first = Self.wrongCommand(expect: expect, steps: steps, tiles: tileOpenings?.sent, log: log) ?? Self.choiceSent(steps, services: log.services)
            let why = lastAmbiguity ?? lastReadFault ?? (refresh == nil ? "the card's ↻ isn't drawn" : nil) ?? (cardShowing() ? nil : "not on the Home Screen")
                ?? Self.logFault(log) ?? (target["kind"] as? String == "key" ? nil : "not a single key")
            let words = lastAmbiguity ?? "target not found on the card; it draws \(labels(in: frame()).map { ($0.isButton ? "[b] " : "") + $0.label })"
            let fault = Self.led(by: first, why)
            return record(gid: gid, row: row, target: describe(target), pass: false, detail: Self.led(by: first, words) ?? words,
                          facts: facts(tapped: waitingTapMade, front: front, screen: nil, log: log, keys: keys, fault: fault))
        }
        if (expect["outcome"] as? String ?? "").hasPrefix("app") {
            judgeApp(gid: gid, row: row, target: describe(target), expect: expect, seq: markSeq ?? seq)
        } else {
            var judged = expect
            if textTapped { judged["coveredPoint"] = true }
            judge(gid: gid, row: row, target: describe(target), expect: judged, seq: markSeq ?? seq, before: markHash ?? before,
                  frame: frame)
        }
        restore(gid: gid, frame: frame, base: base, reseed: reseed)
        let steps = target["steps"] as? [[String: Any]] ?? []
        if steps.contains(where: { $0["stub"] != nil }) { reseed() }
    }

    private func perform(_ target: [String: Any], frame: CGRect) -> Bool {
        homeSeenAt = Date()
        tapEpoch += 1   // any action (an element tap, a link, a stub change): no cached read after it
        defer { tapEpoch += 1 }
        switch target["kind"] as? String {
        case "key":
            let label = target["label"] as? String ?? ""
            guard let el = button(label, in: frame, nth: target["nth"] as? Int) else { return false }
            return el.tap()
        case "point":
            let x = target["x"] as? Double ?? 0.5, y = target["y"] as? Double ?? 0.5
            tap(CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)); return true
        case "longpress":   // the closed Island's only (runCompact)
            coordinate(CGPoint(x: frame.midX, y: frame.midY)).press(forDuration: 1.2); return true
        case "flow":
            var flowTaps: [String] = [], tappedAt = Date()
            var askedAt = Date()   // before the last tap was made: a slow return never puts what it did before it
            for step in target["steps"] as? [[String: Any]] ?? [] {
                if let label = step["tap"] as? String {
                    // A key tapped again (the step's answer): only once the step is drawn, so the stage's own key
                    // is never taken for the step's.
                    let again = flowTaps.contains(label) && step["again"] as? Bool == true
                    if again {
                        // A card that asks nothing: the same key a second time, and no question may be open.
                        if let why = Self.againFault(label, questions: questionKeys(in: frame)) { lastAmbiguity = why; return false }
                    } else if flowTaps.contains(label), !Self.stepButtonWords.contains(label), !waitStepOpen(in: frame) {
                        lastAmbiguity = "the step wasn't drawn (no live Not yet / Cancel) before '\(label)' again"; return false
                    }
                    // By live query, not a whole-card read (~5 s): a flow's timing is the case's (CPW-11-EARLY's
                    // second tap must land inside the step's first second; rerun 3 sent it ~5 s late).
                    guard let el = waitLiveButton(label, in: frame, timeout: 8) else { return false }
                    // `within`: what the tap is about lasts only so long after the one before (a pending light, 10 s). Later
                    // it would be another tap: not made, and said as what it is.
                    if let limit = step["within"] as? Double, Date().timeIntervalSince(tappedAt) > limit {
                        lastAmbiguity = String(format: "TIMING: '%@' was ready %.1f s after the tap before it, its limit is %.0f s: not tapped", label, Date().timeIntervalSince(tappedAt), limit)
                        return false
                    }
                    if again { keepBeforeAgain(label, words: step["drawn"] as? [String] ?? [], in: frame) }
                    let tapping = Date()
                    guard el.tap() else { return false }
                    flowTaps.append(label); tappedAt = Date(); askedAt = tapping
                    touches.append(Self.span(tapping, tappedAt))
                } else if let label = step["tapTwice"] as? String {
                    // A person's double tap: the same point again `apart` s after the first tap, whatever is drawn there by then.
                    let nth = step["nth"] as? Int
                    guard let el = nth.map({ button(label, in: frame, nth: $0) }) ?? waitLiveButton(label, in: frame, timeout: 8) else { return false }
                    // `slots`: the two points are where these keys stood at the case's start ([key, share of its width] for each tap), for a
                    // key that is wider than the one to come, or stands elsewhere. The first point must be on `label`.
                    var at = CGPoint(x: el.frame.midX, y: el.frame.midY), then = at
                    if let slots = step["slots"] as? [[Any]] {
                        let points = slots.compactMap { slotPoint($0) }
                        guard points.count == 2, slots.count == 2, el.frame.contains(points[0]) else {
                            lastAmbiguity = "NOT TAPPED: the places \(slots) aren't known, or the first isn't on '\(label)'"; return false
                        }
                        (at, then) = (points[0], points[1])
                    }
                    let asked = Date()
                    if step["slots"] == nil { guard el.tap() else { return false } } else { tap(at) }
                    let one = Date()
                    let apart = step["apart"] as? Double ?? 0.4
                    if let key = step["seen"] as? String { seenNote = pause(apart, orUntil: key, since: one, in: frame) } else { Thread.sleep(forTimeInterval: apart) }
                    let second = Date()
                    tap(then)
                    let gap = Date().timeIntervalSince(one)
                    touches += [Self.span(asked, one), Self.span(second, Date())]
                    flowTaps.append(label); tappedAt = one; askedAt = asked
                    NSLog("TAPMATRIX double tap on '%@': %.2f s apart, the first tap made in %.2f s", label, gap, one.timeIntervalSince(asked))
                    doubleTapGap = gap
                    guard Self.isDoubleTap(gap) else {
                        // Nothing is judged, but a wrong command stays red: both logs are read only after the time a verdict waits for a late one.
                        Thread.sleep(forTimeInterval: Self.sendWait + 2.5)
                        let began = appSaid(category: "StepTiming", words: "STEP intent.start", since: asked.timeIntervalSince1970)
                        lastAmbiguity = Self.apartWords(gap, appLog: began)
                        return false
                    }
                } else if step["restCard"] as? Bool == true {
                    if let why = restCard(frame) { lastAmbiguity = why; return false }
                } else if let entity = step["standIn"] as? String {
                    // Before the first tap of a case whose tap could switch the house: its home is the stub on this Mac, and Hearth reads it there.
                    let entries = stubGet("/_stub/log?since=0")?["entries"] as? [[String: Any]] ?? []
                    if let why = Self.standInFault(config.stub, read: Self.readSince(launchedAt, entity, entries)) { lastAmbiguity = why; return false }
                } else if step["landed"] as? Bool == true {
                    if let landingFault { lastAmbiguity = landingFault; return false }
                } else if let slot = step["tapWhenRead"] as? [Any] {
                    // A key that comes by itself: tapped blind at its place, `delay` after Hearth has read `entity` again. No look at the
                    // card is quick enough for its first second. Where the tap fell is then judged by Hearth's own marks (`newKey`).
                    guard let entity = step["entity"] as? String, let at = slotPoint(slot) else { lastAmbiguity = "NOT TAPPED: no place for \(slot)"; return false }
                    // `sinceTap`: the tap before asked for that read, which can be over before its touch returns: looked for from that touch on.
                    let readIn = step["readIn"] as? Double ?? 12   // 12 s for every case but the siren's, whose redraw comes only once its Arm is given up
                    let begun = Date(), until = begun.addingTimeInterval(readIn), own = step["sinceTap"] as? Bool == true, delay = step["delay"] as? Double ?? 0.4
                    let exact = own || step["fromRead"] as? Bool == true   // counted from the read itself, and not made too late
                    guard let from = Self.readsFrom(sinceTap: own, touches: touches, now: begun.timeIntervalSince1970) else { lastAmbiguity = "NOT TAPPED: no tap before that asks for the read"; return false }
                    var entries: [[String: Any]] = []
                    while true {
                        entries = stubGet("/_stub/log?since=\(caseSeq)")?["entries"] as? [[String: Any]] ?? []
                        if Self.readSince(from, entity, entries) { break }
                        guard Date() < until else { lastAmbiguity = Self.unread(entity, in: readIn); return false }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    let read = Self.firstRead(from, entity, entries)
                    Thread.sleep(forTimeInterval: exact ? Self.blindWait(read: read, delay: delay, now: Date().timeIntervalSince1970) : delay)
                    if exact, let why = Self.tooLate(read: read, now: Date().timeIntervalSince1970) { lastAmbiguity = why; return false }
                    blindAt = at
                    let asked = Date()
                    tap(at)
                    tappedAt = Date(); askedAt = asked; newKeyFrom = from; blindRead = (entity, read)
                    touches.append(Self.span(asked, tappedAt))
                    if step["picture"] as? Bool == true { keepImage(XCUIScreen.main.screenshot().image.cgImage, "after-the-tap-\(currentCase ?? "case")") }
                } else if let alarm = step["armRuns"] as? String {
                    // Hearth's own Arm is out, by the stub's log and never by the card, which may show nothing of it (QA-462). What the card
                    // draws is kept, just before the house changes, and said in the result.
                    guard let tap = touches.last else { lastAmbiguity = "NOT TAPPED: no tap that could have sent the Arm"; return false }
                    let until = Date().addingTimeInterval(8)
                    var fault: String?
                    while true {
                        let log = stubLog(since: caseSeq)
                        fault = log.readable ? Self.armFault(log.entries, alarm: alarm, tapped: tap.lowerBound, changed: false) : "NOT PROVEN: the stub's log can't be read"
                        guard let said = fault, !said.hasPrefix("WRONG"), Date() < until else { break }
                        Thread.sleep(forTimeInterval: 0.2)
                    }
                    if let fault { lastAmbiguity = fault; return false }
                    let picture = XCUIScreen.main.screenshot().image.cgImage, drawn = labelDump(frame)
                    keepImage(picture, "before-armed-home-\(currentCase ?? "case")")
                    listSeen = Self.armShown(drawn)
                    NSLog("TAPMATRIX-LIST %@ before armed_home %@", currentCase ?? "-", "\(drawn)")
                    guard picture != nil, !drawn.isEmpty, drawn != ["(unread)"] else { lastAmbiguity = "NOT PROVEN: the card wasn't read before the alarm was armed"; return false }
                } else if let action = step["newKey"] as? String {
                    guard let want = (step["want"] as? String).flatMap(NewKeyWant.init), let from = step["after"] as? String, ["tap", "drawn"].contains(from),
                          let service = step["service"] as? String else { lastAmbiguity = "no such new key: \(step)"; return false }
                    let why = whyNewKeyFails(action, want, afterTap: from == "tap", service: service, arm: step["arm"] as? String,
                                             mark: step["said"] as? String ?? "STEP key.double-tap \(action)", entity: step["entity"] as? String)
                    // `list`: what the card draws now goes into the result, however the tap ended and before anybody looks for a name in it.
                    if step["list"] as? Bool == true {
                        let drawn = labelDump(frame)
                        listSeen += " list: \(drawn)"
                        NSLog("TAPMATRIX-LIST %@ %@", currentCase ?? "-", "\(drawn)")
                        if let lands = step["lands"] as? String {   // where the blind tap fell, said now, while the row is open; judged by the step `landed`
                            let place = Self.landing(blindAt, on: labels(in: frame).filter(\.isButton).map { ($0.label, $0.frame) }, meant: lands)
                            listSeen += place.note; landingFault = place.fault
                        }
                        if why == nil, drawn.isEmpty || drawn == ["(unread)"] { lastAmbiguity = "the card's list wasn't read, so nothing backs its names"; return false }
                    }
                    if let why { lastAmbiguity = why; return false }
                } else if let words = step["appSaid"] as? [String], words.count == 2 {
                    // Hearth's own log says what the last tap did ([category, words]), once: the tap reached it.
                    // `times`: 2 for a double tap, where each tap says so.
                    let times = step["times"] as? Int ?? 1
                    let since = askedAt.timeIntervalSince1970, until = Date().addingTimeInterval(20)
                    var said: Int?, at: [Double]?
                    repeat {
                        at = appSaid(category: words[0], words: words[1], since: since); said = at?.count
                        if said ?? 0 < times { Thread.sleep(forTimeInterval: 1) }
                    } while said ?? 0 < times && Date() < until
                    guard said == times else {
                        if let only = step["missed"] as? [String], let why = secondTapMissed(only, said: said, times: times, since: since) {
                            lastAmbiguity = why + (seenNote ?? "") + " The card draws \(labelDump(frame))"; return false
                        }
                        lastAmbiguity = "LANDING NOT SEEN: Hearth logged '\(words[1])' \(said.map { "\($0) times" } ?? "(its log can't be read)") after the tap, not \(times == 1 ? "once" : "\(times) times")" + (doubleTapGap.map { String(format: "; the two taps were %.2f s apart", $0) } ?? "")
                        return false
                    }
                    if let from = step["gapFrom"] as? String { doubleTapMarks = Self.markGap(written: appSaid(category: words[0], words: from, since: since), starts: at) }
                } else if let label = step["tapPending"] as? String {
                    // A tile that waits is no key: its place is tapped as soon as it says so, `within` its wait after the tap before.
                    let limit = step["within"] as? Double ?? 9, until = tappedAt.addingTimeInterval(limit)
                    var tile = liveText(label, in: frame)
                    while tile == nil, Date() < until { Thread.sleep(forTimeInterval: 0.2); tile = liveText(label, in: frame) }
                    guard let tile else { lastAmbiguity = "TIMING: no waiting '\(label)' within \(limit) s of the tap before: not tapped"; return false }
                    // It sends nothing, so only the catcher's count shows that it landed; read before the tap, and the limit after that read.
                    guard let was = Self.countBefore(blankTaps()) else { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                    waitingBlankTaps = was; waitingTaps = 1
                    guard Date() < until else { lastAmbiguity = "TIMING: the catcher's count was read too late for '\(label)' (limit \(limit) s): not tapped"; return false }
                    guard tile.tap() else { return false }
                } else if let wait = step["wait"] as? Double {
                    Thread.sleep(forTimeInterval: wait)
                } else if let whole = step["waitSinceTap"] as? Double {
                    Thread.sleep(forTimeInterval: max(0, whole - Date().timeIntervalSince(tappedAt)))
                } else if let run = step["goodnight"] as? [String: Any] {
                    tappedAt = Date()
                    guard startGoodnight(run) else { return false }
                } else if let to = step["hearthTo"] as? String {
                    // Before a card's key: Hearth in the background, or not running.
                    if to == "background" { _ = launch(["-tapMatrixStub", config.stub.absoluteString], appearance: .dark, demoHouse: false); Thread.sleep(forTimeInterval: 1.5) }
                    else { hearth.terminate() }
                    home()
                    if let why = Self.placeFault(to, hearth.state) { lastAmbiguity = "SETUP: \(why)"; return false }
                } else if let refused = step["goodnightRefused"] as? [String] {
                    guard goodnightRefused(refused) else { return false }
                } else if let title = step["notice"] as? String {
                    guard tapNotice(title, step, since: tappedAt, in: frame) else { return false }
                } else if let title = step["alertSaid"] as? String {
                    // Hearth's own notification, read from its banner, not tapped. Written down whether it came: iOS shows none without
                    // permission. `never`: a title that must not come instead.
                    let limit = step["lookFor"] as? Double ?? 60, never = step["never"] as? String ?? ""
                    let banner = { (words: String) in self.springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }
                    alertNote = " ALERT NOT READ: no banner '\(title)' in \(Int(limit)) s"
                    while Date().timeIntervalSince(tappedAt) < limit {
                        if !never.isEmpty, banner(never).exists { lastAmbiguity = "WRONG ALERT: '\(never)'"; return false }
                        if banner(title).exists {
                            alertNote = String(format: " alert '%@' seen %.0f s after the tap", title, Date().timeIntervalSince(tappedAt))
                            Render.shot("tapmatrix__alert__\(Self.slug(title))", group: "tap-matrix", reached: title, shows: alertNote ?? "", source: "SpringBoard")
                            break
                        }
                        Thread.sleep(forTimeInterval: 0.5)
                    }
                } else if let service = step["readAfter"] as? String {
                    // The widget has read Home Assistant again since its late answer (`serviceLate`): the drawing on its way is the
                    // first one that knows of the end. Not read in 12 s: the case fails, untapped.
                    let until = Date().addingTimeInterval(12)
                    while !Self.readAfter(service, entries: stubGet("/_stub/log?since=\(caseSeq)")?["entries"] as? [[String: Any]] ?? []) {
                        guard Date() < until else { lastAmbiguity = "TIMING: the widget didn't read again after \(service) was answered: not tapped"; return false }
                        Thread.sleep(forTimeInterval: 0.2)
                    }
                } else if let what = step["alarmRecord"] as? String {
                    // 101's record of an unanswered Disarm (QA-500): put into Hearth's store, or still there with a good reading since. "clear": the command the case before left is taken away.
                    if what == "write" { wroteRecord = true }
                    let answer = stubAnswer("/_stub/alarm-record", ["do": what])
                    guard answer?["ok"] as? Bool == true else { lastAmbiguity = "NOT PROVEN: \(answer?["error"] as? String ?? "the stub didn't answer about the record")"; return false }
                } else if let entity = step["unreadBefore"] as? String {
                    let log = stubLog(since: caseSeq)
                    if let why = log.readable ? Self.readBeforeTap(log.entries, entity, tapped: touches.last?.lowerBound) : "NOT PROVEN: the stub's log can't be read" { lastAmbiguity = why; return false }
                } else if let word = step["waitDrawn"] as? String {
                    // The card draws `word` (by live count, up to 12 s) before the flow goes on: a case that
                    // builds on an early tap stands on its "Tap again", never on timing (review of bf707634).
                    let until = Date().addingTimeInterval(12)
                    var drawn = false
                    repeat {
                        drawn = liveCount(word, button: false, in: frame) > 0 || liveCount(word, button: true, in: frame) > 0
                        if !drawn { Thread.sleep(forTimeInterval: 0.3) }
                    } while !drawn && Date() < until
                    guard drawn else { lastAmbiguity = "'\(word)' wasn't drawn in 12 s"; return false }
                    seenDrawnAt = Date().timeIntervalSince1970   // the end of the first look that showed it
                } else if let pattern = step["waitText"] as? String {
                    // As waitDrawn, for a text whose words name the command ("Couldn't leave · try again"): exactly one.
                    let until = Date().addingTimeInterval(12)
                    var hits: [String] = []
                    repeat {
                        hits = liveTextLabels(in: frame).filter { $0.range(of: pattern, options: .regularExpression) != nil }
                        if hits.count != 1 { Thread.sleep(forTimeInterval: 0.3) }
                    } while hits.count != 1 && Date() < until
                    guard hits.count == 1 else { lastAmbiguity = "\(hits.count) texts match /\(pattern)/ after 12 s: \(hits)"; return false }
                } else if let want = step["waitLabels"] as? [String] {
                    // What the card says as a whole, in one picture of its tree: an element that isn't a text counts too (the Alarm rail's line
                    // and its door rows are said so, 2026-12-21's trees).
                    let until = Date().addingTimeInterval(12), rows = step["rows"] as? [String] ?? []
                    var why: String?
                    repeat {
                        why = Self.labelFault(liveLabels(in: frame), rows: rows, line: want, never: step["never"] as? String)
                        if why?.hasPrefix("WRONG") == true { break }   // the app's fault, seen once: what the card says later doesn't undo it
                        if why != nil { Thread.sleep(forTimeInterval: 0.3) }
                    } while why != nil && Date() < until
                    if let why { lastAmbiguity = why; return false }
                } else if let words = step["stepOpen"] as? [String] {
                    // What follows is judged on the open step, not on the card before it: every word of it drawn, then
                    // the card shown afresh (a quick page away and back: a full re-host would outlast the step).
                    let until = Date().addingTimeInterval(8)
                    while liveDrawn(words, baseKeys: caseBaseKeys, in: frame) != Set(words) {
                        guard Date() < until else { lastAmbiguity = "the step \(words) wasn't drawn in 8 s"; return false }
                        Thread.sleep(forTimeInterval: 0.2)
                    }
                    let opened = Date(), before = openCounts(words, in: frame)
                    springboard.swipeLeft(); springboard.swipeRight(); tapEpoch += 1
                    guard scopeFor(frame) != nil else { lastAmbiguity = "the card isn't back at its place after the swipe"; return false }
                    openStep = OpenStep(words: words, opened: opened, before: before)
                    markSeq = mark(since: caseSeq, step: step)
                } else if let slot = step["tapWhere"] as? String {
                    // Where the base drew this key: the step draws its answer there. Tapped without waiting to
                    // see it (an early tap must land inside the step's first second, and the tree shows the
                    // step only ~2 s after the tap); the case's verdict still needs the step's own words.
                    guard let at = caseBaseItems.first(where: { $0.isButton && $0.label == slot })?.frame else { return false }
                    tap(CGPoint(x: at.midX, y: at.midY)); blindTap = slot
                } else if let pattern = step["tapText"] as? String {
                    // A working line ("Accepting…") lasts only while its command runs: by live query too.
                    // Matched here, not by the query (XCUITest's MATCHES took "Harbor Garage" for /…$/, rerun C):
                    // the card's texts that match, then that one label by an exact live query.
                    // Whether a text takes a tap is never asked, so its point counts as covered and is judged as one
                    // (discovery's rule): only as "nothing happens", with the whole card's picture unchanged.
                    let atRest = catcher != nil && step["atRest"] as? Bool == true
                    if atRest, !quietLog() { lastAmbiguity = "NOT TAPPED: the card's own reads didn't end in 45 s"; return false }
                    let texts = scope == nil ? labels(in: frame).filter { !$0.isButton }.map(\.label) : liveTextLabels(in: frame)
                    let found = texts.filter { $0.range(of: pattern, options: .regularExpression) != nil }
                    if Set(found).count > 1 { lastAmbiguity = "AMBIGUOUS: texts \(found) match /\(pattern)/ in one card"; return false }
                    guard let label = found.first, let el = liveText(label, in: frame) else { return false }
                    textTapped = true; workingText = moving == nil ? nil : label
                    pictureBefore = cardPicture(frame)
                    if keysBefore != nil {   // a no-op: its landing is counted, and at rest nothing may be read after it
                        flowBlankTaps = blankTaps()
                        if flowBlankTaps == -1 { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                        if atRest { flowReadsFrom = quietAt }
                    }
                    if let above = step["above"] as? [String: Any] {   // the text reaches down to a key: `pt` above that key
                        guard let name = above["key"] as? String, let pt = above["pt"] as? Double, let key = waitLiveButton(name, in: frame, timeout: 4) else { return false }
                        tap(CGPoint(x: key.frame.midX, y: key.frame.minY - pt))
                    } else if let name = step["nearestTo"] as? String {   // the text's own point nearest that key
                        guard let key = waitLiveButton(name, in: frame, timeout: 4) else { return false }
                        let text = el.frame
                        let at = NearPoints.nearest(in: text, to: key.frame)
                        NSLog("TAPMATRIX-SPOT %@", "\(at) of '\(label)' \(text), nearest to '\(name)' \(key.frame) in \(frame)")
                        tap(at)
                    } else if let left = step["leftOf"] as? Double {   // the ring drawn before a working word: no label of its own
                        let text = el.frame
                        NSLog("TAPMATRIX-SPOT %@", "\(left) pt left of '\(label)' \(text) in \(frame)")
                        tap(CGPoint(x: text.minX - left, y: text.midY))
                    } else {
                        guard el.tap() else { return false }
                    }
                    readOpenStep(frame)
                } else if let pair = step["tapTextNear"] as? [String] {
                    // A label drawn beside a live key (W-NEAR-WORKING), at its point closest to that key.
                    let items = labels(in: frame), pattern = pair.first ?? "$^", key = pair.last ?? "$^"
                    let hits = items.filter { !$0.isButton && $0.label.range(of: pattern, options: .regularExpression) != nil }
                    let keys = items.filter { $0.isButton && $0.label.range(of: key, options: .regularExpression) != nil }
                    guard hits.count == 1, keys.count == 1 else {
                        lastAmbiguity = "\(hits.count) texts match /\(pattern)/ and \(keys.count) keys /\(key)/ on the card"; return false
                    }
                    flowBlankTaps = blankTaps()
                    if flowBlankTaps == -1 { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                    let at = NearPoints.nearest(in: hits[0].frame, to: keys[0].frame), sent = stubLog(since: caseSeq).lastCommandTime
                    tap(at)
                    // Whether the text still waited: a key that keeps its own word says yes, a running one ("…") says the card had been redrawn.
                    NSLog("TAPMATRIX-SPOT %@", "\(at) of '\(hits[0].label)' \(hits[0].frame), nearest to '\(keys[0].label)' \(keys[0].frame), "
                          + (sent.map { String(format: "%.2f s after the command", lastTap.timeIntervalSince1970 - $0) } ?? "no command in the log yet"))
                } else if let spot = step["tapSpot"] as? [String: Any] {
                    // A point on what moves or waits near a key (ChargePoint): given from the card's corner, over a key, or on the countdown's last digit.
                    let items = labels(in: frame), at: CGPoint
                    if let p = spot["card"] as? [Double], p.count == 2 {
                        at = CGPoint(x: frame.minX + p[0], y: frame.minY + p[1])
                        if spot["clock"] as? Bool == true {   // the point is only worth a tap on the running countdown itself
                            let clocks = items.filter { !$0.isButton && Self.isCountdown($0.label) }
                            guard clocks.count == 1, clocks[0].frame.contains(at) else {
                                lastAmbiguity = "NOT TAPPED: \(at) isn't on the one countdown: \(clocks.map { "'\($0.label)' \($0.frame)" })"; return false
                            }
                        }
                    }
                    else if let over = spot["over"] as? String, let up = spot["up"] as? Double, let along = spot["along"] as? Double {
                        let keys = items.filter { $0.isButton && $0.label == over }
                        guard keys.count == 1 else { lastAmbiguity = "\(keys.count) keys '\(over)' are drawn"; return false }
                        at = CGPoint(x: keys[0].frame.minX + keys[0].frame.width * along, y: keys[0].frame.minY - up)
                    } else if spot["digit"] as? Bool == true {
                        let clocks = items.filter { !$0.isButton && Self.isCountdown($0.label) }
                        guard clocks.count == 1 else { lastAmbiguity = "\(clocks.count) countdowns are drawn"; return false }
                        at = CGPoint(x: clocks[0].frame.minX + 71, y: clocks[0].frame.maxY - 1)   // "28:07" in 30 pt is 80 wide; its own frame can be wider
                    } else { lastAmbiguity = "no such spot: \(spot)"; return false }
                    if let key = items.first(where: { $0.isButton && $0.frame.contains(at) }) { lastAmbiguity = "the spot \(at) lies on the key '\(key.label)'"; return false }
                    if catcher != nil {   // the widget's catcher has a count (the verdict wants exactly one more); the island's and the Lock Screen's have none
                        guard let was = blankTaps(), was >= 0 else { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                        flowBlankTaps = was
                    }
                    // The screen just before the tap, the point marked: nothing else shows that it is on the bar (3 pt high, no element) or the digit.
                    guard let shown = Self.marked(XCUIScreen.main.screenshot().image, at: at) else { lastAmbiguity = "NOT TAPPED: no picture of the spot"; return false }
                    guard let id = currentCase else { lastAmbiguity = "NOT TAPPED: a spot outside a case"; return false }
                    // An earlier run on this Simulator may have left one: this tap's gets the next free name, and none is ever written over.
                    let name = (1...).lazy.map { Self.spotName(id, $0) }.first { !FileManager.default.fileExists(atPath: Render.outputDir.appendingPathComponent($0).path) } ?? ""
                    do { try shown.write(to: Render.outputDir.appendingPathComponent(name), options: .withoutOverwriting) } catch { lastAmbiguity = "NOT TAPPED: the spot's picture wasn't saved: \(error)"; return false }
                    NSLog("TAPMATRIX-SPOT %@", "\(at) of \(frame), \(spot), picture \(name)")
                    tap(at)
                } else if let wait = step["tapWaiting"] as? [String: Any] {
                    // An element's middle, then a point `inside` its `side` while its command waits: it may be no key by then,
                    // and no read of the card fits in that, so both points come from the read before.
                    let items = labels(in: frame), pattern = wait["match"] as? String ?? "$^", hits = items.filter { $0.isButton && $0.label.range(of: pattern, options: .regularExpression) != nil }
                    guard hits.count == 1 else { lastAmbiguity = "\(hits.count) keys match /\(pattern)/ on the card"; return false }
                    let key = hits[0].frame, middle = CGPoint(x: key.midX, y: key.midY)
                    let nearest = (wait["toward"] as? String).map { t in items.filter { $0.isButton && $0.label.range(of: t, options: .regularExpression) != nil } }
                    if let nearest, nearest.count != 1 { lastAmbiguity = "\(nearest.count) keys to tap towards on the card"; return false }
                    // `text`: the second point is the middle of that text's lower edge instead.
                    let named = wait["text"] as? String, texts = named.map { t in items.filter { !$0.isButton && $0.label.range(of: t, options: .regularExpression) != nil } }
                    if let named, texts?.count != 1 { lastAmbiguity = "\(texts?.count ?? 0) texts match /\(named)/ on the card"; return false }
                    // `lands`: at most 4 s after the command the bar may not be drawn yet, though a tap there armed the home (2026-12-23). What
                    // that tap needs instead: the row's own words had begun to change, and it landed at that second, both measured here.
                    let lands = wait["lands"] as? Double, base = lands == nil ? nil : kept("base"), still = Self.rowWords(in: base?.cgImage, scale: base?.scale ?? 1, key: key)
                    if lands != nil, still == nil { lastAmbiguity = "NOT TAPPED: the row's picture at its base wasn't taken"; return false }
                    tap(middle)
                    let next = Date().addingTimeInterval(wait["after"] as? Double ?? 1.5)
                    if wait["caught"] as? Bool == true {
                        guard let was = Self.countBefore(blankTaps()) else { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                        waitingBlankTaps = was
                    }
                    // What moved leaked at a moment, not at random (3 to 4 and 11 to 12 s after the command, 2026-12-23), so its first tap
                    // comes exactly at `after`: the picture before it is taken in the second before.
                    let early = lands != nil ? 0.9 : wait["shows"] != nil ? 1.0 : 0   // the picture for `lands` is at most 1 s old at the tap
                    Thread.sleep(until: next.addingTimeInterval(-early))
                    let side = (wait["side"] as? String).flatMap(NearPoints.Side.init(rawValue:))
                    if let lands, let still {
                        let point: CGPoint
                        if let text = texts?.first { point = CGPoint(x: text.frame.midX, y: text.frame.maxY - NearPoints.inset) }
                        else {
                            let below = items.filter { $0.isButton && $0.label.range(of: wait["over"] as? String ?? "$^", options: .regularExpression) != nil }
                            guard below.count == 1, let up = wait["up"] as? Double, let across = wait["across"] as? [Double], across.count == 1 else { lastAmbiguity = "no single point to tap is described"; return false }
                            point = CGPoint(x: below[0].frame.minX + across[0], y: below[0].frame.minY - up)
                        }
                        let seen = Date().timeIntervalSince1970, now = kept("first"), changed = Self.rowChange(still, Self.rowWords(in: now?.cgImage, scale: now?.scale ?? 1, key: key))
                        Thread.sleep(until: next)
                        tap(point); waitingTapMade = true
                        waitingTaps = 1
                        let tapped = lastTap.timeIntervalSince1970
                        Thread.sleep(forTimeInterval: 0.35)
                        _ = kept("last")
                        let command = Self.garageCommand(stubLog(since: caseSeq), before: tapped)
                        let bar = now?.cgImage.map { Self.barDrawn(in: $0, scale: now?.scale ?? 1, frame: frame, points: [150, 200].map { CGPoint(x: frame.minX + $0, y: frame.minY + 117.6) }) }
                        rowLanding = String(format: " the row had changed by %.1f, seen %.2f s before the tap; bar in the picture: %@; tapped at (%.1f, %.1f)", changed ?? -1, tapped - seen, bar == true ? "yes" : "no", point.x, point.y)
                            + (command.map { String(format: ", %.2f s after the command, planned %.1f", tapped - $0, lands) } ?? "")
                        if let why = Self.earlyFault(change: changed, seen: seen, command: command, tapped: tapped, planned: lands) {
                            lastAmbiguity = "\(why);\(rowLanding ?? "") the catcher's count \(waitingBlankTaps ?? -1) → \(blankTaps() ?? -1)"; return false
                        }
                        continue
                    }
                    if let along = wait["along"] as? String {
                        // A ticking line where it is drawn now (the rail's): along its lower edge every 6 pt.
                        let lines = labels(in: frame).filter { !$0.isButton && $0.label.range(of: along, options: .regularExpression) != nil }
                        guard lines.count == 1 else { lastAmbiguity = "NOT PROVEN: \(lines.count) lines match /\(along)/ while its command runs"; return false }
                        let points = stride(from: lines[0].frame.minX + 1, through: lines[0].frame.maxX - 1, by: wait["every"] as? Double ?? 6).map { CGPoint(x: $0, y: lines[0].frame.maxY - 0.7) }
                        for p in points { tap(p); waitingTapMade = true; Thread.sleep(forTimeInterval: 0.35) }
                        waitingTaps = points.count
                        guard underWay("line", in: frame, picture: "last") else { lastAmbiguity = "NOT PROVEN: the rail says no step after the taps"; return false }
                        continue
                    }
                    if let over = wait["over"] as? String, let up = wait["up"] as? Double, let across = wait["across"] as? [Double] {
                        // Points `up` over another key (the garage row's bottom edge), each `across` from that key's left.
                        let below = items.filter { $0.isButton && $0.label.range(of: over, options: .regularExpression) != nil }
                        guard below.count == 1 else { lastAmbiguity = "\(below.count) keys match /\(over)/ on the card"; return false }
                        let points = across.map { CGPoint(x: below[0].frame.minX + $0, y: below[0].frame.minY - up) }, shows = wait["shows"] as? String ?? "?"
                        // The row must say that its command runs before the first tap and after the last, or the taps prove nothing.
                        guard underWay(shows, in: frame, picture: "first") else { lastAmbiguity = "NOT PROVEN: the row doesn't say its command runs (\(shows)) before the taps"; return false }
                        Thread.sleep(until: next)
                        for p in points { tap(p); waitingTapMade = true; Thread.sleep(forTimeInterval: 0.35) }
                        waitingTaps = points.count
                        guard underWay(shows, in: frame, picture: "last") else { lastAmbiguity = "NOT PROVEN: the row doesn't say its command runs (\(shows)) after the taps"; return false }
                        continue
                    }
                    waitingTaps = 1
                    if let texts, let nearest { tap(NearPoints.nearest(in: texts[0].frame, to: nearest[0].frame)) }   // `toward`: that text's point nearest that key
                    else { tap(texts.map { CGPoint(x: $0[0].frame.midX, y: $0[0].frame.maxY - NearPoints.inset) } ?? side.flatMap { NearPoints.edges(key: key, sides: [$0], centre: false, inset: wait["inside"] as? Double ?? 1).first?.at } ?? middle) }
                    if wait["held"] as? Bool == true {   // asked after the tap: held still, and since before it, so held during it
                        let answer = stubGet("/_stub/held"), at = lastTap.timeIntervalSince1970
                        NSLog("TAPMATRIX-HELD %@", "tap at \(at), the stub's answer \(answer ?? [:])")
                        guard Self.heldDuring(answer, tap: at) else { lastAmbiguity = "NOT PROVEN: the reload didn't wait for its answer from before the tap on the stamp until after it"; return false }
                    }
                } else if let two = step["tapTwoTiles"] as? [String: Any] {
                    if let fault = tapTwoTiles(two, in: frame) { lastAmbiguity = fault; return false }
                } else if let tile = step["tapTile"] as? [String: Any] {
                    if let fault = tapTile(tile, in: frame) { lastAmbiguity = fault; return false }
                } else if let inside = step["tapInside"] as? [String: Any] {
                    // Just inside one side of a key: what lies beside it must not take that tap.
                    guard let label = inside["key"] as? String, let el = waitLiveButton(label, in: frame, timeout: 8) else { return false }
                    var area = el.frame
                    if catcher != "chargePoint" {   // a key that grows: just inside its planned area (ChargePoint's don't, and its step lasts 10 s)
                        let items = labels(in: frame), own = items.filter { $0.isButton && $0.label == label }
                        guard own.count == 1, let planned = Self.touchAreas(own, items: items, card: frame)?.first else {
                            lastAmbiguity = "\(own.count) keys '\(label)', or it isn't where it is planned"; return false
                        }
                        area = planned
                    }
                    if let shows = inside["beside"] as? String {   // the key beside a command under way: the row must say so now
                        guard underWay(shows, in: frame, picture: "key") else { lastAmbiguity = "NOT PROVEN: the row beside \(label) doesn't say its command runs (\(shows))"; return false }
                    }
                    let side = (inside["side"] as? String).flatMap(NearPoints.Side.init(rawValue:))
                    if let at = inside["at"] as? [Double], at.count == 2 {
                        tap(CGPoint(x: area.minX + area.width * at[0], y: area.minY + area.height * at[1])); continue
                    }
                    tap(side.map { NearPoints.edges(key: area, sides: [$0], centre: false, inset: NearPoints.inset)[0].at } ?? CGPoint(x: area.midX, y: area.midY))
                } else if let at = step["tapPoint"] as? [Double], at.count == 2 {
                    // A point of the open step that holds no text and no key (its orange bar, its blank): judged as a text is.
                    guard openStep != nil else { lastAmbiguity = "a point is tapped only on an open step"; return false }
                    let p = CGPoint(x: frame.minX + frame.width * at[0], y: frame.minY + frame.height * at[1])
                    if let hit = liveElement(at: p, in: frame) { lastAmbiguity = "the point is on \(hit), not beside everything"; return false }
                    textTapped = true; pictureBefore = cardPicture(frame)
                    flowBlankTaps = blankTaps()   // the catcher's count must go up by this one tap: a tap on a key, or on nothing, isn't counted
                    if flowBlankTaps == -1 { lastAmbiguity = "NOT TAPPED: the catcher's count can't be read"; return false }
                    tap(p)
                    readOpenStep(frame)
                } else if let pattern = step["tapKey"] as? String {
                    // A key whose label carries a live value ("Raise heat setpoint, now 72°"): by pattern, one match only.
                    let hits = labels(in: frame).filter { $0.isButton && $0.label.range(of: pattern, options: .regularExpression) != nil }
                    if hits.count > 1 { lastAmbiguity = "AMBIGUOUS: \(hits.count) keys match /\(pattern)/ in one card"; return false }
                    guard let hit = hits.first else { return false }
                    guard hit.hittable else { lastAmbiguity = "COVERED: /\(pattern)/ is under a higher layer"; return false }
                    guard Target(engine: self, card: frame, label: hit.label, isButton: true, frame: hit.frame).tap() else { return false }
                } else if let pattern = step["tapHeld"] as? String {
                    // The same key twice, the second time while its first command runs (QA-223): Hearth gives a command
                    // up after 10 s, and no read of the card fits in that, so the second tap goes to the first one's point.
                    guard let fault = tapHeld(pattern, service: step["service"] as? String ?? "", refusal: step["refusal"] as? String ?? "", in: frame) else { continue }
                    lastAmbiguity = fault
                    return false
                } else if step["mark"] as? Bool == true {
                    markSeq = mark(since: caseSeq, step: step); markHash = keysBefore != nil ? freshBodyHash(frame) : bodyHash(frame)   // a no-op's: fresh
                    if let all = currentStepWords { stepBefore = liveDrawn(all, baseKeys: caseBaseKeys, in: frame) }   // nil: unread
                    if keysBefore != nil { keysBefore = liveKeys(in: frame); sigBefore = cardSignature(frame) }   // a no-op judged from here
                    busyKeys = scopeFor(frame).map { $0.buttons.count }
                    proofBefore = proofWords.filter(appHasText)   // absent before the action: not drawn ANYWHERE (round-4)
                } else if let control = step["stub"] as? [String: Any] {
                    // The brain changes its answer mid-case (e.g. stops answering after a good read).
                    guard stubPost("/_stub/stage", control) else { return false }
                } else if let pair = step["tapNth"] as? [Any], let label = pair.first as? String, let nth = pair.last as? Int {
                    guard let el = button(label, in: frame, nth: nth), el.tap() else { return false }
                } else if let kind = step["confirmLink"] as? String {
                    // DL-CONFIRM: the legacy link, with the brain-mode origin the app's scope makes
                    // (CpBrainKeyOrigin: "hearth-brain-v1:" + sorted-keys JSON; no target for join).
                    let events = (stubGet("/_stub/log?since=0")?["entries"] as? [[String: Any]] ?? [])
                        .compactMap { $0["event"] as? [String: Any] }
                    guard let scope = events.last(where: { $0["kind"] as? String == "scope" })?["scope"] as? String else {
                        lastAmbiguity = "the app didn't report its scope"; return false
                    }
                    let origin = "hearth-brain-v1:{\"scope\":\"\(scope)\"}"
                    let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                    guard let encoded = origin.addingPercentEncoding(withAllowedCharacters: unreserved),
                          let u = URL(string: "hearth://chargepoint/\(kind)?origin=\(encoded)") else { return false }
                    XCUIDevice.shared.system.open(u); Thread.sleep(forTimeInterval: 3)
                } else if let url = step["url"] as? String, let u = URL(string: url) {
                    XCUIDevice.shared.system.open(u); Thread.sleep(forTimeInterval: 3)
                } else if let label = step["appTap"] as? String {
                    // The topmost layer first: a presented sheet's own controls, else the page's. More
                    // than one hittable match in that layer is ambiguous, never "the first".
                    // Nested sheets and alerts carry no screen id: the whole app, by hittability (what a
                    // presented layer covers isn't hittable). A row's merged label ("Title, subtitle")
                    // counts by its title.
                    let query = hearth.descendants(matching: .any).matching(
                        NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", "))
                    guard query.firstMatch.waitForExistence(timeout: 6) else { return false }
                    // `at`: a point of the element, for a row whose small key alone takes a touch and is no element of its own.
                    var at: CGVector?
                    if let point = step["at"] {
                        guard let xy = point as? [Double], xy.count == 2, xy.allSatisfy({ $0 > 0 && $0 < 1 }) else { lastAmbiguity = "no such point: \(point)"; return false }
                        at = CGVector(dx: xy[0], dy: xy[1])
                    }
                    guard tapAppKey(query, name: "'\(label)'", at: at) else { return false }
                } else if let label = step["appBeside"] as? String {
                    // A row's one switch or menu, found by the row's title: the title itself takes no touch.
                    let titles = hearth.staticTexts.matching(NSPredicate(format: "label == %@", label))
                    guard titles.firstMatch.waitForExistence(timeout: 6) else { return false }
                    guard tapAppKey(titles, name: "'\(label)'", then: { self.tapBeside($0, name: "'\(label)'") }) else { return false }
                } else if let label = step["settingTap"] as? String {
                    // A setting tapped on its switch, or on its row's words (`part`): read before and after, by what the switch draws.
                    guard let part = step["part"] as? String, ["switch", "words"].contains(part) else { lastAmbiguity = "no part of the row named"; return false }
                    guard settingRow(label, then: { self.tapSetting($0, on: part, name: "'\(label)'", movesIn: step["movesIn"] as? Double ?? 0, answer: step["calendar"] as? String, notifies: step["notifies"] as? String,
                                                                           asks: step["asks"] as? [String], to: step["to"] as? String) }) else { return false }
                } else if let label = step["settingRead"] as? String {
                    let kept = switchDrawn, now = settingRow(label, then: { self.readSetting($0, name: "'\(label)'") != nil })
                    guard now else { return false }
                    if let want = step["is"] as? String {   // one of several settings of a case: judged here, on its own
                        let drawn = switchDrawn.last == true ? "On" : "Off"
                        switchDrawn = kept
                        guard drawn == want else { lastAmbiguity = "NOT KEPT: '\(label)' shows \(drawn) on the page opened again, not \(want)"; return false }
                    }
                } else if let label = step["stripTap"] as? String {
                    guard tapStripTile(label) else { return false }
                } else if let label = step["alertTap"] as? String {
                    let alert = hearth.alerts.firstMatch.exists ? hearth.alerts.firstMatch
                        : hearth.sheets.firstMatch.exists ? hearth.sheets.firstMatch : springboard.alerts.firstMatch
                    let b = alert.buttons[label]
                    guard b.waitForExistence(timeout: 5) else { return false }
                    guard tapStill(b, name: "'\(label)'") else { return false }
                } else if let label = step["appSwitch"] as? String {
                    let sw = hearth.switches.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", "))
                    guard sw.firstMatch.waitForExistence(timeout: 6) else { return false }
                    guard tapAppKey(sw, name: "switch '\(label)'") else { return false }
                } else if let pair = step["type"] as? [String], pair.count == 2 {
                    let fields = hearth.textFields.matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", pair[0], pair[0]))
                    guard fields.firstMatch.waitForExistence(timeout: 6) else { return false }
                    if fields.count > 1 { lastAmbiguity = "AMBIGUOUS: \(fields.count) fields '\(pair[0])'"; return false }
                    let field = fields.firstMatch
                    guard tapAppKey(fields, name: "field '\(pair[0])'") else { return false }
                    field.typeText(pair[1])
                } else if step["pull"] as? Bool == true {
                    let start = hearth.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                    start.press(forDuration: 0.05, thenDragTo: hearth.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
                } else if let key = step["sheetDown"] as? String {
                    // A sheet swiped down by its title bar, found by its own `key` there (Cancel), as a finger would.
                    let bar = hearth.buttons.matching(NSPredicate(format: "label == %@", key))
                    guard bar.firstMatch.waitForExistence(timeout: 6), bar.count == 1, let at = liveRead(bar.firstMatch), at.1 else {
                        lastAmbiguity = "no sheet with one '\(key)' in front to swipe down"; return false
                    }
                    let screen = springboard.frame
                    coordinate(CGPoint(x: screen.midX, y: at.0.midY)).press(forDuration: 0.05, thenDragTo: coordinate(CGPoint(x: screen.midX, y: screen.maxY - 40)))
                } else if let payload = step["push"] as? [String: Any] {
                    // A notification, delivered by the stub (simctl push on the host), then its banner tapped.
                    guard stubPost("/_stub/push", payload) else { return false }
                    let title = ((payload["aps"] as? [String: Any])?["alert"] as? [String: Any])?["title"] as? String ?? ""
                    let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
                    guard banner.waitForExistence(timeout: 10) else { lastAmbiguity = "no banner '\(title)'"; return false }
                    guard tapStill(banner, name: "the banner '\(title)'") else { return false }
                } else if let id = step["appTapId"] as? String {
                    // Exactly one hittable match (review minor: never the first of several).
                    let query = hearth.descendants(matching: .any).matching(NSPredicate(format: "identifier CONTAINS[c] %@ OR label CONTAINS[c] %@", id, id))
                    guard query.firstMatch.waitForExistence(timeout: 6) else { return false }
                    guard tapAppKey(query, name: "'\(id)'") else { return false }
                }
            }
            return true
        case "none":
            return true
        case "url":
            guard let u = (target["url"] as? String).flatMap(URL.init(string:)) else { return false }
            XCUIDevice.shared.system.open(u); return true
        default:
            return false
        }
    }

    // MARK: - Goodnight's notices (N-GOODNIGHT)

    /// Hearth starts its own Goodnight (`-tapMatrixGoodnight`), then goes where the case wants it: `then` "front" (it stays), "background"
    /// (the Home Screen), or "ended" as soon as the home got `after`. Nothing here is judged; the notice's step checks where Hearth is.
    private func startGoodnight(_ run: [String: Any]) -> Bool {
        let from = caseSeq, then = run["then"] as? String ?? ""
        _ = launch(["-tapMatrixStub", config.stub.absoluteString, "-tapMatrixGoodnight"] + (run["args"] as? [String] ?? []), appearance: .dark, demoHouse: false)
        func wait(_ seconds: TimeInterval, _ done: (StubLog) -> Bool) -> Bool {
            let until = Date().addingTimeInterval(seconds)
            while !done(stubLog(since: from)) { guard Date() < until else { return false }; Thread.sleep(forTimeInterval: 0.1) }
            return true
        }
        guard wait(10, { Self.events("goodnight", in: $0.entries).contains { $0["run"] as? String == "started" } }) else {
            lastAmbiguity = "SETUP: Goodnight didn't start"; return false
        }
        switch then {
        case "front": return true
        case "background": Thread.sleep(forTimeInterval: 1.5); home(); return true
        case "ended":
            guard let service = run["after"] as? String, wait(20, { $0.services.contains(service) }) else {
                lastAmbiguity = "SETUP: the run never sent \(run["after"] ?? "?")"; return false
            }
            hearth.terminate(); home(); return true
        default: lastAmbiguity = "SETUP: where should Hearth be: '\(then)'"; return false
        }
    }

    /// Goodnight asked for with these launch arguments never starts and sends nothing: the seam runs it against the loopback stub only.
    private func goodnightRefused(_ args: [String]) -> Bool {
        let from = caseSeq
        _ = launch(args + ["-tapMatrixGoodnight"], appearance: .dark, demoHouse: false)
        Thread.sleep(forTimeInterval: 8)
        let log = provenLog(since: from)
        guard log.readable, log.unproven == nil else { lastAmbiguity = "LOG FAULT: \(log.unproven ?? "the stub's log couldn't be read")"; return false }
        guard Self.events("goodnight", in: log.entries).isEmpty, log.services.isEmpty else { lastAmbiguity = "NOT REFUSED: Goodnight ran with \(args)"; return false }
        return true
    }

    /// What the app itself noted of one kind, in order.
    static func events(_ kind: String, in entries: [[String: Any]]) -> [[String: Any]] {
        entries.compactMap { $0["event"] as? [String: Any] }.filter { $0["kind"] as? String == kind }
    }

    /// The notice's banner, waited for and tapped where its text is. Its words must be `title`, one of `never` fails the case. Just before
    /// the tap: Hearth is where the case says (`hearth`), the home heard no command for 10 s, and the judged part of the log starts.
    /// `refreshAt`: with no notice by then, the card's ↻ is tapped once: a widget's own read comes when iOS likes.
    private func tapNotice(_ title: String, _ step: [String: Any], since: Date, in frame: CGRect) -> Bool {
        let limit = step["lookFor"] as? Double ?? 60, never = step["never"] as? [String] ?? []
        var refreshAt = step["refreshAt"] as? Double
        func banner(_ words: String) -> XCUIElement {
            springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }
        let own = banner(title)
        while !own.exists {
            let waited = Date().timeIntervalSince(since)
            if let other = never.first(where: { banner($0).exists }) { lastAmbiguity = "WRONG NOTICE: '\(other)' after \(Int(waited)) s, not '\(title)'"; return false }
            guard waited < limit else { lastAmbiguity = "NOT TAPPED: no notice '\(title)' in \(Int(limit)) s"; return false }
            if let at = refreshAt, waited >= at {
                refreshAt = nil
                guard let refresh = button("Check again", in: frame), refresh.tap() else { lastAmbiguity = "SETUP: the card's ↻ couldn't be tapped"; return false }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let seen = Date().timeIntervalSince(since), words = own.label
        if let why = Self.placeFault(step["hearth"] as? String ?? "", hearth.state) { lastAmbiguity = "NOT TAPPED: \(why)"; return false }
        // A banner stays about 5 s: one look, and no other page of Hearth over it.
        if let page = step["page"] as? String, !(pageShows("widgetPage", page, wait: 0, whole: true)
            && hearth.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'screen.' AND identifier != 'screen.home'")).count == 1) {
            lastAmbiguity = "NOT TAPPED: Hearth doesn't draw its '\(page)' page under the notice"; return false
        }
        let last = provenLog(since: caseSeq), declared = step["sent"] as? [String] ?? []
        // A refusal puts its notice up at once: there the one command must be answered already. Everywhere else the home has been quiet.
        let early = (step["refused"] as? String).map { Self.refusedFault(last, service: $0) } ?? Self.restFault(last, now: Date().timeIntervalSince1970)
        if let early { lastAmbiguity = "NOT TAPPED: \(early)"; return false }
        markSeq = mark(since: caseSeq, step: step)
        setupFault = setupFault ?? Self.setupMissing(last, declared: declared)
        guard tapStill(own, name: "the notice '\(title)'") else { return false }
        noticeTitle = title; noticeTappedAt = Date()
        let runs = Self.events("goodnight", in: last.entries).compactMap { $0["run"] as? String }
        alertNote = String(format: " notice '%@' seen %.0f s after the start%@, Hearth %@", words, seen,
                           step["refreshAt"] != nil && refreshAt == nil ? " (after a tap on ↻)" : "", step["hearth"] as? String ?? "?")
            + (runs.isEmpty ? "" : ", its run: \(runs.joined(separator: ", "))")
        return true
    }

    /// The notice a case tapped, for its verdict.
    private var noticeTitle: String?, noticeTappedAt = Date.distantPast

    /// Whether Hearth's page `screen` draws `title`; `whole`: as all of a label.
    private func pageShows(_ screen: String, _ title: String, wait: TimeInterval, whole: Bool = false) -> Bool {
        let sheet = hearth.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "screen.\(screen)")).firstMatch
        let named = whole ? NSPredicate(format: "label == %@", title) : NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title)
        let own = sheet.descendants(matching: .any).matching(named).firstMatch
        return wait > 0 ? own.waitForExistence(timeout: wait) : own.exists
    }

    /// Why the home hasn't refused `service`, sent exactly once, or nil (pure, self-tested).
    static func refusedFault(_ log: StubLog, service: String) -> String? {
        guard log.readable, log.unproven == nil else { return "LOG FAULT: \(log.unproven ?? "the stub's log couldn't be read")" }
        guard log.services == [service], log.commands.isEmpty else { return "sent \(log.commands.map { $0.0 } + log.services), not one \(service)" }
        return log.entries.contains { $0["answered"] as? String == service && $0["code"] as? Int == 400 } ? nil : "\(service) isn't answered with 400 yet"
    }

    /// Hearth isn't where the case needs it just before the tap (pure, self-tested); nil: it is.
    static func placeFault(_ want: String, _ state: XCUIApplication.State) -> String? {
        let fine: Bool
        switch want {
        case "ended": fine = state == .notRunning
        case "background": fine = state == .runningBackground || state == .runningBackgroundSuspended
        case "front": fine = state == .runningForeground
        default: fine = false
        }
        return fine ? nil : "Hearth should be \(want), its state is \(state.rawValue)"
    }

    /// The home heard a command less than `rest` seconds ago, or the log can't say (pure, self-tested); nil: it was quiet.
    static func restFault(_ log: StubLog, now: Double, rest: Double = 10) -> String? {
        guard log.readable, log.unproven == nil else { return "LOG FAULT: \(log.unproven ?? "the stub's log couldn't be read")" }
        guard let last = (log.serviceTimes + [log.lastCommandTime].compactMap { $0 }).max(), now - last < rest else { return nil }
        return String(format: "a command reached the home only %.1f s ago", now - last)
    }

    /// After the tap: Hearth was told of exactly this notice, and read each of these again (pure, self-tested); nil: so it was.
    static func noticeFault(_ entries: [[String: Any]], id: String, reads: [String]) -> String? {
        let ids = events("notice", in: entries).map { $0["id"] as? String ?? "?" }
        guard ids == [id] else { return "NOTICE: Hearth was told of \(ids), not of \(id)" }
        // Hearth's own reads: the card on the Home Screen reads the same things by itself.
        let own = entries.filter { (($0["headers"] as? [String: Any])?["User-Agent"] as? String ?? "").hasPrefix("Hearth/") }
        let paths = Set(own.filter { $0["method"] as? String == "GET" }.compactMap { $0["path"] as? String })
        let missing = paths.contains("/api/states") ? [] : reads.filter { !paths.contains("/api/states/" + $0) }
        return missing.isEmpty ? nil : "NOT READ AGAIN after the tap: \(missing.joined(separator: ", "))"
    }

    /// Seconds a command is surely still running, counted from its send: Hearth waits 10 s for an answer (HaClient).
    static let heldFor = 9.0
    /// Seconds watched after the second tap: a second command that waited for the first one would have been sent by then.
    static let heldOver = 22.0
    /// The app's refusal follows the tap that caused it: XCUITest can come back from a tap just before the app logs it.
    static let refusedWithin = 2.0

    /// Whether the second tap can be judged (pure, self-tested); nil when it can. `tapping` is just before the tap and
    /// `tapped` when XCUITest came back from it: a key that was still live acts between the two, so only what the home
    /// saw before `tapping` can mean the first command was over. A second send while the first one ran is always judged,
    /// and fails. Too late is no verdict on the app: the key may rightly be a key again.
    static func heldFault(sends: [Double], others: [Double], tapping: Double, tapped: Double) -> String? {
        guard let sent = sends.min() else { return "NOT JUDGED: the first tap's command wasn't sent in 4 s" }
        let again = sends.filter { $0 != sent && $0 - sent < 10 }
        if sends.filter({ $0 == sent }).count > 1 || again.contains(where: { $0 < tapping }) { return nil }
        if let over = others.first(where: { $0 > sent && $0 < tapping }) {
            return String(format: "NOT JUDGED: the home was asked again %.1f s after the send, before the second tap; the command may have been over", over - sent)
        }
        if !again.isEmpty { return nil }
        return tapped - sent > heldFor ? String(format: "NOT JUDGED, too late: the second tap came %.1f s after the send, not within %.0f s", tapped - sent, heldFor) : nil
    }

    /// Whether the app itself turned the second tap down (pure, self-tested), by its own log since the case began: the
    /// refusal exactly once, after the second tap began and at most 2 s after it ended. No log, or a refusal logged when
    /// the first command may have been over, is no verdict on the app. The line says "refused, nothing sent", not why.
    static func refusal(_ lines: [(t: Double, text: String)]?, text: String, sent: Double, tapping: Double, tapped: Double) -> (fault: String?, refused: Bool) {
        guard let lines, !text.isEmpty else { return ("NOT JUDGED: the app's own log can't be read", false) }
        let at = lines.filter { $0.text == text }.map(\.t)
        guard at.count == 1, let t = at.first, t >= tapping, t <= tapped + refusedWithin else { return (nil, false) }
        return t - sent > heldFor ? (String(format: "NOT JUDGED: the app refused %.1f s after the send; the first command may have been over", t - sent), false) : (nil, true)
    }

    /// The second tap's verdict (pure, self-tested): exactly the one command declared, nothing else sent or opened, the
    /// card's own count unmoved (the key took the tap), and the app's refusal.
    static func secondTap(log: StubLog, expect: [String: Any], was: Int, taken: Int, refused: Bool) -> Bool {
        log.matches(expect) && log.opens.isEmpty && was >= 0 && taken == was && refused
    }

    /// What the app logged in the thermostat's action category since `since`; nil when it can't be read to its end.
    private func appLog(since: Double) -> [(t: Double, text: String)]? {
        guard let rows = stubGet("/_stub/app-log?category=ClimateAction&since=\(since)")?["lines"] as? [[String: Any]] else { return nil }
        let lines = rows.compactMap { r in (r["t"] as? Double).flatMap { t in (r["text"] as? String).map { (t: t, text: $0) } } }
        return lines.count == rows.count ? lines : nil
    }

    /// Taps the key, sees its command in the home's log, and taps the same point again; nil when both are made in time.
    /// The case's `expect` then asks for one command in all, and `secondTap` for the app's refusal and an unmoved count.
    private func tapHeld(_ pattern: String, service: String, refusal: String, in frame: CGRect) -> String? {
        let began = Date().timeIntervalSince1970
        let hits = labels(in: frame).filter { $0.isButton && $0.label.range(of: pattern, options: .regularExpression) != nil }
        guard hits.count == 1, let hit = hits.first, hit.hittable else { return "NOT TAPPED: \(hits.count) keys match /\(pattern)/, or it is covered" }
        let at = CGPoint(x: hit.frame.midX, y: hit.frame.midY)
        tap(at)
        func times(_ log: StubLog, sends: Bool) -> [Double] {
            log.entries.filter { (($0["path"] as? String)?.hasSuffix("/api/services/" + service) == true) == sends }.compactMap { $0["t"] as? Double }
        }
        func sends() -> [Double] { times(stubLog(since: caseSeq), sends: true) }
        let until = Date().addingTimeInterval(4)
        var sent = sends().first
        while sent == nil, Date() < until { Thread.sleep(forTimeInterval: 0.2); sent = sends().first }
        guard let sent else { return Self.heldFault(sends: [], others: [], tapping: 0, tapped: 0) }
        // 3 s after the send, still well inside the 10 s: iOS redraws no widget while its action runs, so the key looks live.
        Thread.sleep(forTimeInterval: max(0, sent + 3 - Date().timeIntervalSince1970))
        flowBlankTaps = blankTaps()   // just before the second tap: it must stay as it is
        guard let before = flowBlankTaps, before != -1 else { return "NOT TAPPED: the catcher's count can't be read" }
        let tapping = Date().timeIntervalSince1970
        tap(at)
        let tapped = Date().timeIntervalSince1970
        heldTimes = (sent, tapping, tapped, false)
        Thread.sleep(forTimeInterval: max(0, tapped + Self.heldOver - Date().timeIntervalSince1970))
        let log = stubLog(since: caseSeq)
        guard log.readable else { return "NOT JUDGED: the home's log can't be read" }
        let sent2 = times(log, sends: true)
        if let fault = Self.heldFault(sends: sent2, others: times(log, sends: false), tapping: tapping, tapped: tapped) { return fault }
        if sent2.count > 1 { return nil }   // two commands: a failure, whatever the app's log says
        let answer = Self.refusal(appLog(since: began), text: refusal, sent: sent, tapping: tapping, tapped: tapped)
        heldTimes = (sent, tapping, tapped, answer.refused)
        return answer.fault
    }

    // MARK: - Discovery: every drawn text and blank point, and every button no explicit case taps

    private func discover(rules: [[String: Any]], gid: String, frame: () -> CGRect, base: String,
                          skip: Set<String>, reseed: () -> Void) {
        currentCase = nil
        startSweep(gid: gid, rules: rules); defer { endSweep() }
        // The card at its base first (debug run 3: a step the last case opened was still up, so its
        // "Not yet" read as an unmapped control and the key's words as text).
        guard ensureBase(frame: frame, base: base, reseed: reseed) else {
            return record(gid: gid, row: "*", target: "discovery", pass: false, detail: "HARNESS FAULT: \(baseFault ?? "base not shown")")
        }
        let f = frame()
        let items = labels(in: f)
        // Review C2: discovery that reads nothing (or not the group's own labels) is a fault, never a pass.
        let expected = groups.first { $0["id"] as? String == gid }?["expectLabels"] as? [String] ?? []
        // Each expected key drawn by its exact label (case aside; review of bf707634: a prefix let "Join" stand
        // for "Join and start Auto"). The group's marker alone is matched as the widget was found, inside a
        // text (findWidget's CONTAINS: "Hallway" in the thermostat's room line).
        let marker = groups.first { $0["id"] as? String == gid }.flatMap { ($0["seed"] as? [String: Any])?["marker"] as? String }
        let missing = expected.filter { want in !items.contains { Self.expectedDrawn(want, label: $0.label, isMarker: want == marker) } }
        let identity = groups.first { $0["id"] as? String == gid }?["identity"] as? [String] ?? []
        if !items.isEmpty, let wrong = identity.lazy.compactMap({ Self.identityMissing($0, labels: items.map(\.label)) }).first {
            record(gid: gid, row: "*", target: "discovery", pass: false,
                   detail: "\(wrong); it draws \(items.map { ($0.isButton ? "[b] " : "") + $0.label })")
            return
        }
        if items.isEmpty || !missing.isEmpty {
            record(gid: gid, row: "*", target: "discovery", pass: false,
                   detail: items.isEmpty ? "labels(in:) read nothing on the card"
                       : "the card doesn't draw \(missing); it draws \(items.map { ($0.isButton ? "[b] " : "") + $0.label })")
            return
        }
        if let fault = lastReadFault {
            record(gid: gid, row: "*", target: "discovery", pass: false, detail: "card read (\(lastReadPath)): \(fault)")
            return
        }
        let path = lastReadPath, ms = readTimes.last ?? 0
        caseBaseKeys = items.filter(\.isButton).map(\.label)   // a discovered step or close is judged against these
        currentStepWords = nil
        let covered = items.filter { !$0.hittable }.map(\.label)
        record(gid: gid, row: "DISCOVERY", target: "labels", pass: true,
               detail: "\(items.count) labels via \(path) in \(ms) ms; buttons \(items.filter(\.isButton).count) "
                   + "(\(items.filter { $0.isButton && !$0.hittable }.count) not hittable); not hittable: \(covered)")
        for key in Self.gatedMissing(groups.first { $0["id"] as? String == gid }?["gated"] as? [[String: Any]] ?? [], items: items) {
            record(gid: gid, row: key["row"] as? String ?? "*", target: "\(key["texts"] == nil ? "button" : "text") \(key["label"] as? String ?? "?")", pass: false,
                   detail: "a gated key isn't drawn (\(key["ruling"] as? String ?? "")); it draws \(items.map { ($0.isButton ? "[b] " : "") + $0.label })")
        }
        // A key an explicit case names by its index (X-offer-no-deadline's second "Check again"): only that one is
        // answered there; its twin (the header's ↻) is discovered here, by its own index.
        let named = Self.namedTwins(groups.first { $0["id"] as? String == gid }?["cases"] as? [[String: Any]] ?? [])
        let railEdge = f.minX + f.width * 0.36
        var done = Set<String>()
        let buttonFrames = items.filter(\.isButton).map(\.frame)
        // Each drawn element once; a text drawn at two places (cpw:28's rail and body "Overdue", rerun 3)
        // is two targets, each named by its index in reading order and judged at its own place. Two
        // CONTROLS with one label stay ambiguous: no single key to judge.
        var targets: [(item: Item, nth: Int?, of: Int)] = []
        for item in items where !item.label.isEmpty {
            if item.isButton && skip.contains(item.label) && named[item.label] == nil { continue }
            // A text inside a button is the button's own label: tapping it taps the button.
            if !item.isButton, buttonFrames.contains(where: { $0.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) }) { continue }
            let key = "\(item.isButton ? "b" : "t"):\(item.label)"
            if done.contains(key) { continue }
            done.insert(key)
            let twins = items.filter { $0.label == item.label && $0.isButton == item.isButton }
                .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            if item.isButton, let answered = named[item.label] {
                targets += twins.enumerated().filter { !answered.contains($0.offset) }.map { ($0.element, $0.offset, twins.count) }
                continue
            }
            if twins.count > 1, item.isButton {
                record(gid: gid, row: "AMBIGUOUS", target: item.label, pass: false,
                       detail: "AMBIGUOUS: \(twins.count) buttons '\(item.label)' in one card: no single target to judge")
                continue
            }
            if twins.count > 1 { targets += twins.enumerated().map { ($0.element, $0.offset, twins.count) } }
            else { targets.append((item, nil, 1)) }
        }
        // TRIAL: once the first empty tap is made, the far ones in groups; a failed group's points are tapped alone as well, only to find the fault.
        let blankRow = rules.first { $0["blank"] as? Bool == true }?["row"] as? String
        var grouped: [String: Bool] = [:], groupsMade = false
        func groupsOnce() {
            guard grouping, emptyMade, !groupsMade else { return }
            groupsMade = true
            var far: [GroupPoint] = []
            for (item, nth, _) in targets where !item.isButton && nth == nil {
                guard let rule = rules.first(where: { matches($0, item: item, zone: item.frame.midX < railEdge ? "rail" : "body") }), let row = rule["row"] as? String,
                      (rule["expect"] as? [String: Any])?.keys.sorted() == ["outcome"], (rule["expect"] as? [String: Any])?["outcome"] as? String == "noop",
                      !Self.skips(row, inScope: inScope, outOfScope: outOfScope), !groupedAlready(row: row, label: item.label) else { continue }
                far.append(GroupPoint(id: "t:" + item.label, row: row, target: "text \(item.label) (covered point)", at: CGPoint(x: item.frame.midX, y: item.frame.midY), item: item))
            }
            if let blankRow, !Self.skips(blankRow, inScope: inScope, outOfScope: outOfScope) {
                for (i, p) in blankPoints(in: f, items: items).enumerated() {
                    far.append(GroupPoint(id: "blank:\(i)", row: blankRow, target: "blank \(i) (\(Int(p.x - f.minX)),\(Int(p.y - f.minY)))", at: p, item: nil))
                }
            }
            grouped = tapGroups(far, items: items, card: f, gid: gid, frame: frame, base: base, reseed: reseed)
        }
        for (item, nth, of) in targets {
            groupsOnce()
            if !item.isButton, nth == nil, grouped["t:" + item.label] == true { continue }
            let name = item.label + (nth.map { " (\($0 + 1) of \(of))" } ?? "")
            let zone = item.frame.midX < railEdge ? "rail" : "body"
            if item.isButton { awaitCatcherRead(now: true) }   // no key is judged while the read of an empty tap before it is still to come
            guard let rule = rules.first(where: { matches($0, item: item, zone: zone) }) else {
                record(gid: gid, row: item.isButton ? "UNMAPPED-BUTTON" : "UNMAPPED-TEXT", target: name, pass: false,
                       detail: "a drawn \(item.isButton ? "control" : "text") no intent row covers")
                continue
            }
            // A button is covered only by a rule that names it: one that takes any button proves nothing about this one.
            if item.isButton, !Self.namesItsButton(rule) {
                record(gid: gid, row: "UNMAPPED-BUTTON", target: name, pass: false, detail: "only a rule for any button covers it")
                continue
            }
            let row = rule["row"] as? String ?? "?"
            if skipped(gid: gid, row: row, target: (item.isButton ? "button " : "text ") + name) { continue }
            if !item.isButton, let why = waitFirst(rule["expect"] as? [String: Any] ?? [:], reseed: reseed) {
                record(gid: gid, row: row, target: name, pass: false, detail: "HARNESS FAULT: \(why)"); continue
            }
            guard ensureBase(frame: frame, base: base, reseed: reseed) else {
                record(gid: gid, row: row, target: name, pass: false, detail: "HARNESS FAULT: \(baseFault ?? "base not shown")"); continue
            }
            if let overlay = systemOverlay() {
                record(gid: gid, row: row, target: name, pass: false, detail: "OVERLAY: \(overlay)"); continue
            }
            let now = labels(in: frame())
            notePlaces(now, card: frame())
            var resolved = Self.resolve(item.label, button: item.isButton, in: now, nth: nth)
            // A twin is named by its index only while the card draws exactly as many (else: not drawn once).
            if nth != nil, now.filter({ $0.label == item.label && $0.isButton == item.isButton }).count != of { resolved = .none }
            // A text that redraws its own words (a countdown "26:50", a deadline "By 1:35 PM" after a
            // re-seed): the one text of its kind at the same place (recorded run 1).
            var clock: Item?
            if resolved == .none, !item.isButton, item.label.range(of: "[0-9]:[0-9][0-9]", options: .regularExpression) != nil {
                let same = now.filter { !$0.isButton && abs($0.frame.midX - item.frame.midX) < 6 && abs($0.frame.midY - item.frame.midY) < 6
                    && $0.label.range(of: "[0-9]:[0-9][0-9]", options: .regularExpression) != nil }
                if same.count == 1 { resolved = .covered; clock = same[0] }
            }
            // A text the card draws under its own drawing (the tracker's counts, debug run 3) still
            // answers a tap at its point, and that point is what is judged: only a covered CONTROL
            // refuses. (System overlays are refused above.) Whether a text takes a tap is never asked (XCUITest
            // can end the method on the question), so every text is judged as a covered point.
            var at: CGRect?, coveredPoint = false
            if case .one(let r) = resolved { at = r }
            if let clock { at = clock.frame; coveredPoint = true }
            if at == nil, resolved == .covered, !item.isButton {
                at = labels(in: frame()).filter { $0.label == item.label && !$0.isButton }
                    .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }.dropFirst(nth ?? 0).first?.frame
                coveredPoint = at != nil
            }
            guard let f = at else {
                record(gid: gid, row: row, target: name, pass: false,
                       detail: resolved == .covered ? "COVERED: under a higher layer" : "not drawn (once) after the reset"); continue
            }
            var expect = rule["expect"] as? [String: Any] ?? [:]
            if expect["calls"] != nil {   // this key's own command: its device, and its step, mode, on or off
                guard let own = Self.ownCall(expect, label: item.label) else {
                    record(gid: gid, row: row, target: name, pass: false, detail: "HARNESS FAULT: no exact command is written for this key"); continue
                }
                expect = own
            }
            operations = Self.operations(of: ["kind": "key", "label": item.label], expect: expect, keys: operationKeys)
            if coveredPoint {
                // A covered point is judged harder (round-4 check): inside the card, nothing read, and
                // the WHOLE card unchanged (rail and header included).
                guard frame().contains(CGPoint(x: f.midX, y: f.midY)) else {
                    record(gid: gid, row: row, target: name, pass: false, detail: "covered point outside the card"); continue
                }
                expect["coveredPoint"] = true
            }
            if !item.isButton, expect["outcome"] as? String ?? "noop" == "noop", let why = expectCaught(&expect, reseed: reseed, measured: {
                self.ensureBase(frame: frame, base: base, reseed: reseed) && Self.stillThere([Item(label: clock == nil ? item.label : "", isButton: false, frame: f)], in: self.labels(in: frame()))
            }) {
                record(gid: gid, row: row, target: name, pass: false, detail: "HARNESS FAULT: \(why)"); continue
            }
            let before = (expect["outcome"] as? String ?? "noop") == "noop" ? freshBodyHash(frame()) : bodyHash(frame()), seq = caseStart()
            if expect["outcome"] as? String ?? "noop" == "noop" { keysBefore = liveKeys(in: frame()); sigBefore = cardSignature(frame()) }
            // Fresh as the "after" is: taken once the no-op's "before" re-hosted the card.
            pictureBefore = coveredPoint ? cardPicture(frame()) : nil
            lastAmbiguity = nil
            guard Target(engine: self, card: frame(), label: clock?.label ?? item.label, isButton: item.isButton, frame: f).tap() else {
                record(gid: gid, row: row, target: name, pass: false, detail: lastAmbiguity ?? "not tapped")
                keysBefore = nil; sigBefore = nil; pictureBefore = nil; rehostFault = nil
                continue
            }
            if !item.isButton { singleTaps.insert("\(row) \(item.label)") }
            judge(gid: gid, row: row, target: (item.isButton ? "button " : "text ") + name + (coveredPoint ? " (covered point)" : "") + (!item.isButton && grouped["t:" + item.label] == false ? ", alone after its failed group" : ""),
                  expect: expect, seq: seq, before: before, frame: frame)
            restore(gid: gid, frame: frame, base: base, reseed: reseed)
        }
        // F-109b: an enlarged touch area may never overlap a neighbour: 3 pt outside every control,
        // on each side that stays inside the card and off every other control, nothing may happen.
        if let edge = rules.first(where: { $0["edge"] as? Bool == true }) {
            let buttons = items.filter(\.isButton)
            // A key that grows (`NearAreas`) is measured by its planned area, 2 pt outside it: the middle of nobody's 4 pt.
            guard let areas = Self.touchAreas(buttons, items: items, card: f) else {
                return record(gid: gid, row: edge["row"] as? String ?? "?", target: "edge", pass: false,
                              detail: "HARNESS FAULT: a key is reported outside its planned area")
            }
            var points: [(String, CGPoint)] = []
            for (b, r) in zip(buttons, areas) {
                let d: CGFloat = r == b.frame ? 3 : 2
                for (side, p) in [("left", CGPoint(x: r.minX - d, y: r.midY)), ("right", CGPoint(x: r.maxX + d, y: r.midY)),
                                  ("above", CGPoint(x: r.midX, y: r.minY - d)), ("below", CGPoint(x: r.midX, y: r.maxY + d))] {
                    guard f.insetBy(dx: 2, dy: 2).contains(p),
                          !areas.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(p) }) else { continue }
                    points.append(("\(b.label) \(side)", p))
                }
            }
            // Every point, no cap (review I9): a card with 5 keys has up to 20.
            for (name, p) in points {
                if skipped(gid: gid, row: edge["row"] as? String ?? "?", target: "edge 3 pt \(name)") { continue }
                if let why = waitFirst(edge["expect"] as? [String: Any] ?? [:], reseed: reseed) {
                    record(gid: gid, row: edge["row"] as? String ?? "?", target: "edge 3 pt \(name)", pass: false, detail: "HARNESS FAULT: \(why)"); continue
                }
                let waited = heldLast
                guard ensureBase(frame: frame, base: base, reseed: reseed) else {
                    record(gid: gid, row: edge["row"] as? String ?? "?", target: "edge 3 pt \(name)", pass: false,
                           detail: "HARNESS FAULT: \(baseFault ?? "base not shown")"); continue
                }
                operations = []   // a point expects no command
                var expect = edge["expect"] as? [String: Any] ?? ["outcome": "noop"]
                expect["nearest"] = Self.nearestKeys(to: p, buttons, areas: areas)
                if let why = expectCaught(&expect, waited: waited, reseed: reseed, measured: {
                    self.ensureBase(frame: frame, base: base, reseed: reseed) && Self.stillThere(buttons, in: self.labels(in: frame()))
                }) {
                    record(gid: gid, row: edge["row"] as? String ?? "?", target: "edge 3 pt \(name)", pass: false, detail: "HARNESS FAULT: \(why)"); continue
                }
                let before = freshBodyHash(frame()), seq = caseStart()   // edges and blank points are no-ops
                keysBefore = liveKeys(in: frame()); sigBefore = cardSignature(frame())   // edges and blank points are no-ops
                tap(p)
                judge(gid: gid, row: edge["row"] as? String ?? "?", target: "edge 3 pt \(name)", expect: expect, seq: seq, before: before, frame: frame)
                restore(gid: gid, frame: frame, base: base, reseed: reseed)
            }
        }
        if let blank = rules.first(where: { $0["blank"] as? Bool == true }) {
            for (i, p) in blankPoints(in: f, items: items).enumerated() {
                groupsOnce()
                if grouped["blank:\(i)"] == true { continue }
                if skipped(gid: gid, row: blank["row"] as? String ?? "?", target: "blank \(i)") { continue }
                if let why = waitFirst(blank["expect"] as? [String: Any] ?? [:], reseed: reseed) {
                    record(gid: gid, row: blank["row"] as? String ?? "?", target: "blank \(i)", pass: false, detail: "HARNESS FAULT: \(why)"); continue
                }
                let waited = heldLast
                guard ensureBase(frame: frame, base: base, reseed: reseed) else {
                    record(gid: gid, row: blank["row"] as? String ?? "?", target: "blank \(i)", pass: false,
                           detail: "HARNESS FAULT: \(baseFault ?? "base not shown")"); continue
                }
                operations = []   // a point expects no command
                let target = "blank \(i) (\(Int(p.x - f.minX)),\(Int(p.y - f.minY)))" + (grouped["blank:\(i)"] == false ? ", alone after its failed group" : "")
                var expect = blank["expect"] as? [String: Any] ?? ["outcome": "noop"]
                if let why = expectCaught(&expect, waited: waited, reseed: reseed, measured: {
                    self.ensureBase(frame: frame, base: base, reseed: reseed) && Self.sameFrame(frame(), f) && Self.stillBlank(p, in: self.labels(in: frame()))
                }) {
                    record(gid: gid, row: blank["row"] as? String ?? "?", target: target, pass: false, detail: "HARNESS FAULT: \(why)"); continue
                }
                let before = freshBodyHash(frame()), seq = caseStart()   // edges and blank points are no-ops
                keysBefore = liveKeys(in: frame()); sigBefore = cardSignature(frame())   // edges and blank points are no-ops
                tap(p)
                judge(gid: gid, row: blank["row"] as? String ?? "?", target: target, expect: expect, seq: seq, before: before, frame: frame)
                restore(gid: gid, frame: frame, base: base, reseed: reseed)
            }
        }
    }

    static func namesItsButton(_ rule: [String: Any]) -> Bool { !(rule["match"] as? String ?? "").isEmpty }

    /// The group's gated keys (cases.py GATED_KEYS) that the card doesn't draw as buttons.
    static func gatedMissing(_ gated: [[String: Any]], items: [Item]) -> [[String: Any]] {
        gated.filter { key in
            if let words = key["texts"] as? [String] { return !items.contains { !$0.isButton && words.contains($0.label) } }
            return !items.contains { $0.isButton && $0.label == key["label"] as? String }
        }
    }

    // MARK: - Near a key (QA-177)

    /// Launches one method may still make before a tap (a sent alarm command costs two, its re-seed one
    /// more): `Render` fails the method past its own budget.
    private static let nearLaunchReserve = 3
    private static let nearSettle: TimeInterval = 90
    /// The count of the catcher under the card being tapped: "widget", or ChargePoint's own "chargePoint"; nil where there
    /// is none to read (the Lock Screen, the island: cases.py `not_proven_landed`).
    private var catcher: String?
    /// The catcher's count just before a flow's tap beside a live key (`tapTextNear`); nil: no such tap in this
    /// case, or a build without a catcher.
    private var flowBlankTaps: Int?
    /// The same just before a flow's tap on an element that waits (`tapWaiting`): that tap is the catcher's, and nothing more is sent.
    private var waitingBlankTaps: Int?
    private var waitingTaps = 1
    /// Whether the judged tap of a `tapWaiting` step was made, also when its case then ends without a verdict.
    private var waitingTapMade = false
    /// How often a tile was made to wait (`tapTile`), each time by one command of its own, and how long after each it was a key again.
    private var tileOpenings: (sent: Int, back: [Double])?
    /// What the tile said after each tap and from when (`tapTile`), written down for the verdict's detail and judged nowhere.
    private var tileWords: [String] = []
    /// When the first command was sent, and just before and after the second tap (`tapHeld`), all on this Mac's clock;
    /// and whether the app's log shows it refused that tap.
    private var heldTimes: (sent: Double, tapping: Double, tapped: Double, refused: Bool)?
    /// The log's place just before a flow's tap on a text of a card at rest: no read may follow it. Nil: the flow's own
    /// command still runs, or its step has just opened, so a read may be theirs (cases.py `reads_not_judged`).
    private var flowReadsFrom: Int?
    /// ChargePoint's widget reads once more within 30 s of a tap its catcher took (a push folded into the tap's own reload
    /// is then never lost, `CpWidgetBlankTap.readAgain`). Where that read is still to come: the log's place at the tap, and its time.
    private var catcherRead: (from: Int, tapped: Date)?
    private var dueAtTap: Double?   // the card's next read as asked right before the last tap on nothing: written down, judged nowhere
    private static let catcherReadLimit: TimeInterval = 35
    private var lastTap = Date.distantPast

    /// The catcher's count before a tap that only it can show; nil: unread (-1), or a build without a catcher.
    static func countBefore(_ count: Int?) -> Int? { count == -1 ? nil : count }
    /// The stub held a read from before the tap until after it (its answer to /_stub/held, asked after the tap; both on this Mac's clock).
    static func heldDuring(_ answer: [String: Any]?, tap: TimeInterval) -> Bool {
        guard answer?["held"] as? Bool == true, let since = answer?["since"] as? Double, since > 0 else { return false }
        return since <= tap
    }
    /// Every one of `taps` was the catcher's: its count went up by exactly that many.
    static func allCaught(was: Int, taken: Int, taps: Int) -> Bool { taps > 0 && was >= 0 && taken == was + taps }

    /// Why a tap meant for the light `name` may not land at a point: `under` are the labels of the lights drawn there now, read
    /// just before it. Nil: it is that light alone, in the `state` meant. The lit lights come first, so an answered light leaves
    /// its place and the next one takes it (2026-12-23: a tap at the old place switched that one).
    static func notThere(_ name: String, state: String, under: [String]?) -> String? {
        guard let under else { return "the card couldn't be read" }
        if let other = under.first(where: { !$0.hasPrefix(name + ", ") }) { return "moved: \(other) is there" }
        guard let own = under.first else { return "moved: \(name) isn't there" }
        return own.contains(state) ? nil : "changed: it is \(own)"
    }

    /// A light's tile, key or not, by its words.
    static let lightWords = ", (On|Off|Turning o|No answer|Unavailable)"
    /// The labels of the lights whose tiles are at `point`: `lights` and the point count from the same corner.
    static func lightsUnder(_ point: CGPoint, _ lights: [(label: String, frame: CGRect)]) -> [String] {
        Set(lights.filter { $0.frame.contains(point) }.map(\.label)).sorted()
    }
    /// The lights where they stand on the screen, each by its own live element. A widget's snapshot counts from the card's corner (`nodes()`): its numbers
    /// had Bedroom where Kitchen is drawn, and the tap was refused (2026-12-23). So the snapshot only says which lights there are; one that has no live
    /// element of its size on the card, or one too many: nil, no tap.
    static func liveLights(drawn: [(label: String, frame: CGRect)], live: [(label: String, frame: CGRect)], card: CGRect) -> [(label: String, frame: CGRect)]? {
        guard !drawn.isEmpty, live.count == drawn.count, live.allSatisfy({ card.insetBy(dx: -4, dy: -4).contains($0.frame) }) else { return nil }
        var left = drawn
        for l in live {
            guard let i = left.firstIndex(where: { $0.label == l.label && abs($0.frame.width - l.frame.width) <= 2 && abs($0.frame.height - l.frame.height) <= 2 }) else { return nil }
            left.remove(at: i)
        }
        return live
    }

    /// A tap meant for the waiting tile may still be made: the tile waits 10 s and is then a key again, and a tap on that key would look like a leak.
    static func stillInTime(_ sinceOpening: TimeInterval, waits: Bool) -> Bool { waits && sinceOpening < 9 }
    /// What a case on a waiting tile declares: exactly one command for each time it switched its light itself. Every other case: as written.
    static func counting(_ expect: [String: Any], openings: Int?) -> [String: Any] { openings.map { expect.merging(["count": $0]) { $1 } } ?? expect }
    /// Whether a waiting-tile case may switch its light once more: at most 12 times itself and 29 times in the whole method. The watcher beside a timed call
    /// stops the run at the 31st command of a method with three such cases, and one is kept for `again`.
    static func mayOpen(inCase: Int, inMethod: Int) -> Bool { inCase < 12 && inMethod < 29 }
    private var openingsInMethod = 0

    /// The lights without copies: the same words at the same place are one light, at two places two.
    static func oneEach(_ lights: [(label: String, frame: CGRect)]) -> [(label: String, frame: CGRect)] {
        lights.reduce(into: []) { out, l in if !out.contains(where: { $0.label == l.label && sameFrame($0.frame, l.frame) }) { out.append(l) } }
    }

    /// The card's lights now, key or not, on the screen (`liveLights`); nil: the card can't be read.
    private func lights(on scope: XCUIElement, card: CGRect) -> [(label: String, frame: CGRect)]? {
        guard let root = try? scope.snapshot() else { return nil }
        var drawn: [(label: String, frame: CGRect)] = [], live: [(label: String, frame: CGRect)] = []
        func walk(_ e: XCUIElementSnapshot) {
            if e.label.range(of: Self.lightWords, options: .regularExpression) != nil { drawn.append((e.label, e.frame)) }
            e.children.forEach(walk)
        }
        root.children.forEach(walk)
        // A waiting tile is a key again after 10 s, so few questions: one count for the whole card, two for each light. A light that is there more than
        // once at one place (its key and what the key is in) is asked for once, whatever kind it is: a waiting tile is no key.
        guard scope.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", "(?s).*" + Self.lightWords + ".*")).count == drawn.count else { return nil }
        for (label, own) in Dictionary(grouping: drawn, by: \.label) {
            let query = scope.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
            for i in 0..<(Self.oneEach(own).count == 1 ? 1 : own.count) {   // the same words at two places: every one of them is asked
                guard let frame = Self.liveRead(query.element(boundBy: i), hittability: false, screen: .zero)?.0 else { return nil }
                live.append((label, frame))
            }
        }
        return Self.liveLights(drawn: Self.oneEach(drawn), live: Self.oneEach(live), card: card)
    }

    /// A tile that waits for Home Assistant is no key: every point `over` it (its "right" or "below" edge every 3 pt, or its
    /// "inside") is the catcher's. It waits 10 s, so it is tapped again whenever it is a key again, which is timed each time and
    /// may take `limit` seconds. `again`: at the end one more tap, which must act. Before every tap the light under the point is
    /// read: another light there is "moved" and not tapped. `silent`: the house must never have answered. Nil, or what went wrong.
    private func tapTile(_ tile: [String: Any], in frame: CGRect) -> String? {
        let name = tile["name"] as? String ?? "?", back = tile["back"] as? String ?? "?", limit = tile["limit"] as? Double ?? 15
        if let turns = tile["turns"] as? Int { return tapTileInTurns(name, turns, limit: limit, direct: tile["direct"] as? Bool == true, in: frame) }
        // `ends`: how the key's label may begin once its wait is over (`back` alone if not given); before `notBefore` seconds none may be drawn.
        let ends = tile["ends"] as? [String] ?? [back], notBefore = tile["notBefore"] as? Double ?? 0, once = tile["once"] as? Double
        let endStates = ends.map { String($0.dropFirst(name.count)) }
        let hits = labels(in: frame).filter { $0.isButton && $0.label.hasPrefix(name + ", ") }
        guard hits.count == 1, let scope = scopeFor(frame) else { return "\(hits.count) keys named \(name) on the card" }
        let key = hits[0].frame, middle = CGPoint(x: key.midX, y: key.midY)
        var left = (tile["over"] as? String).map { NearPoints.over(key, $0) } ?? []
        let all = left.count, waits = tile["waits"] as? Bool ?? true
        if waits, all > 0 || once != nil {   // no tap on it while it waits: nothing for the catcher to count
            guard let was = Self.countBefore(blankTaps()) else { return "NOT TAPPED: the catcher's count can't be read" }
            waitingBlankTaps = was; waitingTaps = all
        }
        // By the drawn words alone: which kind of element they are is the very thing in question.
        let waiting = scope.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'Turning o'", name + ", "))
        let live = scope.buttons.matching(NSCompoundPredicate(orPredicateWithSubpredicates: ends.map { NSPredicate(format: "label BEGINSWITH %@", $0) }))
        let unanswered = scope.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ", No answer"))
        var sent = 0, times: [Double] = []
        var opening = Date(), late = false
        /// Taps the light there. `inWait`: only while it still waits and in time after the opening tap, asked after the read, directly before the tap; else `late`, and no tap.
        func tapLight(_ p: CGPoint, _ states: [String], inWait: Bool = false) -> String? {
            let asked = Date(), now = lights(on: scope, card: frame), read = Date().timeIntervalSince(asked)
            // Kept beside the stub's log: where every light stood just before this tap.
            let stood = now.map { $0.map { String(format: "%@ %.1f,%.1f %.1fx%.1f", $0.label, $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height) }.joined(separator: " | ") } ?? "not readable"
            func note(_ what: String, _ at: Date) {
                NSLog("TAPMATRIX %@", String(format: "%@ at %.1f,%.1f, clock %.3f, %.2f s after the opening tap; lights read in %.2f s: %@", what, p.x, p.y, at.timeIntervalSince1970,
                                             inWait ? at.timeIntervalSince(opening) : 0, read, stood))
            }
            let waits = !inWait || waiting.count > 0, at = Date()
            late = inWait && !Self.stillInTime(at.timeIntervalSince(opening), waits: waits)
            if late { note("NO TAP, too late or no longer waiting,", at); return nil }
            if let why = Self.notThere(name, states: states, under: now.map { Self.lightsUnder(p, $0) }) { note("NO TAP, \(why),", at); return "NOT TAPPED at \(Int(p.x)),\(Int(p.y)): \(why)" }
            if !inWait { opening = at }
            note(inWait ? "tap on the waiting tile" : "tap on the key", at)
            tap(p); return nil
        }
        func answered() -> String? {
            guard tile["silent"] as? Bool == true else { return nil }
            let log = stubLog(since: caseSeq)   // since the case began
            guard caseSeq >= 0, log.readable else { return "NOT PROVEN: the stub's log can't be read" }
            return log.entries.contains { $0["switched"] != nil } ? "NOT PROVEN: the house answered, though it should stay silent" : nil
        }
        repeat {
            guard !waits || Self.mayOpen(inCase: sent, inMethod: openingsInMethod) else { return "NOT PROVEN: \(left.count) of \(all) points left after \(sent) openings" }
            let before = left.count
            if let why = tapLight(middle, sent == 0 ? [", On"] : endStates) { return why }
            sent += 1; tileOpenings = (sent, times); if waits { openingsInMethod += 1 }
            let tapped = Date()
            func passed() -> TimeInterval { Date().timeIntervalSince(tapped) }
            var turningFrom: Double?, turningTo: Double?, unansweredFrom: Double?
            func look() {
                if waiting.count > 0 { turningTo = passed(); turningFrom = turningFrom ?? turningTo }
                if unansweredFrom == nil, unanswered.count > 0 { unansweredFrom = passed() }
            }
            if tile["refused"] as? Bool == true {   // its key looks the same before and after, so the home's own "no" is waited for first
                func saidNo() -> Bool { stubLog(since: caseSeq).entries.filter { $0["answered"] != nil && $0["code"] as? Int == 400 }.count >= sent }
                while !saidNo(), passed() < 8 { look(); Thread.sleep(forTimeInterval: 0.1) }
                guard saidNo() else { return "NOT PROVEN: the home never refused tap \(sent)" }
                let no = passed()
                while passed() < no + 8 { look(); Thread.sleep(forTimeInterval: 0.1) }
                if let why = Self.refusalFault(no: no, turningTo: turningTo, unanswered: unansweredFrom) { return "\(name) \(why)" }
            }
            if waits {
                while waiting.count == 0, passed() < 8 { Thread.sleep(forTimeInterval: 0.1) }
                guard waiting.count > 0 else { return "NOT PROVEN: \(name) wasn't drawn waiting within 8 s of tap \(sent)" }
                look()
                if let at = once {   // one tap that long after the first, on a tile that still waits
                    Thread.sleep(until: tapped.addingTimeInterval(at))
                    guard waiting.count > 0 else { return "NOT PROVEN: \(name) no longer waited \(at) s after its tap" }
                    waitingTaps = 1
                    if let why = tapLight(middle, ["Turning o"], inWait: true) { return why }
                    guard !late else { return "NOT PROVEN: \(name) was read too late for a tap while it waited" }
                }
                while !left.isEmpty {   // until `late`
                    if let why = tapLight(left[0], ["Turning o"], inWait: true) { return why }
                    if late { break }   // this point again in the next opening
                    left.removeFirst()
                }
                if all > 0, left.count == before { return "NOT PROVEN: \(name) waited too late for a tap on it (\(String(format: "%.1f", passed())) s)" }
                while waiting.count > 0, passed() < 60 { Thread.sleep(forTimeInterval: 0.1) }
            }
            while live.count == 0, passed() < 60 { look(); Thread.sleep(forTimeInterval: 0.1) }
            times.append(passed()); look()
            tileWords.append(Self.tileSaid(turning: turningFrom, unanswered: ends.count > 1 ? .some(unansweredFrom) : nil))
            if let more = tile["watch"] as? Double, unansweredFrom != nil {   // what comes after "No answer", before the next tap: written down only
                let until = passed() + more
                while unanswered.count > 0, passed() < until { Thread.sleep(forTimeInterval: 0.1) }
                let now = labels(in: frame).map(\.label).filter { $0.hasPrefix(name + ", ") }
                tileWords.append(String(format: "%.1f s after the tap it says %@", passed(), Set(now).sorted().joined(separator: " | ")))
            }
            NSLog("TAPMATRIX %@", String(format: "\(name) is a key again %.1f s after its tap", passed()))
            tileOpenings = (sent, times)
            if let why = answered() { return why }
            guard times[times.count - 1] >= notBefore else { return String(format: "\(name) was a key again %.1f s after its tap, though nothing had answered; it waits %.1f s", times[times.count - 1], notBefore) }
            guard passed() <= limit else { return String(format: "\(name) was no key again for %.1f s, %.0f are allowed", passed(), limit) }
        } while !left.isEmpty
        if tile["again"] as? Bool == true {
            // Where it stands now, and deliberately not its old spot: the lit lights come first, so an answered light leaves its
            // place and a tap on the old spot switches the light that took it. That is QA-367, on main too; no row shows it here.
            let now = labels(in: frame).filter { item in item.isButton && ends.contains { item.label.hasPrefix($0) } }
            guard now.count == 1 else { return "NOT TAPPED: \(now.count) keys named \(ends.joined(separator: " or ")) on the card" }
            if let why = tapLight(CGPoint(x: now[0].frame.midX, y: now[0].frame.midY), endStates) { return why }
            sent += 1; tileOpenings = (sent, times)
        }
        return nil
    }

    /// `notThere` for a light that may be in any of these states.
    static func notThere(_ name: String, states: [String], under: [String]?) -> String? {
        let faults = states.map { notThere(name, state: $0, under: under) }
        return faults.contains { $0 == nil } ? nil : faults.first ?? "no state is meant"
    }

    /// Why a tile didn't take the home's "no" as it should (`no`: when it came): it is a key again within 3 s, and never says "No answer". A tile
    /// that waited its whole 10 s and then read the old state would look right by its last words alone.
    static func refusalFault(no: Double, turningTo: Double?, unanswered: Double?) -> String? {
        if let at = unanswered { return String(format: "says No answer %.1f s after its tap, though the home refused it", at) }
        if let at = turningTo, at > no + 3 { return String(format: "still waited %.1f s after the home's no", at - no) }
        return nil
    }
    /// Two taps in time by this Mac's clock: from before the first to after the second. Not by the commands: iOS may run the second one's intent
    /// only once the first has ended.
    static func tappedTogether(_ took: TimeInterval, within: Double) -> Bool { took >= 0 && took <= within }
    /// A light that answers at once, and in none of its openings did the tap itself show the result.
    static func neverDirect(turningSeen: [Bool]) -> Bool { !turningSeen.isEmpty && turningSeen.allSatisfy { $0 } }

    /// What a tile said after its tap, for the detail. `unanswered`: nil where "No answer" isn't expected.
    static func tileSaid(turning: Double?, unanswered: Double??) -> String {
        (turning.map { String(format: "\"Turning…\" seen from %.1f s", $0) } ?? "\"Turning…\" never seen")
            + (unanswered.map { $0.map { String(format: ", \"No answer\" from %.1f s", $0) } ?? ", \"No answer\" never seen: NOT PROVEN for these words" } ?? "")
    }

    /// The other state of a light's key: "Kitchen, On · 80%" → "Kitchen, Off". Nil: it is neither on nor off.
    static func turned(_ label: String, name: String) -> String? {
        if label.hasPrefix(name + ", On") { return name + ", Off" }
        return label.hasPrefix(name + ", Off") ? name + ", On" : nil
    }

    /// The key of the light `name`, on or off, with that light alone under its middle: where to tap, and how its label begins once it is
    /// switched. Or why there is none.
    private func switchable(_ name: String, on scope: XCUIElement, in frame: CGRect) -> (at: CGPoint, then: String, why: String?) {
        let keys = labels(in: frame).filter { $0.isButton && $0.label.hasPrefix(name + ", ") }
        guard keys.count == 1, let then = Self.turned(keys[0].label, name: name) else { return (.zero, "", "keys named \(name): \(keys.map(\.label))") }
        let p = CGPoint(x: keys[0].frame.midX, y: keys[0].frame.midY)
        return (p, then, Self.notThere(name, state: String(keys[0].label.dropFirst(name.count)), under: lights(on: scope, card: frame).map { Self.lightsUnder(p, $0) }))
    }

    /// Two lights (`names`), the second tapped while the first one's tap still waits (QA-390): both taps within `within` s, else nothing is
    /// proven. How far apart the home got the commands is written down. Both points are read before the first tap, as nothing may come between the two.
    private func tapTwoTiles(_ two: [String: Any], in frame: CGRect) -> String? {
        let within = two["within"] as? Double ?? 0.8, limit = two["limit"] as? Double ?? 15
        guard let scope = scopeFor(frame) else { return "NOT TAPPED: the card can't be read" }
        var points: [CGPoint] = [], after: [String] = []
        for name in two["names"] as? [String] ?? [] {
            let key = switchable(name, on: scope, in: frame)
            if let why = key.why { return "NOT TAPPED: \(why)" }
            points.append(key.at); after.append(key.then)
        }
        guard points.count == 2 else { return "NOT TAPPED: two lights are meant" }
        let tapped = Date()
        for p in points { tap(p) }
        let took = Date().timeIntervalSince(tapped)
        func passed() -> TimeInterval { Date().timeIntervalSince(tapped) }
        var sent: [Double] = []
        while passed() < 8 { sent = stubLog(since: caseSeq).serviceTimes; if sent.count >= 2 { break }; Thread.sleep(forTimeInterval: 0.2) }
        guard sent.count >= 2 else { return "LOST: the home got \(sent.count) commands for two taps" }
        guard Self.tappedTogether(took, within: within) else { return String(format: "NOT PROVEN: the two taps took %.2f s, at most %.1f s are meant", took, within) }
        tileWords = [String(format: "both taps in %.2f s, the commands %.2f s apart", took, sent[1] - sent[0])]
        for label in after {
            let live = scope.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label))
            while live.count == 0, passed() < limit { Thread.sleep(forTimeInterval: 0.1) }
            guard live.count > 0 else { return String(format: "\(label) wasn't drawn within %.0f s", limit) }
            tileWords.append(String(format: "\(label) after %.1f s", passed()))
        }
        return nil
    }

    /// The same light tapped `turns` times in a row, off and on, each time as soon as its key shows the new state. It moves each time, so
    /// its key is looked for before every tap. `direct`: the home answers at once, so the tap itself should show the result; "Turning…" in one turn
    /// is written down (a busy Mac can cause it), in all of them nothing is proven.
    private func tapTileInTurns(_ name: String, _ turns: Int, limit: Double, direct: Bool, in frame: CGRect) -> String? {
        guard let scope = scopeFor(frame) else { return "NOT TAPPED: the card can't be read" }
        let turning = scope.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name + ", Turning o"))
        var times: [Double] = [], turningSeen: [Bool] = []
        for turn in 1...max(1, turns) {
            let key = switchable(name, on: scope, in: frame)
            guard key.why == nil, key.then.hasSuffix(turn % 2 == 1 ? "Off" : "On") else { return "NOT TAPPED before tap \(turn): \(key.why ?? "it doesn't show tap \(turn - 1)")" }
            tap(key.at)
            tileOpenings = (turn, times)
            let tapped = Date(), live = scope.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", key.then))
            var seen = false
            while live.count == 0, Date().timeIntervalSince(tapped) < limit { seen = seen || turning.count > 0; Thread.sleep(forTimeInterval: 0.1) }
            guard live.count > 0 else { return String(format: "\(key.then) wasn't drawn within %.1f s of tap \(turn)", limit) }
            times.append(Date().timeIntervalSince(tapped)); tileOpenings = (turn, times)
            turningSeen.append(seen); tileWords = ["not direct in turns: \(turningSeen.indices.filter { turningSeen[$0] }.map { String($0 + 1) }.joined(separator: ", "))".replacingOccurrences(of: "turns: $", with: "turns: none", options: .regularExpression)]
        }
        return direct && Self.neverDirect(turningSeen: turningSeen) ? "NOT PROVEN: every one of the \(turns) taps showed Turning… first, though the home answers at once" : nil
    }

    /// The screen now, kept as evidence; nil: no picture.
    private func kept(_ name: String) -> UIImage? {
        let shot = XCUIScreen.main.screenshot()
        do { try shot.pngRepresentation.write(to: Render.outputDir.appendingPathComponent("tapmatrix__moving__\(Self.slug(currentCase ?? "case"))__\(name).png")); return shot.image }
        catch { NSLog("TAPMATRIX %@", "the picture of what moves wasn't saved: \(error)"); return nil }
    }

    /// The garage row's status words in a picture of the screen, in grey: the strip left of its `key`, so the key's own look (dimmed while
    /// it is pressed) is not in it. Nil: the strip isn't in the picture.
    static func rowWords(in image: CGImage?, scale: CGFloat, key: CGRect) -> [UInt8]? {
        let strip = CGRect(x: key.midX - 154, y: key.midY + 1, width: 118, height: 13.5), at = CGRect(x: strip.minX * scale, y: strip.minY * scale, width: strip.width * scale, height: strip.height * scale).integral
        guard let image, CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(at), let crop = image.cropping(to: at),
              let pic = picture(crop, scale: scale, origin: strip.origin, countdowns: [], working: []) else { return nil }
        return stride(from: 0, to: pic.pixels.count, by: 4).map { UInt8((Int(pic.pixels[$0]) + Int(pic.pixels[$0 + 1]) + Int(pic.pixels[$0 + 2])) / 3) }
    }

    /// How far two pictures of the row differ: the mean of their pixels' differences, 0 to 255; nil: not the same strip, or none.
    static func rowChange(_ was: [UInt8]?, _ now: [UInt8]?) -> Double? {
        guard let was, let now, !was.isEmpty, was.count == now.count else { return nil }
        return Double(zip(was, now).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(was.count)
    }
    /// In exactly this strip an unchanged row gave 0.0 and a half-faded one 5.8 to 8.3 (five openings on main, 2026-12-23).
    static let rowChangeLeast = 1.0

    /// When the home got the garage's command, from its log. Nil: none before the tap at `tapped`, or more than one, or an unread log.
    static func garageCommand(_ log: StubLog, before tapped: TimeInterval) -> TimeInterval? {
        guard log.readable else { return nil }
        let times = log.entries.filter { $0["method"] as? String == "POST" && ($0["path"] as? String)?.hasPrefix("/api/services/cover/") == true }
            .compactMap { $0["t"] as? Double }.filter { $0 < tapped }
        return times.count == 1 ? times[0] : nil
    }

    /// Why a tap up to 4 s after its command proves nothing (review of 2026-12-23); nil: the row had begun to change in a picture taken after the
    /// command and at most 1 s before the tap, and the tap came within 0.3 s of its planned second.
    static func earlyFault(change: Double?, seen: TimeInterval, command: TimeInterval?, tapped: TimeInterval, planned: Double) -> String? {
        guard let command else { return "NOT MADE: not exactly one garage command reached the home before the tap" }
        let off = tapped - command - planned
        guard abs(off) <= 0.3 else { return String(format: "NOT MADE: it landed %+.2f s off its planned second", off) }
        guard seen > command, tapped - seen <= 1 else { return String(format: "NOT PROVEN: the row's picture is from %.2f s after the command and %.2f s before the tap", seen - command, tapped - seen) }
        guard let change else { return "NOT PROVEN: the row's picture before the tap wasn't taken" }
        return change >= rowChangeLeast ? nil : String(format: "NOT PROVEN: the row hadn't begun to change before the tap (%.2f)", change)
    }
    /// What the engine measured of a tap at its planned second, for its result.
    private var rowLanding: String?

    /// Whether a picture of the screen shows the garage's bar at every point's x.
    static func barDrawn(in image: CGImage, scale: CGFloat, frame: CGRect, points: [CGPoint]) -> Bool {
        guard !points.isEmpty else { return false }
        let card = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale).integral
        guard let crop = image.cropping(to: card),
              let pic = Self.picture(crop, scale: scale, origin: CGPoint(x: card.minX / scale, y: card.minY / scale), countdowns: [], working: []) else { return false }
        func colour(_ p: CGPoint) -> [Int] {
            let x = min(max(Int((p.x - frame.minX) * scale), 0), pic.width - 1), y = min(max(Int((p.y - frame.minY) * scale), 0), pic.height - 1)
            return (0..<3).map { Int(pic.pixels[(y * pic.width + x) * 4 + $0]) }
        }
        return points.map { CGPoint(x: $0.x, y: frame.minY + 117.6) }.allSatisfy { p in   // the bar's middle, also for a tap just over or under it
            zip(colour(p), colour(CGPoint(x: p.x, y: p.y - 5))).map { abs($0 - $1) }.reduce(0, +) >= 12
        }
    }

    /// Whether the row says, by live query, that its command runs: the Stop key ("stop"), the pressed key's word ("locking") or the
    /// one-door rail's words ("line"). Never by what moves: no bar and no seconds are drawn there (2026-12-23). The picture is kept as evidence.
    private func underWay(_ what: String, in frame: CGRect, picture name: String) -> Bool {
        guard kept(name) != nil, let scope = scopeFor(frame) else { return false }
        switch what {
        case "stop": return scope.buttons.matching(NSPredicate(format: "label == 'Stop Garage'")).count == 1
        case "locking":   // the pressed key's word, drawn as a text or on a key that does nothing
            let word = NSPredicate(format: "label ENDSWITH 'ocking…'")
            return scope.staticTexts.matching(word).count + scope.buttons.matching(word).count > 0
        case "no stop":   // a garage that can't stop: the word alone, and no Stop key
            return scope.buttons.matching(NSPredicate(format: "label == 'Stop Garage'")).count == 0
                && scope.staticTexts.matching(NSPredicate(format: "label == 'Opening…' OR label == 'Closing…'")).count > 0
        case "line": return scope.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Waiting for' OR label CONTAINS 'Confirming' OR label CONTAINS ' front door…'")).count > 0
        default: return false
        }
    }

    private struct NearTap { let row: String, target: String, offset: CGVector, expect: [String: Any], key: Item, keyAt: CGRect }

    /// The one command the key labelled `label` sends, from the expectation's `calls` (a neighbour's command must
    /// not pass for it): its exact service, its entity and, for a step ("…, now 72°"), the temperature one step
    /// up or down. nil: no call, or more than one, is the key's.
    static func ownCall(_ expect: [String: Any], label: String) -> [String: Any]? {
        guard let calls = expect["calls"] as? [[String: Any]] else { return nil }
        let own = calls.filter { label.range(of: $0["key"] as? String ?? "$^", options: .regularExpression) != nil }
        guard own.count == 1, let service = own[0]["service"] as? String, let entity = own[0]["entity"] as? String else { return nil }
        var out = expect
        out["calls"] = nil; out["service"] = service; out["entity"] = entity
        if let mode = own[0]["mode"] as? String { out["mode"] = mode }
        if let step = own[0]["step"] as? Double {
            guard let now = label.range(of: "now ", options: .backwards).map({ label[$0.upperBound...].prefix { $0.isNumber || $0 == "." } }).flatMap({ Double($0) })
            else { return nil }
            out["temperature"] = now + step
        }
        return out
    }

    /// The labels of the keys nearest to `p` as measured, for a point's result: it expects none of them to act.
    private static func nearestKeys(to p: CGPoint, _ buttons: [Item], areas: [CGRect]) -> [String] {
        NearPoints.nearestKeys(to: p, in: areas).map { buttons[$0].label }
    }

    /// Where each of `keys` takes taps, on the screen: its planned area (`NearAreas`), or its reported frame when it
    /// doesn't grow. nil: a key is reported outside its planned area, so the card isn't laid out as planned.
    private static func touchAreas(_ keys: [Item], items: [Item], card f: CGRect) -> [CGRect]? {
        let labels: [NearAreas.Label] = items.map { ($0.label, $0.isButton, $0.frame.offsetBy(dx: -f.minX, dy: -f.minY)) }
        var out: [CGRect] = []
        for key in keys {
            let own = key.frame.offsetBy(dx: -f.minX, dy: -f.minY)
            guard let area = NearAreas.area(of: (key.label, true, own), in: labels, card: f.size) else { out.append(key.frame); continue }
            guard area.insetBy(dx: -1, dy: -1).contains(own) else { return nil }
            out.append(area.offsetBy(dx: f.minX, dy: f.minY))
        }
        return out
    }

    /// The taps one near-key rule makes on the card `items` (offsets from the card's corner). `mode`:
    /// reading (each reading, at its point closest to each key), facing (points along the reading's side), sweep (set distances outside each key)
    /// or edges (just inside each key's edges). A key that grows (`NearAreas`) is measured by its planned area: inside
    /// it exactly that key acts, in the gap beside it none does. `reported`: also the middle of the frame iOS reports,
    /// where VoiceOver activates it.
    /// `skipped`: the keys of an "any key" rule with no reading within its reach, so none is left out unseen.
    private static func nearTaps(_ rule: [String: Any], items: [Item], card f: CGRect) -> (taps: [NearTap], skipped: [String]) {
        func matches(_ pattern: String, _ label: String) -> Bool { label.range(of: pattern, options: .regularExpression) != nil }
        let row = rule["row"] as? String ?? "?", expect = rule["expect"] as? [String: Any] ?? [:]
        let buttons = items.filter(\.isButton)
        // `unusable`: a key that can't be used now (QA-223) is no button, only its label: all of its planned area is nobody's.
        let unusable = rule["unusable"] as? Bool == true
        let keys = (unusable ? items.filter { !$0.isButton } : buttons).filter { matches(rule["keys"] as? String ?? "$^", $0.label) }
        let sides = (rule["sides"] as? [String])?.compactMap(NearPoints.Side.init(rawValue:)) ?? NearPoints.Side.allCases
        // `drawn`: a build whose keys don't grow (main before #290) takes taps where it draws them.
        let drawn = rule["drawn"] as? Bool == true
        guard let areas = drawn ? buttons.map(\.frame) : touchAreas(buttons, items: items, card: f),
              let keyAreas = drawn ? keys.map(\.frame) : touchAreas(keys, items: items, card: f) else { return ([], []) }   // the rule fails
        var taps: [NearTap] = [], skipped: [String] = []
        func add(_ target: String, _ p: CGPoint, _ key: Item, _ wanted: [String: Any]) {
            var expect = wanted
            expect["nearest"] = nearestKeys(to: p, buttons, areas: areas)
            taps.append(NearTap(row: row, target: target, offset: CGVector(dx: p.x - f.minX, dy: p.y - f.minY), expect: expect,
                                key: key, keyAt: key.frame.offsetBy(dx: -f.minX, dy: -f.minY)))
        }
        for (key, area) in zip(keys, keyAreas) {
            switch rule["mode"] as? String {
            case "reading", "facing":
                let wanted = rule["reading"] as? String ?? ".", places = rule["places"] as? [String] ?? ["above", "beside", "below"]
                // A control's own words are the control, never a reading, unless the rule says the reading is one
                // (`links`: #290's small Thermostat draws its room readings as one link).
                let links = rule["links"] as? Bool == true ? buttons.filter { !keys.contains($0) && matches(wanted, $0.label) } : []
                let controls = zip(buttons, areas).filter { !links.contains($0.0) }.map(\.1)
                let texts = items.filter { i in
                    !i.isButton && matches(wanted, i.label) && !controls.contains { $0.contains(CGPoint(x: i.frame.midX, y: i.frame.midY)) }
                }
                let readings = (texts + links).filter { places.contains(NearPoints.place(of: $0.frame, from: area)) }
                // Each key on its own: a rule for two keys never leaves one out because the other has a reading.
                let within = rule["within"] as? Double ?? 15
                let picked = NearPoints.chosen(readings.map { ($0.frame, area) }, limit: within)
                if rule["keys"] as? String == ".", picked.allSatisfy({ NearPoints.gap(readings[$0].frame, area) > within }) {
                    skipped.append(key.label); continue   // far from every reading: the key's sweep taps around it
                }
                if picked.isEmpty { return ([], skipped) }   // a key the rule names has no reading: the rule fails
                for n in picked {
                    let r = readings[n], name = "'\(r.label)' \(Int(NearPoints.gap(r.frame, area).rounded())) pt from \(key.label)"
                    guard rule["mode"] as? String == "facing" else { add(name, NearPoints.nearest(in: r.frame, to: area), key, expect); continue }
                    let most = rule["most"] as? Int ?? 3, beside = NearPoints.place(of: r.frame, from: area) == "beside"
                    let along = NearPoints.facing(in: r.frame, to: area, reach: within, most: most, spacing: rule["spacing"] as? Double ?? 10)
                    for (i, p) in along.enumerated() { add("\(name), \(i + 1) of \(along.count) along its side", p, key, expect) }
                    // The middle of a text over or under a key, again and again (where the stamp unlocked).
                    if !beside, let again = rule["middle"] as? Int {
                        let p = CGPoint(x: r.frame.midX, y: NearPoints.nearest(in: r.frame, to: area).y)
                        for i in 1...again { add("\(name), its middle, tap \(i) of \(again)", p, key, expect) }
                    }
                }
            case "sweep":
                let distances = (rule["distances"] as? [Double] ?? []).map { CGFloat($0) }
                for p in NearPoints.sweep(key: area, sides: sides, distances: distances, card: f,
                                          others: zip(buttons, areas).filter { $0.0 != key }.map(\.1)) { add("\(key.label), \(p.name)", p.at, key, expect) }
            case "edges":
                guard let own = unusable ? expect : ownCall(expect, label: key.label) else { return ([], skipped) }   // the rule fails: whose command is it?
                for p in NearPoints.edges(key: area, sides: sides, centre: rule["centre"] as? Bool ?? false,
                                          inset: area == key.frame ? NearPoints.edgeInset : NearPoints.inset) {
                    add("\(key.label), \(p.name)", p.at, key, own)
                }
                if rule["reported"] as? Bool == true {
                    add("\(key.label), reported middle", CGPoint(x: key.frame.midX, y: key.frame.midY), key, own)
                }
            default: break
            }
        }
        if let least = rule["least"] as? Int, keys.count < least { return ([], skipped) }
        return (taps, skipped)
    }

    /// The planned areas of the keys that grow, from the card's corner, for the result.
    private static func areaList(_ items: [Item], card f: CGRect) -> [String] {
        let buttons = items.filter(\.isButton)
        guard let areas = touchAreas(buttons, items: items, card: f) else { return ["a key is reported outside its planned area"] }
        return zip(buttons, areas).filter { $0.0.frame != $0.1 }.map { "\($0.0.label) \(brief($0.1.offsetBy(dx: -f.minX, dy: -f.minY)))" }
    }

    /// Runs a group's near-key rules. A rule that finds nothing to tap fails: it never passes unseen.
    private func near(rules: [[String: Any]], identity: [String], gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) {
        currentCase = nil
        guard ensureBase(frame: frame, base: base, reseed: reseed) else {
            return record(gid: gid, row: "*", target: "near", pass: false, detail: "HARNESS FAULT: \(baseFault ?? "base not shown")")
        }
        let f = frame(), items = labels(in: f)
        let hides = groups.first { $0["id"] as? String == gid }?["hides"] as? [String] ?? []
        if let fault = lastReadFault ?? (items.isEmpty ? "nothing read on the card" : identity.lazy.compactMap({ Self.identityMissing($0, labels: items.map(\.label)) }).first)
            ?? Self.hiddenDrawn(hides, labels: items.map(\.label)) {
            return record(gid: gid, row: "*", target: "near", pass: false, detail: "card read (\(lastReadPath)): \(fault)")
        }
        caseBaseKeys = items.filter(\.isButton).map(\.label)
        currentStepWords = nil
        // The frames every point is measured from (with them a result gives each key's size and gaps), and every
        // tap planned: near_proof.py fails a group that didn't make them all.
        let plans = rules.map { ($0, Self.nearTaps($0, items: items, card: f)) }
        record(gid: gid, row: "DISCOVERY", target: "near", pass: true, detail: items.map {
            "\($0.isButton ? "[b] " : "")\($0.label) \(Self.brief($0.frame.offsetBy(dx: -f.minX, dy: -f.minY)))" }.joined(separator: "; "),
               facts: ["planned": plans.flatMap { $0.1.taps.map { [$0.row, $0.target] } }, "noReadingNear": Set(plans.flatMap(\.1.skipped)).sorted(),
                       "areas": Self.areaList(items, card: f)])
        for (rule, plan) in plans {
            if plan.taps.isEmpty, rule["keys"] as? String != "." || plan.skipped.isEmpty {
                record(gid: gid, row: rule["row"] as? String ?? "?", target: "\(rule["mode"] ?? "?") \(rule["keys"] ?? "?")", pass: false,
                       detail: "nothing to tap: the card draws too few such keys, no reading or free space by one, no one command is a key's, or a key is reported outside its planned area")
            }
            for t in plan.taps { nearTap(t, gid: gid, frame: frame, base: base, reseed: reseed) }
        }
    }

    /// Waits until the stub's log is quiet (3 s without a request), so a read after the tap is the tap's own.
    private var quietAt = -1   // the log's place when it was last found quiet
    private func quietLog() -> Bool {
        let until = Date().addingTimeInterval(45)
        while Date() < until {
            let end = stubSeq()
            quietAt = end
            if end == 0 { return true }
            guard end > 0, let last = stubLog(since: end - 1).entries.last?["t"] as? Double else { Thread.sleep(forTimeInterval: 1); continue }
            let still = Date().timeIntervalSince1970 - last
            if still >= 3 { return true }
            Thread.sleep(forTimeInterval: min(max(3 - still, 0.2), 3))
        }
        return false
    }

    /// What the widgets of this method have read so far, what the card's own one reads, and when Hearth was last launched.
    private var planned = PlannedReads(), ownRead = "", launchedAt = 0.0
    /// The taps that waited for a planned read, how long in all, and whether the last one did.
    private var holds = 0, heldBack: TimeInterval = 0, heldLast = false

    private func takeReads() -> Bool {
        let log = stubLog(since: planned.end)
        if log.readable { planned.take(log.entries, end: log.end) }
        return log.readable
    }

    /// Before a tap that may cause no read: waits while a widget's planned read is due, then until the log is quiet. The fault, or nil.
    /// `watch`: how long the tap is watched beyond the usual. When it is the card's own read that is due, Hearth is opened once instead
    /// (`reseed`), while the method has launches to spare: iOS may leave a card unread that is being tapped. After any wait `heldLast` is
    /// true, and whatever was measured before it has to be measured again.
    private func clearOfPlannedReads(watch: TimeInterval = 0, reseed: () -> Void) -> String? {
        heldLast = false
        guard catcher == "widget" else { return quietLog() ? nil : "NOT TAPPED: the card's own reads didn't end in 45 s" }
        let began = Date()
        var due = ""
        defer {
            if heldLast {
                holds += 1; heldBack += Date().timeIntervalSince(began)
                NSLog("TAPMATRIX-HOLD ends after %.0f s: %@", Date().timeIntervalSince(began), due)
            }
        }
        while true {
            guard takeReads() else { return "NOT TAPPED: the stub's log couldn't be read" }
            if PlannedReads.ownDue(PlannedReads.last(planned.reads, since: launchedAt), own: ownRead, now: Date().timeIntervalSince1970, needs: PlannedReads.tapTakes + watch),
               launches + 1 + Self.nearLaunchReserve <= Render.maxLaunchesPerTest {
                heldLast = true; due = "the card's own read was due, and Hearth was opened for it"
                if let why = readAgain(reseed) { return why }
                continue
            }
            switch PlannedReads.hold(PlannedReads.last(planned.reads, since: launchedAt), own: ownRead, now: Date().timeIntervalSince1970, needs: PlannedReads.tapTakes + watch) {
            case .missed(let why): return "NOT TAPPED, not run: the card's planned read didn't come in \(Int(PlannedReads.limit)) s more than its own time: \(why)"
            case .wait(let why):
                if !heldLast { heldLast = true; due = why; NSLog("TAPMATRIX-HOLD starts: %@", why) }
                Thread.sleep(forTimeInterval: 2)
            case .go:
                guard quietLog() else { return "NOT TAPPED: the card's own reads didn't end in 45 s" }
                guard takeReads() else { return "NOT TAPPED: the stub's log couldn't be read" }
                // Quiet took its own time: another one may be due by now.
                if PlannedReads.hold(PlannedReads.last(planned.reads, since: launchedAt), own: ownRead, now: Date().timeIntervalSince1970, needs: PlannedReads.tapTakes + watch) == .go { return nil }
            }
        }
    }

    /// The last tap is listened to in full and its verdict closed, then Hearth is opened: every widget reads again, and nothing is due for
    /// another while. The fault, or nil.
    private func readAgain(_ reseed: () -> Void) -> String? {
        listenAfterTheLast(); caseStart()
        reseed()
        let until = Date().addingTimeInterval(40)
        while Date() < until {
            guard takeReads() else { return "NOT TAPPED: the stub's log couldn't be read" }
            if PlannedReads.last(planned.reads, since: launchedAt).keys.contains(where: { PlannedReads.isOwn($0, ownRead) }) { return nil }
            Thread.sleep(forTimeInterval: 1)
        }
        return "NOT TAPPED, not run: the card didn't read in 40 s after Hearth was opened"
    }

    /// The same wait before a no-op's card is even looked at, so that hardly any falls between measuring it and the tap.
    private func waitFirst(_ expect: [String: Any], reseed: () -> Void) -> String? {
        heldLast = false; pressed = false
        guard expect["outcome"] as? String ?? "noop" == "noop" else { return nil }
        guard catcher == "widget" else { return clearOfCardRead(needs: Self.cardReadAhead, reseed: reseed) }
        return clearOfPlannedReads(watch: PlannedReads.ahead + (expect["quietFor"] as? Double ?? 0), reseed: reseed)
    }

    /// ChargePoint's own next read, as its widget last asked for it (`cp.widget.nextReadAt`, #290). Once it is due, the first tap on
    /// nothing reads. Nil: this build keeps no such time, or nothing was drawn yet.
    private enum CardRead { case at(Double?), unreadable }
    private static let cardReadAhead = 30.0, cardReadAtTap = 5.0
    private func cardRead() -> CardRead {
        guard let due = stubGet("/_stub/card-due?method=\(methodMark)")?["due"] else { return .unreadable }
        if due is NSNull { return .at(nil) }
        guard let time = due as? Double else { return .unreadable }
        return .at(time)
    }

    /// Pure, self-tested: a tap that takes `needs` seconds is over before the card's read is due.
    static func clearOfRead(due: Double?, now: Double, needs: Double) -> Bool { due.map { $0 > now + needs } ?? true }

    /// Before a tap on nothing of ChargePoint's card: never while its own read is due, so no read has to be excused. It gets 35 s from when it
    /// is due; then Hearth is opened once, while the method has launches to spare. The fault, or nil; `heldLast` as in clearOfPlannedReads.
    private func clearOfCardRead(needs: Double, reseed: () -> Void) -> String? {
        guard catcher == "chargePoint", currentMarker != "placeholder" else { return nil }   // the placeholder entry never reads
        var opened = false
        for _ in 1...3 {
            guard case .at(let due) = cardRead() else { return "NOT TAPPED: when ChargePoint's card reads next can't be read" }
            let began = Date(), now = began.timeIntervalSince1970
            guard let due, !Self.clearOfRead(due: due, now: now, needs: needs) else { return nil }
            heldLast = true
            if pressing, emptyMade, sweepHasKey { return pressForRead(due: due, needs: needs) }
            // The draw after the read writes the next time.
            func redrawn(until: Double) -> Bool {
                while Date().timeIntervalSince1970 < until {
                    Thread.sleep(forTimeInterval: 1)
                    if case .at(let next?) = cardRead(), next != due { return true }
                }
                return false
            }
            var came = redrawn(until: max(due, now) + Self.catcherReadLimit)
            if !came {
                guard !opened, launches + 1 + Self.nearLaunchReserve <= Render.maxLaunchesPerTest else {
                    return "NOT TAPPED, not run: ChargePoint's card didn't read when it was due, and Hearth couldn't be opened for it (again)"
                }
                opened = true
                listenAfterTheLast(); caseStart(); reseed()
                came = redrawn(until: Date().timeIntervalSince1970 + 40)
            }
            NSLog("TAPMATRIX-HOLD ChargePoint's own read was due %.0f s from then: %@ after %.0f s%@", due - now, came ? "it came" : "none",
                  Date().timeIntervalSince(began), opened ? ", Hearth was opened for it" : "")
            guard came else { return "NOT TAPPED, not run: ChargePoint's card didn't read in 40 s after Hearth was opened" }
        }
        return "NOT TAPPED, not run: ChargePoint's card read three times and was due again each time"
    }

    /// Before a tap that must reach no key of a Home Screen card (beside a key, a blank point, a text): its log is quiet
    /// and its catcher's count is known, and `expect` then asks for no read and exactly one more taken. The fault, or nil.
    /// `measured`: whether the card still is as the point was worked out from, asked after a wait here, or before (`waited`).
    private func expectCaught(_ expect: inout [String: Any], waited: Bool = false, again: Bool = false, reseed: () -> Void, measured: () -> Bool) -> String? {
        guard catcher != nil else { return nil }
        heldLast = false
        if let why = clearOfCardRead(needs: Self.cardReadAhead, reseed: reseed) { return why }
        let cardWaited = catcher == "chargePoint" && heldLast
        if let why = clearOfPlannedReads(watch: expect["quietFor"] as? Double ?? 0, reseed: reseed) { return why }
        if waited || heldLast || cardWaited, !measured() { return "NOT TAPPED: after the wait for a planned read the card isn't as it was measured before it" }
        guard quietLog() else { return "NOT TAPPED: the card's own reads didn't end in 45 s" }   // measuring again can have opened Hearth
        let taken = blankTaps()
        if taken == -1 { return "NOT TAPPED: the catcher's count can't be read" }
        if catcher == "chargePoint", currentMarker != "placeholder" {   // measuring took its own time: the read may be due by now
            guard case .at(let due) = cardRead() else { return "NOT TAPPED: when ChargePoint's card reads next can't be read" }
            dueAtTap = due
            if !Self.clearOfRead(due: due, now: Date().timeIntervalSince1970, needs: Self.cardReadAtTap) {
                return again ? "NOT TAPPED, not run: ChargePoint's own read was due again right before the tap"
                    : expectCaught(&expect, waited: true, again: true, reseed: reseed, measured: measured)
            }
        }
        expect["noReads"] = true; expect["blankTaps"] = taken
        return nil
    }

    // MARK: - TRIAL: "Check again" brings the card's next read (off in every counted run)

    /// The sweep that runs, its rules, whether its card draws one "Check again", and whether its first empty tap was made: that one comes
    /// on an untouched card, so nothing is pressed before it (the worst leak of 2026-12-23 came there).
    private var sweep: (gid: String, rules: [[String: Any]])?
    private var sweepHasKey = false, emptyMade = false, emptyTaps = 0
    /// Whether the empty tap to come has had its one press, and the presses of this sweep.
    private var pressed = false, presses = 0
    private var pressing: Bool { config.trial.contains("press") && sweep != nil && catcher == "chargePoint" && currentMarker != "placeholder" }

    private func startSweep(gid: String, rules: [[String: Any]]) {
        sweep = (gid, rules); emptyMade = false; emptyTaps = 0; pressed = false; presses = 0; sweepHasKey = false; singleTaps = []; groupReads = 0; otherFaults = 0; placesBefore = nil
        if grouping { NSLog("TAPMATRIX TRIAL: %@ with far empty points in groups, for no record", gid) }
        guard pressing, let card = cardCache else { return }
        sweepHasKey = labels(in: card).filter { $0.isButton && $0.label == "Check again" }.count == 1
        NSLog("TAPMATRIX TRIAL: %@ with a press before an empty tap whose card is due, for no record", gid)
    }

    private func endSweep() {
        if pressing {
            awaitCatcherRead(now: true)
            NSLog("TAPMATRIX-PRESSES %@: %d empty taps, %d presses%@", sweep?.gid ?? "?", emptyTaps, presses, sweepHasKey ? "" : ", NO SINGLE KEY: today's rule")
        }
        sweep = nil
    }

    /// One read of the card or of the app for it: when it came, and whether the app asked (this key's action runs in the app's process).
    typealias Read = (at: Double, byApp: Bool)

    /// Why a press doesn't clear the way for an empty tap (pure, self-tested); nil: it caused a read, sent and opened nothing, no catcher took
    /// it, and the card's next read is a new one, asked for after the last read, more than `needs` seconds from `now`. `old`: the read that was
    /// due before the press; one by the card from then on may be that one. `asked`: when the new due time was read.
    static func pressFault(quiet: Bool, reads: [Read], tapped: Double, within: Double, old: Double, new: Double?, asked: Double, now: Double,
                           needs: Double, was: Int?, taken: Int?) -> String? {
        guard quiet else { return "the press sent or opened something, or the log can't be read" }
        guard let was, let taken, was >= 0, taken >= 0 else { return "the catcher's count can't be read" }
        guard was == taken else { return "the catcher took the press: \(was) → \(taken)" }
        guard let first = reads.first, let last = reads.last, first.at >= tapped else { return "no read after the press" }
        guard first.at - tapped <= within else { return String(format: "the first read came %.1f s after the press, at most %.1f are allowed", first.at - tapped, within) }
        guard first.byApp || first.at < old else { return "the first read may be the card's own, due at that time" }
        guard let new, new != old, new > last.at else { return "no new time for the card's next read" }
        guard asked >= last.at + 3 else { return "a read came less than 3 s before the new time was looked up" }
        guard new > now + needs else { return String(format: "the next read is due %.0f s from now", new - now) }
        return nil
    }

    /// Two looks a second apart at the card, and the ink of its "Checked" word: a waiting look dims it (pure, self-tested). Nil: drawn at rest.
    static func restFault(_ a: CardPicture?, _ b: CardPicture?, word: Double?, wordAtRest: Double?) -> String? {
        if let why = pictureDiffers(before: a, after: b) { return "the card still changes: \(why)" }
        guard let wordAtRest else { return nil }   // a card without that word
        guard let word else { return "the word Checked isn't drawn" }
        return abs(word - wordAtRest) <= wordAtRest * 0.15 ? nil : String(format: "the word Checked is drawn with %.0f of contrast, %.0f at rest", word, wordAtRest)
    }

    /// The lightest minus the darkest grey of a picture (pure, self-tested).
    static func contrast(_ p: CardPicture?) -> Double? {
        guard let p, !p.pixels.isEmpty else { return nil }
        var low = 255.0, high = 0.0
        for i in stride(from: 0, to: p.pixels.count - 3, by: 4) {
            let grey = (Double(p.pixels[i]) + Double(p.pixels[i + 1]) + Double(p.pixels[i + 2])) / 3
            low = min(low, grey); high = max(high, grey)
        }
        return high - low
    }

    private func plainPicture(_ rect: CGRect) -> CardPicture? {
        let image = XCUIScreen.main.screenshot().image, k = image.scale
        let px = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k).integral
        guard let crop = image.cgImage?.cropping(to: px) else { return nil }
        return Self.picture(crop, scale: k, origin: CGPoint(x: px.minX / k, y: px.minY / k), countdowns: [], working: [])
    }
    /// TRIAL, a line in the log and nothing else: do the same picture, labels, frame and snapshot mean the same places as at the text tap
    /// before? It comes before the last quiet and due-time check, reads only, and says its own seconds, to be taken off the tap's time.
    struct Mark: Equatable { let label: String, type: UInt, enabled: Bool, frame: CGRect }
    private var placesBefore: (items: [Item], card: CGRect, marks: [Mark], picture: CardPicture?, bare: CardPicture?)?
    private func notePlaces(_ now: [Item], card: CGRect) {
        guard !config.trial.isEmpty, sweep != nil else { return }
        let started = Date(), stamp = Self.stampTime(now), shot = XCUIScreen.main.screenshot().image, k = shot.scale
        let px = CGRect(x: card.minX * k, y: card.minY * k, width: card.width * k, height: card.height * k).integral, origin = CGPoint(x: px.minX / k, y: px.minY / k)
        let crop = shot.cgImage?.cropping(to: px)
        let picture = crop.flatMap { Self.picture($0, scale: k, origin: origin, countdowns: [], working: []) }
        let bare = stamp.flatMap { s in crop.flatMap { Self.picture($0, scale: k, origin: origin, countdowns: [s], working: []) } }
        var marks: [Mark] = []
        if let root = scopeFor(card).flatMap({ try? $0.snapshot() }) { Self.marks(root, into: &marks) }
        if let was = placesBefore {
            let said = { (why: String?) in why.map { "not the same (\($0))" } ?? "same" }
            NSLog("TAPMATRIX-PLACES %@: picture %@; without the stamp's time %@; labels %@; frame %@; snapshot %@; measured places: %@; the checks took %.1f s", sweep?.gid ?? "?",
                  said(Self.pictureDiffers(before: was.picture, after: picture)), said(Self.pictureDiffers(before: was.bare, after: bare)), Self.sameLabels(was.items, now) ? "same" : "not the same",
                  Self.sameFrame(was.card, card) ? "same" : "not the same", said(Self.marksDiffer(was.marks, marks)),
                  Self.movedPlaces(was.items, now).map { String(format: "%d of %d moved, the worst by %.1f pt", $0.moved, now.count, $0.worst) } ?? "not comparable", Date().timeIntervalSince(started))
        } else { NSLog("TAPMATRIX-PLACES %@: the first of this card; the checks took %.1f s", sweep?.gid ?? "?", Date().timeIntervalSince(started)) }
        placesBefore = (now, card, marks, picture, bare)
    }

    /// The time under "Checked", by its place: the nearest time to that word (pure, self-tested); nil: no such word or no time.
    static func stampTime(_ items: [Item]) -> CGRect? {
        guard let word = items.first(where: { !$0.isButton && $0.label.hasPrefix("Checked") }) else { return nil }
        if word.label.contains(":") { return word.frame }
        return items.filter { !$0.isButton && $0.label.range(of: "^[0-9]{1,2}:[0-9]{2}", options: .regularExpression) != nil }
            .min { hypot($0.frame.midX - word.frame.midX, $0.frame.midY - word.frame.midY) < hypot($1.frame.midX - word.frame.midX, $1.frame.midY - word.frame.midY) }?.frame
    }

    private static func marks(_ s: XCUIElementSnapshot, into out: inout [Mark]) {
        if !s.label.isEmpty { out.append(Mark(label: s.label, type: s.elementType.rawValue, enabled: s.isEnabled, frame: s.frame)) }
        for c in s.children { marks(c, into: &out) }
    }

    /// The first thing two snapshots of a card don't share (pure, self-tested); nil: the same labels, kinds, enabled flags and frames.
    static func marksDiffer(_ a: [Mark], _ b: [Mark]) -> String? {
        guard !a.isEmpty, a.count == b.count else { return "\(a.count) elements before, \(b.count) after" }
        for (x, y) in zip(a, b) {
            guard x.label == y.label, x.type == y.type else { return "'\(x.label)' became '\(y.label)'" }
            guard x.enabled == y.enabled else { return "'\(x.label)' enabled \(x.enabled) → \(y.enabled)" }
            guard x.frame == y.frame else { return "'\(x.label)' at another frame" }
        }
        return nil
    }

    static func sameLabels(_ a: [Item], _ b: [Item]) -> Bool { !a.isEmpty && a.count == b.count && zip(a, b).allSatisfy { $0 == $1 } }

    /// How many of the same labels are drawn at another place, and the largest difference of an edge (pure, self-tested); nil: not the same labels in the same order.
    static func movedPlaces(_ a: [Item], _ b: [Item]) -> (moved: Int, worst: CGFloat)? {
        guard sameLabels(a, b) else { return nil }
        let by = zip(a, b).map { x, y in [x.frame.minX - y.frame.minX, x.frame.minY - y.frame.minY, x.frame.maxX - y.frame.maxX, x.frame.maxY - y.frame.maxY].map(abs).max() ?? 0 }
        return (by.filter { $0 > 0 }.count, by.max() ?? 0)
    }
    private func checkedWord(_ card: CGRect) -> CGRect? { labels(in: card).first { !$0.isButton && $0.label.hasPrefix("Checked") }?.frame }

    // MARK: - TRIAL: empty points in groups (off in every counted run)

    private struct GroupPoint { let id: String, row: String, target: String, at: CGPoint, item: Item? }
    private var grouping: Bool { config.trial.contains("groups") && sweep != nil && catcher == "chargePoint" && currentMarker != "placeholder" }
    /// The texts this sweep has tapped alone, and how many of its groups failed because something was read inside them, and how many otherwise (a planted fault not counted).
    private var singleTaps: Set<String> = [], groupReads = 0, otherFaults = 0
    private func groupedAlready(row: String, label: String) -> Bool { singleTaps.contains("\(row) \(label)") }

    static let groupFar: CGFloat = 20, groupPace = 2.0, groupPaceLeast = 1.5, groupLongest = 20.0

    /// A spot picture's file: the case's whole id, never cut, so no two cases share one (pure, self-tested; test_cases.sh compares all ids).
    static func spotName(_ id: String, _ time: Int) -> String {
        "tapmatrix__spot__" + id.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression) + (time == 1 ? "" : "__\(time)") + ".png"
    }

    /// `image` with a cross around `at` (screen points) whose middle stays open, so the picture shows what lies under the point itself.
    static func marked(_ image: UIImage, at: CGPoint) -> Data? {
        guard image.size.width > 0, CGRect(origin: .zero, size: image.size).contains(at) else { return nil }
        let format = UIGraphicsImageRendererFormat(); format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).pngData { context in
            image.draw(at: .zero)
            UIColor.systemPink.setFill()
            for d in [CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 0, y: 1)] {
                context.fill(d.x != 0 ? CGRect(x: at.x + (d.x > 0 ? 4 : -14), y: at.y - 0.25, width: 10, height: 0.5) : CGRect(x: at.x - 0.25, y: at.y + (d.y > 0 ? 4 : -14), width: 0.5, height: 10))
            }
        }
    }

    /// At least `by` points from every rectangle (pure, self-tested).
    static func apart(_ p: CGPoint, from rects: [CGRect], by: CGFloat) -> Bool {
        rects.allSatisfy { r in hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) >= by }
    }

    /// What moves or can wait on the card, by its words: the stamp, every time or countdown, and all that runs ("…") (pure, self-tested).
    static func canMove(_ label: String) -> Bool {
        label.hasPrefix("Checked") || label.hasPrefix("Checking") || label.hasSuffix("…") || label.range(of: "[0-9]:[0-9][0-9]", options: .regularExpression) != nil
    }

    /// `n` points, sorted from left to right, in groups of 5 or 4 and each in an order where no two neighbours follow each other; what
    /// doesn't fill a group of 4 stays alone (pure, self-tested).
    static func groups(of n: Int) -> [[Int]] {
        guard n >= 4 else { return [] }
        let count = (1...max(1, n / 4)).max { min(n, $0 * 5) < min(n, $1 * 5) } ?? 1, used = min(n, count * 5)
        return (0..<count).map { g in
            let own = Array(stride(from: g, to: used, by: count))
            return (own.count == 5 ? [0, 2, 4, 1, 3] : [1, 3, 0, 2]).map { own[$0] }
        }
    }

    /// Why a group of empty taps fails (pure, self-tested); nil: every tap was the catcher's, nothing was sent, opened or read, and the card
    /// never changed. `changed`: each tap's own picture against the one before the group. `times`: each tap's own.
    static func groupFault(wrong: String?, onHome: Bool, readable: Bool, changed: [String?], same: Bool, reads: Int, was: Int?, taken: Int?, times: [Double], taps: Int,
                           ended: Double, due: Double?) -> String? {
        if let wrong { return wrong }
        guard onHome else { return "an app came to the front" }
        guard readable else { return "the log can't be read" }
        if let k = changed.firstIndex(where: { $0 != nil }) { return "the card changed after tap \(k + 1): \((changed[k]) ?? "")" }
        guard same else { return "the card's keys or texts changed" }
        guard reads == 0 else { return "READ IN THE GROUP: \(reads)" }
        guard times.count == taps, changed.count == taps else { return "\(times.count) taps and \(changed.count) pictures for \(taps) points" }
        guard let was, let taken, was >= 0, taken == was + taps else { return "the catcher took \((taken ?? -1) - (was ?? 0)) of \(taps) taps: \(was ?? -1) → \(taken ?? -1)" }
        guard zip(times, times.dropFirst()).allSatisfy({ $1 - $0 >= groupPaceLeast }) else { return "two taps came less than \(groupPaceLeast) s apart" }
        guard let first = times.first, ended - first <= groupLongest else { return "the group took longer than \(Int(groupLongest)) s" }
        guard let due, due > first + cardReadAhead else { return "the card's own read was due within \(Int(cardReadAhead)) s of the first tap" }
        return nil
    }

    /// The far ones of `points`, tapped in groups. For each point tapped so: whether its group passed; a point not named is tapped alone as ever.
    private func tapGroups(_ points: [GroupPoint], items: [Item], card f: CGRect, gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) -> [String: Bool] {
        let buttons = items.filter(\.isButton)
        guard let areas = Self.touchAreas(buttons, items: items, card: f) else { return [:] }
        let near = areas + items.filter { Self.canMove($0.label) }.map(\.frame)
        let far = points.filter { p in f.contains(p.at) && Self.apart(p.at, from: near, by: Self.groupFar) && p.item.map { !Self.canMove($0.label) } ?? true }
            .sorted { ($0.at.x, $0.at.y) < ($1.at.x, $1.at.y) }
        let groups = Self.groups(of: far.count)
        NSLog("TAPMATRIX-GROUPS %@: %d empty points left, %d of them far from every key and all that moves, %d in %d groups", gid, points.count, far.count, groups.map(\.count).reduce(0, +), groups.count)
        var out: [String: Bool] = [:]
        for (n, order) in groups.enumerated() {
            guard groupReads < 2 else { NSLog("TAPMATRIX-GROUPS %@: STOPPED, two groups had a read in them", gid); break }
            // Any other fault: no further group on this card; its points are tapped alone.
            guard otherFaults == 0 else { NSLog("TAPMATRIX-GROUPS %@: no further group after a failed one", gid); break }
            let own = order.map { far[$0] }
            guard let passed = tapGroup(own, number: n + 1, buttons: buttons, card: f, gid: gid, frame: frame, base: base, reseed: reseed) else { continue }
            own.forEach { out[$0.id] = passed }
        }
        return out
    }

    /// One group; nil: it wasn't tapped, and its points are tapped alone.
    private func tapGroup(_ own: [GroupPoint], number: Int, buttons: [Item], card f: CGRect, gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) -> Bool? {
        var expect: [String: Any] = ["outcome": "noop"]
        func notMade(_ why: String) -> Bool? { NSLog("TAPMATRIX-GROUP %@ %d NOT MADE: %@", gid, number, why); return nil }
        if let why = waitFirst(expect, reseed: reseed) { return notMade(why) }
        let waited = heldLast
        guard ensureBase(frame: frame, base: base, reseed: reseed) else { return notMade(baseFault ?? "base not shown") }
        if let overlay = systemOverlay() { return notMade("OVERLAY: \(overlay)") }
        operations = []
        if let why = expectCaught(&expect, waited: waited, reseed: reseed, measured: {
            let now = self.labels(in: frame())
            return self.ensureBase(frame: frame, base: base, reseed: reseed) && Self.sameFrame(frame(), f) && Self.stillThere(buttons, in: now)
                && own.allSatisfy { p in p.item.map { Self.stillThere([$0], in: now) } ?? Self.stillBlank(p.at, in: now) }
        }) { return notMade(why) }
        rehost(frame()); if let fault = rehostFault { rehostFault = nil; return notMade(fault) }
        let keys = liveKeys(in: frame()), sig = cardSignature(frame()), clocks = countdownFrames(frame()), seq = caseStart(), was = blankTaps()
        guard sig != nil, let clocks, let first = groupPicture(f, clocks: clocks, name: "group\(number)-0") else { return notMade("the card or its picture can't be read") }
        guard case .at(let due) = cardRead(), Self.clearOfRead(due: due, now: Date().timeIntervalSince1970, needs: Self.cardReadAhead) else { return notMade("the card's own read is due within 30 s") }
        let planted = config.trial.contains("planted") && number == 1 ? buttons.first { $0.label != "Check again" } : nil
        if let planted { NSLog("TAPMATRIX-PLANTED %@: tap 3 of group 1 goes to the key '%@'", gid, planted.label) }
        var times: [Double] = [], changed: [String?] = [], front = "springboard", begun: Date?
        for (k, p) in own.enumerated() {
            if let begun { Thread.sleep(until: max(begun.addingTimeInterval(Self.groupPace * Double(k)), lastTap.addingTimeInterval(Self.groupPaceLeast + 0.1))) }
            tap(k == 2 ? planted.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? p.at : p.at)
            if begun == nil { begun = lastTap }
            times.append(lastTap.timeIntervalSince1970)
            Thread.sleep(forTimeInterval: 0.3)
            changed.append(Self.pictureDiffers(before: first, after: groupPicture(f, clocks: clocks, name: "group\(number)-\(k + 1)")))
            front = frontmost()
            if front != "springboard" { break }
        }
        let ended = Date().timeIntervalSince1970
        // As long as every empty tap is listened to; the card's own read comes about 30 s after the first tap, later than this.
        while Date().timeIntervalSince1970 < (times.last ?? ended) + 5.2, front == "springboard" { Thread.sleep(forTimeInterval: 0.3); front = frontmost() }
        let log = stubLog(since: seq), taken = blankTaps()
        let same = front == "springboard" && keys == liveKeys(in: frame()) && sig == cardSignature(frame())
        if front == "springboard" { rehost(frame()) }
        let after = front == "springboard" ? Self.pictureDiffers(before: first, after: groupPicture(f, clocks: clocks, name: "group\(number)-end")) : nil
        if let after, changed.allSatisfy({ $0 == nil }), !changed.isEmpty { changed[changed.count - 1] = "at the end: \(after)" }
        let wrong = Self.wrongCommand(expect: expect, steps: [], tiles: nil, log: log)
        let fault = Self.groupFault(wrong: wrong, onHome: front == "springboard", readable: log.readable, changed: changed, same: same && rehostFault == nil, reads: log.reads, was: was, taken: taken,
                                    times: times, taps: own.count, ended: ended, due: due)
        rehostFault = nil
        let target = "group \(number) of \(own.count) empty points"
        let closed = verdictFault(gid: gid, row: "DISCOVERY", target: target, outcome: "noop", expect: expect, front: front, judged: log, last: log, seq: seq)
        let why = fault ?? closed
        if let why, planted == nil { if why.contains("READ IN THE GROUP") { groupReads += 1 } else { otherFaults += 1 } }
        emptyMade = true; emptyTaps += times.count
        if let begun { catcherRead = (seq, begun) }   // the read that is due comes 30 s after the first of them
        let said = "count \(was ?? -1) → \(taken ?? -1), reads \(log.reads), front \(front), tapped at " + times.map { String(format: "+%.1f", $0 - (times.first ?? 0)) }.joined(separator: " ")
            + String(format: ", due %.0f s after the first", (due ?? 0) - (times.first ?? 0)) + (planted.map { ", PLANTED: tap 3 on '\($0.label)'" } ?? "")
        NSLog("TAPMATRIX-GROUP %@ %d %@: %@", gid, number, why.map { "FAILED: " + $0 } ?? "passed", said)
        record(gid: gid, row: "DISCOVERY", target: target, pass: why == nil, detail: (why.map { "\($0); " } ?? "") + said, outcome: "noop", facts: facts(tapped: true, front: front, screen: nil, log: log, fault: why))
        for (k, p) in own.enumerated() {
            record(gid: gid, row: p.row, target: p.target, pass: why == nil, detail: "in group \(number), position \(k + 1) at (\(Int(p.at.x - f.minX)),\(Int(p.at.y - f.minY))); " + (why.map { "its group failed: \($0); " } ?? "") + said,
                   outcome: "noop", facts: facts(tapped: k < times.count, front: front, screen: nil, log: log, fault: why))
        }
        restore(gid: gid, frame: frame, base: base, reseed: reseed)
        return why == nil
    }

    /// The card now, kept as evidence, with the countdowns' places left out of a comparison.
    private func groupPicture(_ card: CGRect, clocks: [CGRect], name: String) -> CardPicture? {
        let shot = XCUIScreen.main.screenshot(), image = shot.image, k = image.scale
        do { try shot.pngRepresentation.write(to: Render.outputDir.appendingPathComponent("tapmatrix__\(Self.slug(sweep?.gid ?? "sweep"))__\(name).png")) }
        catch { NSLog("TAPMATRIX %@", "a group's picture wasn't saved: \(error)"); return nil }
        let px = CGRect(x: card.minX * k, y: card.minY * k, width: card.width * k, height: card.height * k).integral
        guard let crop = image.cgImage?.cropping(to: px) else { return nil }
        return Self.picture(crop, scale: k, origin: CGPoint(x: px.minX / k, y: px.minY / k), countdowns: clocks, working: [])
    }

    /// The one press before an empty tap: judged as the key it is, with its own row. The fault, or nil; no second try, and Hearth is never
    /// opened to save it. Everything about the card is measured again by the caller.
    private func pressForRead(due old: Double, needs: Double) -> String? {
        guard !pressed else { return "NOT TAPPED, not run: the card's own read is due again after the one press before this tap" }
        pressed = true
        guard let gid = sweep?.gid, let card = cardCache,
              let row = sweep?.rules.first(where: { $0["type"] as? String == "button" && "Check again".range(of: $0["match"] as? String ?? "$^", options: .regularExpression) != nil })?["row"] as? String
        else { return "NOT TAPPED: no card or no row for its Check again" }
        catcherRead = nil   // the read it waited for is judged below: it is no answer to the press
        guard quietLog() else { return "NOT TAPPED: the card's own reads didn't end in 45 s" }
        let atRest = checkedWord(card).flatMap { Self.contrast(plainPicture($0)) }, was = blankTaps()
        guard let key = waitLiveButton("Check again", in: card, timeout: 4) else { return "NOT TAPPED: Check again isn't drawn as a key" }
        presses += 1
        let target = "button Check again, press \(presses) before an empty tap", seq = caseStart()
        tap(CGPoint(x: key.frame.midX, y: key.frame.midY))
        let tapped = lastTap.timeIntervalSince1970, within = 5.2   // as long as `judge` listens to every tap on this key: 4 s, then 1.2 s more
        var log = stubLog(since: seq), front = frontmost()
        while Date().timeIntervalSince1970 < tapped + within, front == "springboard" { Thread.sleep(forTimeInterval: 0.3); log = stubLog(since: seq); front = frontmost() }
        var new: Double?, asked = 0.0
        if !log.readTimes.isEmpty, front == "springboard" {   // the draw after the last read writes the next time
            while Date().timeIntervalSince1970 < tapped + Self.catcherReadLimit {
                Thread.sleep(forTimeInterval: 1)
                guard quietLog() else { break }
                asked = Date().timeIntervalSince1970
                if case .at(let next?) = cardRead(), next != old { new = next; break }
            }
        }
        log = stubLog(since: seq); front = frontmost()
        let reads = log.readTimes, taken = blankTaps(), now = Date().timeIntervalSince1970
        let fault = Self.pressFault(quiet: Self.readsPass(front: front, judged: log) || (reads.isEmpty && Self.isQuiet(front: front, log)), reads: reads, tapped: tapped, within: within,
                                    old: old, new: new, asked: asked, now: now, needs: needs, was: was, taken: taken)
        let closed = verdictFault(gid: gid, row: row, target: target, outcome: "reads", expect: ["outcome": "reads"], front: front, judged: log, last: log, seq: seq)
        let said = String(format: "tap %.1f, first read %@, last read %@, due before %.1f, after %@, count %@ → %@", tapped,
                          reads.first.map { String(format: "%.1f s later by the %@", $0.at - tapped, $0.byApp ? "app" : "card") } ?? "none",
                          reads.last.map { String(format: "%.1f s later", $0.at - tapped) } ?? "none", old, new.map { String(format: "%.1f", $0) } ?? "none",
                          was.map(String.init) ?? "?", taken.map(String.init) ?? "?")
        let why = fault ?? closed
        NSLog("TAPMATRIX-PRESS %@", said + (why.map { "; FAILED: \($0)" } ?? ""))
        record(gid: gid, row: row, target: target, pass: why == nil, detail: (why.map { "\($0); " } ?? "") + said, outcome: "reads",
               facts: facts(tapped: true, front: front, screen: nil, log: log, fault: why))
        if let why { return "NOT TAPPED, not run: the press on Check again before it failed: \(why)" }
        rehost(card)   // a Home Screen can hold an old picture
        let a = plainPicture(card); Thread.sleep(forTimeInterval: 1)
        let b = plainPicture(card), word = checkedWord(card).flatMap { Self.contrast(plainPicture($0)) }
        if labels(in: card).contains(where: { $0.label.hasSuffix("…") }) { return "NOT TAPPED, not run: the card says that something runs after the press" }
        return Self.restFault(a, b, word: word, wordAtRest: atRest).map { "NOT TAPPED, not run: after the press \($0)" }
    }

    /// A tap ChargePoint's catcher took: its card's own read is still to come. The placeholder entry never reads.
    private func noteCaught(_ landed: (Int, Int)?, seq: Int) {
        if landed != nil { emptyMade = true; emptyTaps += 1 }
        guard catcher == "chargePoint", currentMarker != "placeholder", let landed, landed.1 > landed.0 else { return }
        catcherRead = (seq, lastTap)
        var after: Double?
        if case .at(let due) = cardRead() { after = due }
        let said = { (due: Double?) in due.map { String(format: "%.1f", $0) } ?? "none" }
        NSLog("TAPMATRIX-EMPTY tap %.1f, card due before %@, after %@, launches %d of %d", lastTap.timeIntervalSince1970, said(dueAtTap), said(after),
              launches, Render.maxLaunchesPerTest)
        dueAtTap = nil   // a tap that never asked mustn't show an earlier one's
    }

    /// Before the next tap: that read is over, or 35 s have passed since the tap. It is never excused, only waited for.
    private func awaitCatcherRead(now: Bool = false) {
        guard let due = catcherRead else { return }
        if pressing, sweepHasKey, !now { return }   // a press before the next empty tap answers it; before a key, or at the sweep's end, it is waited for
        catcherRead = nil
        while !Self.catcherReadOver(widgetReads: stubLog(since: due.from).cardReads, waited: Date().timeIntervalSince(due.tapped)) {
            Thread.sleep(forTimeInterval: 1)
        }
        NSLog("TAPMATRIX-REREAD %@ after %.1f s, the card's own reads since: %d", currentCase ?? "-", Date().timeIntervalSince(due.tapped), stubLog(since: due.from).cardReads)
    }

    /// Pure, self-tested.
    static func catcherReadOver(widgetReads: Int, waited: TimeInterval) -> Bool { widgetReads > 0 || waited >= catcherReadLimit }

    /// Nothing was read in the whole time watched after a tap on nothing (pure, self-tested); an unreadable log proves nothing.
    static func staysQuiet(reads: Int, readable: Bool) -> Bool { readable && reads == 0 }

    /// What a tap that must reach no key left behind (pure, self-tested): no read when none may follow, and the
    /// catcher's count up by exactly one (`was` nil: this build's card has none).
    static func caught(reads: Int, noReads: Bool, was: Int?, now: Int?) -> Bool {
        !(noReads && reads > 0) && (was == nil || now == was.map { $0 + 1 })
    }

    /// How many taps the card's catcher has taken (`widget.blankTaps`, #290), read by the stub from the Simulator's
    /// App Group; nil: this build has no catcher. -1: it has, and the count can't be read.
    /// This method's own mark: under it the stub keeps where the App Group is, and never for the next method.
    private var methodMark = UUID().uuidString
    private func blankTaps() -> Int? {
        guard let kind = catcher else { return nil }
        guard let answer = stubGet("/_stub/blank-taps?card=\(kind)&method=\(methodMark)") else { return -1 }
        guard let count = answer[kind] as? Int else { return answer[kind] is NSNull ? nil : -1 }
        return count
    }

    private func nearTap(_ t: NearTap, gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) {
        if skipped(gid: gid, row: t.row, target: t.target) { return }
        func fault(_ why: String) { record(gid: gid, row: t.row, target: t.target, pass: false, detail: "HARNESS FAULT: \(why)") }
        guard launches + Self.nearLaunchReserve <= Render.maxLaunchesPerTest else {
            return fault("not tapped: the method's launches are used up; run this group's sides on their own")
        }
        guard ensureBase(frame: frame, base: base, reseed: reseed) else { return fault(baseFault ?? "base not shown") }
        if let overlay = systemOverlay() { return fault("OVERLAY: \(overlay)") }
        let noop = t.expect["outcome"] as? String == "noop"
        if noop {   // held here, before anything is measured
            if let why = clearOfPlannedReads(watch: PlannedReads.ahead + (t.expect["quietFor"] as? Double ?? 0), reseed: reseed) { return fault(why) }
            if heldLast, !ensureBase(frame: frame, base: base, reseed: reseed) { return fault(baseFault ?? "base not shown") }
        } else {
            guard quietLog() else { return fault("NOT TAPPED: the card's own reads didn't end in 45 s") }
        }
        // The key is where it was when the point was chosen: else the tap would be beside nothing, or on it.
        // A tile whose command ran can say "Turning off…" for more than 20 s: it gets up to 90 to settle.
        func inPlace(_ now: CGRect) -> Bool {
            labels(in: now).contains { i in
                i.isButton == t.key.isButton && i.label == t.key.label && Self.sameFrame(i.frame.offsetBy(dx: -now.minX, dy: -now.minY), t.keyAt) }
        }
        let until = Date().addingTimeInterval(Self.nearSettle)
        var now = frame()
        while !inPlace(now), Date() < until { Thread.sleep(forTimeInterval: 2); now = frame() }
        guard inPlace(now) else {
            return fault("NOT TAPPED: '\(t.key.label)' isn't where it was: \(labelDump(now))")
        }
        // Only a tap inside a key may send: its own command (what the alarm's reset then finds expected).
        operations = [t.expect["service"] as? String].compactMap { $0 }
        var expect = t.expect
        if noop {
            if let why = expectCaught(&expect, reseed: reseed, measured: { self.ensureBase(frame: frame, base: base, reseed: reseed) && inPlace(frame()) }) { return fault(why) }
        }
        let before = noop ? freshBodyHash(frame()) : bodyHash(frame())
        if noop { keysBefore = liveKeys(in: frame()); sigBefore = cardSignature(frame()) }
        let f = frame(), seq = caseStart()
        tap(CGPoint(x: f.minX + t.offset.dx, y: f.minY + t.offset.dy))
        judge(gid: gid, row: t.row, target: t.target, expect: expect, seq: seq, before: before, frame: frame)
        restore(gid: gid, frame: frame, base: base, reseed: reseed)
    }

    /// Every one of `items` is drawn where it was, and says the same ("": whatever it says, a clock). An unread card has none. Pure, self-tested.
    static func stillThere(_ items: [Item], in now: [Item]) -> Bool {
        !now.isEmpty && items.allSatisfy { i in now.contains { $0.isButton == i.isButton && (i.label.isEmpty || $0.label == i.label) && sameFrame($0.frame, i.frame) } }
    }

    /// Nothing the card draws is at `p`, or within the 8 pt `blankPoints` keeps. An unread card proves nothing. Pure, self-tested.
    static func stillBlank(_ p: CGPoint, in now: [Item]) -> Bool { !now.isEmpty && !now.contains { $0.frame.insetBy(dx: -8, dy: -8).contains(p) } }

    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    private static func brief(_ r: CGRect) -> String {
        String(format: "(%.1f,%.1f %.1f×%.1f)", r.minX, r.minY, r.width, r.height)
    }

    private func matches(_ rule: [String: Any], item: Item, zone: String) -> Bool {
        if rule["blank"] as? Bool == true || rule["edge"] as? Bool == true { return false }
        if let type = rule["type"] as? String, type != (item.isButton ? "button" : "text") { return false }
        if let z = rule["zone"] as? String, z != zone { return false }
        if let pattern = rule["match"] as? String {
            return item.label.range(of: pattern, options: .regularExpression) != nil
        }
        return true
    }

    /// Up to six points on the card that hit no element (inflated by 8 pt), spread over a 6 × 4 grid.
    private func blankPoints(in f: CGRect, items: [Item]) -> [CGPoint] {
        var points: [CGPoint] = []
        for row in 0..<4 {
            for col in 0..<6 {
                let p = CGPoint(x: f.minX + f.width * (CGFloat(col) + 0.5) / 6, y: f.minY + f.height * (CGFloat(row) + 0.5) / 4)
                if !items.contains(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(p) }) { points.append(p) }
            }
        }
        guard points.count > 6 else { return points }
        let stride = Double(points.count) / 6
        return (0..<6).map { points[Int(Double($0) * stride)] }
    }

    // MARK: - A tap on nothing once the card's own read is overdue (#290, 2cb179a6)

    /// What two taps on nothing did, the first on an overdue card, the second right after its read (pure, self-tested). `reads`: when the card
    /// read, from just before the first tap; `tapping` and `tapped`: around that tap; `kept`: how often the app's log says that a tap's reload
    /// drew the kept card; `caught`: how many taps the catcher took. "lost": iOS made the card's own read first and no tap read after it, so nothing
    /// was shown. A read more than that one is a tap's, and a failure.
    enum Overdue: Equatable { case pass, lost, fail(String) }
    static func overdue(reads: [Double], tapping: Double, tapped: Double, kept: Int?, caught: Int) -> Overdue {
        if caught != 2 { return .fail("the catcher took \(caught) of the 2 taps") }
        guard let kept else { return .fail("the app's log couldn't be read") }
        if reads.count == 1, reads[0] < tapping && kept >= 1 || reads[0] < tapped && kept == 2 { return .lost }
        if let first = reads.first, first < tapping { return .fail("iOS read the card before the first tap, and then \(reads.count - 1) reads and \(kept) kept draws for the two taps") }
        if reads.count != 1 { return .fail("\(reads.count) reads for the two taps, one is right") }
        if reads[0] - tapped > 6 { return .fail(String(format: "the read came %.1f s after the tap", reads[0] - tapped)) }
        return kept == 1 ? .pass : .fail("\(kept) of the 2 taps drew the kept card, the second alone may")
    }

    /// Whether a card's extension took over the time the test set (pure, self-tested), from the stub's answer: the value is gone, or still there.
    /// Anything else, no answer too, says nothing.
    enum TakenOver: Equatable { case taken, left, unreadable }
    static func takenOver(_ answer: [String: Any]?) -> TakenOver {
        switch answer?["due"] {
        case is NSNull: .taken
        case is Double: .left
        default: .unreadable
        }
    }

    /// The time the test set for `widget` is gone, looked at again after it was removed.
    private func dueRemoved(_ widget: String) -> Bool {
        let path = "/_stub/card-due?widget=" + widget.replacingOccurrences(of: "|", with: "%7C")
        if Self.takenOver(stubGet(path)) == .taken { return true }
        stubPost("/_stub/card-due", ["clear": true, "widget": widget])
        return Self.takenOver(stubGet(path)) == .taken
    }

    /// When the card itself read, of these entries: `own` matches the path and the template of its own request.
    private func ownReads(_ log: StubLog, own: String) -> [Double] {
        log.entries.compactMap { e in
            guard ((e["headers"] as? [String: Any])?["User-Agent"] as? String)?.contains("HearthWidgets") == true, let t = e["t"] as? Double, let path = e["path"] as? String,
                  "\(path) \((e["body"] as? [String: Any])?["template"] as? String ?? "")".range(of: own, options: .regularExpression) != nil else { return nil }
            return t
        }
    }

    /// The card made overdue on purpose, then an empty part of it tapped, and again as soon as its read is in the log.
    /// - ChargePoint: its next read's time in the App Group is set a minute back.
    /// - Lights keeps that time in its extension's memory: `widget` names the card, and its extension takes the time over at the tap (`WidgetDueSeam`,
    ///   DEBUG). Not taken: nothing was kept, so that tap had to read and shows nothing; the attempt is lost.
    private func judgeOverdue(_ made: [String: Any], gid: String, row: String, expect: [String: Any], seq: Int, frame: () -> CGRect, reseed: () -> Void) {
        let target = describe(made), outcome = "noop", own = made["own"] as? String ?? "$^", said = made["said"] as? [String] ?? ["", ""]
        func fault(_ why: String) { record(gid: gid, row: row, target: target, pass: false, detail: "HARNESS FAULT: \(why)") }
        let widget = made["widget"] as? String, query = widget.map { "?widget=" + $0.replacingOccurrences(of: "|", with: "%7C") } ?? ""
        // On every way out: a later case on this Simulator would take the time over and read once more than it should.
        defer { if let widget, !dueRemoved(widget) { fault("the time set by the test couldn't be removed, a later Lights case may read once too often") } }
        var seq = seq, lost = 0, unjudged: Int?   // from where nothing has judged yet what an attempt still sent
        while lost < 4 {
            if lost > 0 {
                reseed()
                if let from = unjudged {
                    _ = mark(since: from, step: [:])
                    if let setupFault { return fault("after an attempt on a card that had kept nothing: \(setupFault)") }
                }
                unjudged = nil; seq = caseStart()
            }
            let f = frame(), p = CGPoint(x: f.minX + f.width * (made["x"] as? Double ?? 0.5), y: f.minY + f.height * (made["y"] as? Double ?? 0.5))
            if let hit = liveElement(at: p, in: f) { return fault("the point is on \(hit), not on an empty part") }
            guard quietLog() else { return fault("NOT TAPPED: the card's own reads didn't end in 45 s") }
            guard let was = blankTaps(), was != -1 else { return fault("NOT TAPPED: the catcher's count can't be read") }
            guard stubPost("/_stub/card-due", widget.map { ["ago": 60, "widget": $0] } ?? ["ago": 60]),
                  let due = stubGet("/_stub/card-due" + query)?["due"] as? Double, due < Date().timeIntervalSince1970 - 30 else {
                return fault("NOT TAPPED: the time of the card's next read couldn't be set")
            }
            seq = mark(since: seq, step: [:])
            let tapping = Date().timeIntervalSince1970
            tap(p)
            let tapped = Date().timeIntervalSince1970
            while ownReads(stubLog(since: seq), own: own).isEmpty, Date().timeIntervalSince1970 < tapped + 6 { Thread.sleep(forTimeInterval: 0.2) }
            if let widget {
                // Taken over before that read, or never: nothing was kept (iOS had ended the extension), so that tap had to read. The value goes
                // before a second tap or a later case could meet it, and what the attempt sent is judged all the same.
                let took = Self.takenOver(stubGet("/_stub/card-due" + query))
                if took == .unreadable { return fault("whether the card took the time over can't be read") }
                if took == .left {
                    guard dueRemoved(widget) else { return }   // said on the way out
                    guard frontmost() == "springboard", cardShowing() else {
                        record(gid: gid, row: row, target: target, pass: false, detail: "the first tap on nothing left the card"); return
                    }
                    unjudged = mark(since: seq, step: [:])
                    if let setupFault { return fault(setupFault) }
                    lost += 1; NSLog("TAPMATRIX-OVERDUE %@: the card had kept nothing, attempt %d", gid, lost); continue
                }
            }
            // The second tap once that read is drawn: during it, it would only join or repeat it.
            if widget != nil { Thread.sleep(forTimeInterval: 2) } else {
                while Date().timeIntervalSince1970 < tapped + 8, (stubGet("/_stub/card-due")?["due"] as? Double ?? 0) < tapping { Thread.sleep(forTimeInterval: 0.2) }
            }
            let again = Date().timeIntervalSince1970
            tap(p)
            Thread.sleep(forTimeInterval: 8)
            let front = frontmost(), log = stubLog(since: seq), now = blankTaps() ?? -1
            let lines = stubGet("/_stub/app-log?category=\(said[0])&since=\(tapping)")?["lines"] as? [[String: Any]]
            let kept = lines?.filter { ($0["text"] as? String)?.contains(said[1]) == true }.count
            let onHome = cardShowing(), last = provenLog(since: seq), reads = ownReads(last, own: own)
            let verdict = Self.overdue(reads: reads, tapping: tapping, tapped: tapped, kept: kept, caught: now - was)
            let sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect, front: front, judged: log, last: last, seq: seq)
            let quiet = front == "springboard" && log.readable && log.commands.isEmpty && log.services.isEmpty && log.opens.isEmpty
            if verdict == .lost, sealed == nil, quiet, onHome { lost += 1; NSLog("TAPMATRIX-OVERDUE %@: iOS read the card first, attempt %d", gid, lost); continue }
            var why: String?
            if case .fail(let fault) = verdict { why = fault }
            var pass = verdict == .pass && quiet && onHome
            if sealed != nil { pass = false }
            let detail = String(format: "front=%@ onHome=%@ sent=%@ opens=%@ own reads %@ s after the first tap, second tap %.1f s after it", front, "\(onHome)", "\(log.commands.map { $0.0 } + log.services)", "\(log.opens)",
                                "\(reads.map { String(format: "%.1f", $0 - tapped) })", again - tapped)
                + ", kept draws \(kept.map(String.init) ?? "unread"), taken by the catcher \(was) → \(now), attempts lost \(lost)" + ", the overdue time was set by the test: this shows what the app does with it, not that iOS holds a read back" + (why.map { ": \($0)" } ?? "") + (sealed.map { " " + $0 } ?? "")
            record(gid: gid, row: row, target: target, pass: pass, detail: detail, outcome: outcome, facts: facts(tapped: true, front: front, screen: nil, log: last, fault: Self.harnessFault(sealed, last)))
            if !pass { Render.shot("tapmatrix__\(gid)__\(row)__overdue", group: "tap-matrix", reached: "\(gid) \(target)", shows: detail, source: "SpringBoard") }
            return
        }
        fault("NOT TAPPED, not run: iOS read the card first, or it had kept nothing, in all 4 attempts")
    }

    // MARK: - A tile that takes no tap between live ones (#304)

    /// The seed of the widget group that runs, for a judge that opens Hearth in its own way.
    private var placedSeed: [String: Any] = [:]

    /// One round of taps on a tile that takes none (pure, self-tested). `taps`: when each began and ended; `end`: when the tile may be a key again
    /// (nil: it never is, 0: not known); `live`: its neighbours were keys; `sent`: the entities commanded and when; `caught`: how many taps
    /// the catcher took; `back`: when the tile was first seen as a key. A neighbour's command, or its own before `end`, is a failure whatever
    /// else was off: only a round with neither can be lost and made again.
    enum Round: Equatable { case held, lost(String), fail(String) }
    static func round(taps: [(began: Double, ended: Double)], end: Double?, live: Bool, sent: [(entity: String, at: Double)], own: String, caught: Int, back: Double?) -> Round {
        let others = sent.map(\.entity).filter { $0 != own }
        guard others.isEmpty else { return .fail("ANOTHER DEVICE RAN: \(others)") }
        guard !taps.isEmpty else { return .fail("no tap was made") }
        if let first = sent.map(\.at).min(), first < end ?? .infinity { return .fail("IT RAN while it takes no tap") }
        // Seen by polling and drawn by iOS: later than its time, never before it.
        if let end, let back, back < end - 0.3 { return .fail(String(format: "A KEY AGAIN %.1f s before its time", end - back)) }
        if !live { return .lost("its neighbours weren't all live") }
        if let end, let late = taps.map(\.ended).max(), late > end { return .lost(String(format: "a tap ended %.1f s after the wait", late - end)) }
        guard sent.isEmpty else { return .fail("IT RAN though every tap was in its wait") }
        guard caught == taps.count else { return .fail("LANDING NOT SEEN: the catcher took \(caught) of \(taps.count) taps") }
        return end != nil && back == nil ? .fail("NO KEY AGAIN within 40 s") : .held
    }

    /// The tiles of `others` that share a side with `r`, as they are drawn (pure, self-tested).
    static func besides(_ r: CGRect, _ others: [String: CGRect]) -> [String: String] {
        var sides: [String: String] = [:]
        for (name, o) in others {
            let level = min(r.maxY, o.maxY) - max(r.minY, o.minY) > r.height / 2, over = min(r.maxX, o.maxX) - max(r.minX, o.minX) > r.width / 2
            if level { sides[o.midX < r.midX ? "left" : "right"] = name } else if over { sides[o.midY < r.midY ? "top" : "bottom"] = name }
        }
        return sides
    }

    /// Where a round taps, in the tile: just inside its edges, `inset` as every edge tap.
    static func tilePoint(_ name: String, in r: CGRect) -> CGPoint? {
        let i = NearPoints.inset
        switch name {
        case "middle": return CGPoint(x: r.midX, y: r.midY)
        case "left": return CGPoint(x: r.minX + i, y: r.midY)
        case "right": return CGPoint(x: r.maxX - i, y: r.midY)
        case "top": return CGPoint(x: r.midX, y: r.minY + i)
        case "bottom": return CGPoint(x: r.midX, y: r.maxY - i)
        case "left-high": return CGPoint(x: r.minX + i, y: r.minY + r.height / 4)
        case "top-left": return CGPoint(x: r.minX + r.width / 4, y: r.minY + i)
        default: return nil
        }
    }

    /// Hearth opened with three favourites, the fourth added while it is in front (`-tapMatrixFourthTile`), then the Home Screen. False: not added.
    /// `since`: the case's own place in the log; what this opening sends stays in it, to be judged.
    private func threeThenFour(since seq: Int) -> Bool {
        func added() -> Int { stubLog(since: seq).entries.filter { ($0["event"] as? [String: Any])?["favourites"] as? String == "4" }.count }
        let before = added()
        guard postStage(placedSeed) else { return false }
        let app = launch(["-tapMatrixStub", config.stub.absoluteString] + (placedSeed["args"] as? [String] ?? []), appearance: .dark, demoHouse: false)
        answerHearthPermissions(wait: 0)
        let until = Date().addingTimeInterval(45)
        var done = false
        while !done, Date() < until {
            Thread.sleep(forTimeInterval: 0.5)
            done = added() > before
        }
        app.terminate()
        answerHearthPermissions(wait: 1.5)
        home()
        return done
    }

    /// The tile `made["tile"]` while it takes no tap, in rounds (review of #304, a86612): each round's few taps, then the controls, the same tap on
    /// the tile (when it is a key again) and one on each neighbour, which must each run that device alone.
    /// - `waits`: it has just come back, and waits 3 s from its card's timeline (`tile-cards`). A tap after them counts for nothing, but a neighbour's
    ///   command is always a failure. At most four tries a round.
    /// - otherwise it takes no tap at all ("Unavailable"): one round, no hurry.
    private func judgeMoved(_ made: [String: Any], gid: String, row: String, expect: [String: Any], seq: Int, frame: () -> CGRect) {
        let target = describe(made), outcome = "noop", tile = made["tile"] as? String ?? "?", beside = made["beside"] as? [String] ?? [], waits = made["waits"] as? Bool == true
        let rounds = made["rounds"] as? [[String]] ?? [], ids = made["ids"] as? [String: String] ?? [:], size = widgetFamily == "large" ? "systemLarge" : "systemMedium"
        var notes: [String] = []   // every round, the lost ones too
        func fault(_ why: String) { record(gid: gid, row: row, target: target, pass: false, detail: "HARNESS FAULT: \(why)" + (notes.isEmpty ? "" : " (\(notes.joined(separator: "; ")))")) }
        guard let own = ids[tile], let sides = made["sides"] as? [String: String], !sides.isEmpty, !beside.isEmpty, beside.allSatisfy({ ids[$0] != nil }), !rounds.isEmpty else { return fault("the case names no device") }
        let named = { (name: String) in NSPredicate(format: "label BEGINSWITH %@", name + ", ") }
        var seq = seq, failed: String?, known: CGRect?
        rounds: for (n, points) in rounds.enumerated() {
            var tries = 0
            while true {
                guard tries < 4, !waits || launches < Render.maxLaunchesPerTest else { return fault("NOT PROVEN, not run: round \(n + 1) of \(rounds.count) after \(tries) tries") }
                tries += 1
                if waits {
                    guard threeThenFour(since: seq) else { return fault("NOT TAPPED: the fourth favourite wasn't added") }
                    if findWidget(marker: currentMarker ?? "") != nil { rebaselineHome() }
                }
                let f = frame()
                guard let scope = scopeFor(f) else { return fault("NOT TAPPED: the card isn't found") }
                let any = scope.descendants(matching: .any).matching(named(tile)), keyed = scope.buttons.matching(named(tile))
                let lit = scope.buttons.matching(NSCompoundPredicate(orPredicateWithSubpredicates: beside.map(named)))
                if waits, any.count > 0 { notes.append("round \(n + 1): the tile was there before ↻"); continue }
                guard quietLog() else { return fault("NOT TAPPED: the card's own reads didn't end in 45 s") }
                guard let was = Self.countBefore(blankTaps()) else { return fault("NOT TAPPED: the catcher's count can't be read") }
                seq = mark(since: seq, step: ["sent": ["checkPlugs"]])   // Hearth's own look at the plugs as it opened
                if let setupFault { return fault(setupFault) }
                if waits {
                    guard let again = button("Check again", in: f, nth: 0), again.tap() else { return fault("NOT TAPPED: no ↻") }
                }
                let asked = Date()
                while any.count == 0, Date().timeIntervalSince(asked) < 20 { Thread.sleep(forTimeInterval: 0.05) }
                guard any.count > 0 else { return fault("NOT TAPPED: the tile wasn't drawn within 20 s of ↻") }
                // Its place is the same each time it comes back, so only the first round asks for it.
                let r = known ?? any.firstMatch.frame; known = r
                var back: Double? = keyed.count > 0 ? Date().timeIntervalSince1970 : nil
                let live = lit.count == beside.count   // before the first tap: later, neighbours that had waited too could be keys again
                let picture = XCUIScreen.main.screenshot()   // the tile in its place, just before the taps; written once they are made
                var taps: [(began: Double, ended: Double)] = []
                for name in points {
                    guard let p = Self.tilePoint(name, in: r) else { return fault("no point '\(name)'") }
                    let began = Date().timeIntervalSince1970
                    tap(p)
                    taps.append((began, Date().timeIntervalSince1970))
                    guard !waits else { continue }
                    // No hurry here: each tap's own count and commands are read before the next, so a wrong one has its point.
                    Thread.sleep(forTimeInterval: Self.sendWait)
                    let took = (blankTaps() ?? -1) - was, ran = stubLog(since: seq).calls
                    notes.append("\(name) (\(Int(p.x)), \(Int(p.y))): caught \(took - taps.count + 1), sent \(ran)")
                    if took != taps.count || !ran.isEmpty { break }
                }
                do { try picture.pngRepresentation.write(to: Render.outputDir.appendingPathComponent("tapmatrix__\(Self.slug(gid))__round-\(n + 1)-\(tries).png")) }
                catch { return fault("the picture before the taps wasn't saved: \(error)") }
                while waits, back == nil, Date().timeIntervalSince(asked) < 40 { if keyed.count > 0 { back = Date().timeIntervalSince1970 } else { Thread.sleep(forTimeInterval: 0.1) } }
                // Watched as long after the last tap as every other tap that must send nothing.
                Thread.sleep(forTimeInterval: max(0, Self.lastListen(longest: 0) - (Date().timeIntervalSince1970 - (taps.last?.ended ?? 0))))
                guard quietLog() else { return fault("the log wasn't quiet 45 s after the taps") }
                var end: Double?
                if waits {
                    let card = stubGet("/_stub/tile-card?size=\(size)")
                    guard let from = card?["from"] as? Double else { return fault("the card's record can't be read: \(card?["error"] as? String ?? "no answer")") }
                    end = from + 3
                    if card?["before"] as? Int != beside.count + 1 || (card?["tiles"] as? [String])?.last != own { end = 0 }   // every tile may have waited: no tap counts
                }
                let log = stubLog(since: seq), front = frontmost(), caught = (blankTaps() ?? -1) - was
                let sent = zip(log.calls, log.serviceTimes).map { (entity: $0["entity"] as? String ?? "?", at: $1) }
                guard log.readable else { return fault("the stub's log couldn't be read") }
                var said = Self.round(taps: taps, end: end, live: live, sent: sent, own: own, caught: caught, back: back)
                if front != "springboard" || !log.opens.isEmpty { said = .fail("Hearth or a link was opened: front=\(front) opens=\(log.opens)") }
                let left = end.map { e in taps.map { String(format: "%.1f", e - $0.ended) } } ?? []
                let line = "round \(n + 1) \(points) try \(tries): \(said), sent \(log.calls), caught \(caught), s left after each tap \(left)" + (back.flatMap { b in end.map { String(format: ", a key again %.1f s after its time", b - $0) } } ?? "")
                NSLog("TAPMATRIX-MOVED %@ %@", gid, line); notes.append(line)
                if case .fail(let why) = said {
                    failed = failed ?? "round \(n + 1): \(why)"
                    // The proof on an app with a planted fault wants every round's own answer; anywhere else the first failure ends it.
                    guard made["everyRound"] as? Bool == true else { break rounds }
                }
                seq = mark(since: seq, step: ["sent": ["checkPlugs"] + log.services])   // judged just now, each by its device
                if let setupFault { return fault(setupFault) }
                if case .lost = said { continue }
                if case .fail = said { home(); break }
                // Its place and its neighbours, from the frames drawn now: a point beside another tile would prove nothing about these.
                let drawn = Dictionary(uniqueKeysWithValues: beside.map { ($0, scope.descendants(matching: .any).matching(named($0)).firstMatch.frame) }), now = any.firstMatch.frame
                guard abs(now.minX - r.minX) < 1, abs(now.minY - r.minY) < 1, abs(now.width - r.width) < 1, abs(now.height - r.height) < 1 else { return fault("the tile is at \(now), tapped at \(r)") }
                guard Self.besides(r, drawn) == sides else { return fault("beside the tile: \(Self.besides(r, drawn)), not \(sides)") }
                // The controls: the same tap, now on a key; and one on each neighbour.
                for name in (waits ? [tile] : []) + beside {
                    let key = scope.buttons.matching(named(name)), ready = Date().addingTimeInterval(15)
                    // The command before may have made this tile grow: then it waits its own 3 s first.
                    while key.count != 1, Date() < ready { Thread.sleep(forTimeInterval: 0.3) }
                    guard key.count == 1, let id = ids[name] else { return fault("CONTROL: \(key.count) keys named \(name)") }
                    let label = key.firstMatch.label, box = key.firstMatch.frame
                    guard let p = Self.tilePoint(name == tile ? points.last ?? "middle" : "middle", in: box) else { return fault("CONTROL: no point") }
                    tap(p)
                    let until = Date().addingTimeInterval(Self.sendWait)
                    var ran = stubLog(since: seq)
                    while ran.services.isEmpty, Date() < until { Thread.sleep(forTimeInterval: 0.3); ran = stubLog(since: seq) }
                    Thread.sleep(forTimeInterval: 3)
                    guard quietLog() else { return fault("CONTROL: the log wasn't quiet") }
                    ran = stubLog(since: seq)
                    let want = String(id.prefix { $0 != "." }) + (label.hasPrefix(name + ", On") ? ".turn_off" : ".turn_on")
                    guard ran.services == [want], ran.calls.first?["entity"] as? String == id else { failed = "CONTROL: a tap on '\(label)' sent \(ran.calls), not \(want) for \(id)"; break rounds }
                    seq = mark(since: seq, step: ["sent": ["checkPlugs", want]])
                    if let setupFault { return fault(setupFault) }
                }
                notes.append("controls ran")
                break
            }
        }
        let log = stubLog(since: seq), front = frontmost(), onHome = cardShowing(), last = provenLog(since: seq)
        let sealed = failed == nil ? verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect, front: front, judged: log, last: last, seq: seq) : nil
        let pass = failed == nil && sealed == nil && front == "springboard" && onHome && log.services.isEmpty && log.opens.isEmpty
        let detail = (failed ?? "every round held") + " (\(notes.joined(separator: "; ")))" + (sealed.map { " \($0)" } ?? "")
        record(gid: gid, row: row, target: target, pass: pass, detail: detail, outcome: outcome, facts: facts(tapped: true, front: front, screen: nil, log: last, fault: Self.harnessFault(sealed, last)))
        if !pass { Render.shot("tapmatrix__\(gid)__\(row)__moved", group: "tap-matrix", reached: "\(gid) \(target)", shows: detail, source: "SpringBoard") }
    }

    // MARK: - Judging

    /// When the Home Screen was last seen in front (before the tap, then at each look): an app came forward after it.
    private var homeSeenAt = Date()

    /// What a verdict rests on, for symptoms.py: nothing here is a description. `fault`: why it can't be trusted.
    private func facts(tapped: Bool, front: String, screen: String?, log: StubLog, keys: [String]? = nil, fault: String?) -> [String: Any] {
        var out: [String: Any] = ["tapped": tapped, "front": front, "sent": log.commands.map { $0.0 } + log.services, "opens": log.opens,
                                  "rechecks": log.rechecks(after: homeSeenAt.timeIntervalSince1970)]
        if let screen { out["screen"] = screen }
        if let keys { out["keys"] = keys }
        if let fault { out["fault"] = fault }
        if fault?.hasPrefix("WRONG") == true { out["appFault"] = true }   // a wrong command, alert, notice or line: the app's, never the test's
        out["widgetRechecks"] = log.entries.filter(StubLog.isWidgetRecheck).count
        out["minutes"] = log.commands.compactMap { $0.1 }
        if !log.services.isEmpty { out["calls"] = log.calls }
        if log.services.count > 1 { out["times"] = log.serviceTimes }
        if !log.commands.isEmpty { out["chargers"] = log.chargers }
        if let tileOpenings { out["openings"] = tileOpenings.sent }   // symptoms.py: as many commands as these, for a case with a `tapTile` step only
        return out
    }

    /// What a tile's label begins with once it was switched ("Coffee maker, Off": "Coffee maker, On"; pure, self-tested).
    static func turned(_ label: String) -> String? {
        guard let comma = label.range(of: ", ", options: .backwards) else { return nil }
        let state = label[comma.upperBound...]
        return state == "Off" ? label[..<comma.upperBound] + "On" : state == "On" || state.hasPrefix("On · ") ? label[..<comma.upperBound] + "Off" : nil
    }

    /// When a switched tile was first drawn in its new state, in seconds after its command: `seconds` is the look that
    /// showed it, `notYet` the last look before it that didn't, so the true time lies between the two.
    struct TileTurn: Equatable { var seconds: Double?, notYet: Double?, wentBack = false }
    static let tileLimit = 15.0, tileSteady = 2.5

    /// Looks until the new state has stayed for `tileSteady`, or the limit passes without it (pure, self-tested). A
    /// state that goes back starts over: what counts is the one that stays.
    static func watchTile(now: () -> Double, drawn: () -> Bool, pause: () -> Void) -> TileTurn {
        var turn = TileTurn()
        while true {
            let asked = now(), isDrawn = drawn(), seen = now()
            if isDrawn {
                if turn.seconds == nil { turn.seconds = seen }
                if seen - (turn.seconds ?? seen) >= tileSteady { break }
            } else {
                if turn.seconds != nil { turn.wentBack = true }
                turn.seconds = nil; turn.notYet = asked
                if seen >= tileLimit { break }
            }
            pause()
        }
        if let late = turn.seconds, late > tileLimit { turn.seconds = nil }
        return turn
    }

    /// The tapped tile followed from its command (the stub's own time for it; its house has the new state from then on)
    /// to the drawn new state. By live query, not by pixels. A string: why it couldn't be followed.
    private func followTile(_ target: String, in f: CGRect, sentAt: Double?) -> (turn: TileTurn?, miss: String?) {
        let was = target.hasPrefix("button ") ? String(target.dropFirst("button ".count)) : target
        guard let want = Self.turned(was), let scope = scopeFor(f) else { return (nil, "TILE: '\(was)' has no on or off state to follow") }
        guard let sentAt else { return (nil, "TILE: the stub has no time for its command") }
        let turn = Self.watchTile(now: { Date().timeIntervalSince1970 - sentAt }, drawn: {
            scope.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", want)).count == 1
                && scope.buttons.matching(NSPredicate(format: "label == %@", was)).count == 0
        }, pause: { Thread.sleep(forTimeInterval: 0.2) })
        return (turn, turn.seconds == nil ? "TILE: \(Int(Self.tileLimit)) s after its command it doesn't say '\(want)'" : nil)
    }

    /// The seconds between each tap of case `id` and its next one, from the taps themselves; [] with fewer than two.
    static func tapGaps(_ taps: [(id: String, at: Date)], of id: String) -> [Double] {
        let times = taps.filter { $0.id == id }.map(\.at)
        return zip(times, times.dropFirst()).map { ($1.timeIntervalSince($0) * 1000).rounded() / 1000 }
    }

    /// The gap a person's double tap has, in seconds.
    static let doubleTap = 0.3...1.0
    /// How far apart the case's two taps came: a Simulator can be slower than the 0.3 to 0.5 s of a person (QA-252).
    static func gapNote(_ gap: TimeInterval?) -> String {
        gap.map { String(format: " two taps %.2f s apart%@", $0, $0 > 0.5 ? " (slower than a person's 0.3 to 0.5 s: the shortest this Simulator made)" : "") } ?? ""
    }
    static func isDoubleTap(_ gap: TimeInterval) -> Bool { doubleTap.contains(gap) }
    /// The words for two taps that were no double tap (pure, self-tested). repeats.py and the watcher know them whole: anything before or after them stops a run.
    static func apartWords(_ gap: TimeInterval, appLog: [Double]?) -> String {
        (appLog == nil ? "LOG FAULT: Hearth's log couldn't be read; " : "") + String(format: "TIMING: the two taps were %.2f s apart, not %.1f to %.1f s", gap, doubleTap.lowerBound, doubleTap.upperBound)
    }

    /// The pause between two taps, over as soon as `key` is drawn: a look (about 0.15 s) is begun only if it can end within the pause. Not seen: the
    /// second tap goes when the pause is over, as without a look. A look that takes longer all the same: it goes at once, and the age rule judges it.
    private func pause(_ apart: TimeInterval, orUntil key: String, since one: Date, in frame: CGRect) -> String {
        var seen = false, looks = 0
        while !seen, Self.mayLook(Date().timeIntervalSince(one), within: apart) { seen = liveCount(key, button: true, in: frame) > 0; looks += 1 }
        let looked = Date().timeIntervalSince(one)
        Thread.sleep(forTimeInterval: Self.restOfPause(seen: seen, looked, of: apart))
        let note = String(format: " '%@' %@ in %d looks, %.2f s after the first tap; the second tap begun after %.2f s", key, seen ? "seen" : "not seen", looks, looked, Date().timeIntervalSince(one))
        NSLog("TAPMATRIX%@", note)
        return note
    }
    static let lookTakes = 0.2
    static func mayLook(_ now: TimeInterval, within apart: TimeInterval) -> Bool { now + lookTakes <= apart }   // pure, self-tested, as the next
    static func restOfPause(seen: Bool, _ now: TimeInterval, of apart: TimeInterval) -> TimeInterval { seen ? 0 : max(0, apart - now) }

    /// How often Hearth logged `words` since then; nil: the log can't be read.
    private func appSaid(category: String, words: String, since: Double) -> [Double]? {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "category", value: category), URLQueryItem(name: "words", value: words), URLQueryItem(name: "since", value: "\(since)")]
        return stubGet("/_stub/said?" + (parts.percentEncodedQuery ?? ""))?["at"] as? [Double]
    }

    /// `only`: the commands that both taps together may have sent.
    private func secondTapMissed(_ only: [String], said: Int?, times: Int, since: Double) -> String? {
        let began = appSaid(category: "StepTiming", words: "STEP intent.start", since: since)?.count, log = stubLog(since: caseSeq), front = frontmost()
        return Self.missFault(said: said, times: times, began: began, sent: log.readable && log.unproven == nil ? log.commandsBesidesRecheck.map(\.0) + log.services : nil, opened: log.opens + (front == "springboard" ? [] : [front]), only: only)   // an app in front counts, with or without a link
    }

    /// The second tap met no key, or the old one once more, and the app did nothing wrong (pure, self-tested): that proves nothing, and is no fault.
    /// nil: it isn't known to be so, and the case stays red. Exactly the commands named, nothing opened, both logs read.
    static func missFault(said: Int?, times: Int, began: Int?, sent: [String]?, opened: [String], only: [String]) -> String? {
        guard let said, said < times, let began, let sent, sent == only, opened.isEmpty else { return nil }
        switch began {
        case 1: return "NOT PROVEN: Hearth began only one action."
        case 2 where times == 1: return "NOT PROVEN: Hearth began two actions and refused neither as a double tap: the second tap met the old key."
        default: return nil
        }
    }

    /// From the first tap being written down to the second one's start (pure): negative when the second tap came first.
    static func markGap(written: [Double]?, starts: [Double]?) -> String {
        guard let first = written?.min(), let starts, starts.count > 1 else { return " first tap written → second tap's start: not measured" }
        return String(format: " first tap written → second tap's start: %.3f s", starts.sorted()[1] - first)
    }

    // MARK: - A key that takes another's place on the Alarm card (QA-273)

    private static func span(_ from: Date, _ to: Date) -> ClosedRange<Double> {
        let a = from.timeIntervalSince1970
        return a...max(a, to.timeIntervalSince1970)
    }

    /// [key, share of its width]: that point of the key as it stood when the case began.
    private func slotPoint(_ slot: [Any]) -> CGPoint? {
        guard slot.count == 2, let label = slot[0] as? String, let share = slot[1] as? Double, share > 0, share < 1 else { return nil }
        let found = caseBaseItems.filter { $0.isButton && $0.label == label }
        guard found.count == 1 else { return nil }
        return CGPoint(x: found[0].frame.minX + found[0].frame.width * share, y: found[0].frame.midY)
    }

    /// Whether Hearth has asked for this entity's own state since then (pure, self-tested).
    static func readSince(_ from: Double, _ entity: String, _ entries: [[String: Any]]) -> Bool {
        entries.contains { $0["method"] as? String == "GET" && $0["path"] as? String == "/api/states/\(entity)" && ($0["t"] as? Double ?? 0) >= from }
    }

    /// The words for a blind tap that wasn't made, as nothing said when to (pure, self-tested).
    static func unread(_ entity: String, in seconds: Double) -> String { "NOT TAPPED: Hearth didn't read \(entity) again in \(Int(seconds)) s" }

    /// When Hearth first asked for this entity's own state since then (pure, self-tested).
    static func firstRead(_ from: Double, _ entity: String, _ entries: [[String: Any]]) -> Double? {
        entries.filter { readSince(from, entity, [$0]) }.compactMap { $0["t"] as? Double }.min()
    }

    /// Why the card may have known of the house's last change before the tap (pure, self-tested); nil: Hearth didn't read the entity between the two.
    static func readBeforeTap(_ entries: [[String: Any]], _ entity: String, tapped: Double?) -> String? {
        guard let tapped, let change = entries.last(where: { $0["kind"] as? String == "control" && $0["stage"] != nil })?["t"] as? Double, change < tapped
        else { return "NOT PROVEN: the house's change before the tap isn't in the log" }
        guard let read = firstRead(change, entity, entries), read < tapped else { return nil }
        return String(format: "NOT PROVEN: Hearth read \(entity) %.2f s before the tap, after the house had changed", tapped - read)
    }

    /// From when on a blind tap's read counts (pure, self-tested): now, or the start of the tap before, which asked for it; nil: there is none.
    static func readsFrom(sinceTap: Bool, touches: [ClosedRange<Double>], now: Double) -> Double? { sinceTap ? touches.last?.lowerBound : now }

    /// A touch takes 0.45 to 0.49 s from its call to its return (testWidgetState05 on d278dc9e, 2026-12-24): one begun later than this after the read
    /// may end past the 0.9 s in which it must be refused, and a command would then be no fault of the app's.
    static let touchTakes = 0.5
    static func tooLate(read: Double?, now: Double) -> String? {
        guard let read else { return "NOT PROVEN: the second tap wasn't made: when the row's read came isn't known" }
        return now - read <= newKeyHeld - touchTakes ? nil : String(format: "NOT PROVEN: the second tap wasn't made: %.2f s after the read is too late for the row's first second", now - read)
    }

    /// Why this home isn't the stub on this Mac (pure, self-tested); nil: it is, and Hearth has read `read` there since its last launch.
    static func standInFault(_ home: URL, read: Bool) -> String? {
        guard home.scheme == "https", home.host == "127.0.0.1" || home.host == "localhost" else { return "NOT TAPPED: the home isn't the stand-in on this Mac" }
        return read ? nil : "NOT TAPPED: Hearth hasn't read the stand-in home since it was opened"
    }

    /// Where a blind tap fell (pure, self-tested): on the one key drawn there, and one that is `meant`.
    static func landing(_ at: CGPoint?, on keys: [(label: String, frame: CGRect)], meant: String) -> (note: String, fault: String?) {
        let own = keys.filter { $0.label.range(of: meant, options: .regularExpression) != nil }
        let note = " the second tap at \(at.map { "\($0)" } ?? "(none)"), keys meant: \(own.map { "'\($0.label)' \($0.frame)" })"
        guard let at else { return (note, "NOT PROVEN: no second tap was made") }
        guard !own.isEmpty else { return (note, "NOT PROVEN: the frame of the key the second tap was meant for wasn't read") }
        let under = keys.filter { $0.frame.contains(at) }
        guard under.count == 1, own.contains(where: { $0.label == under[0].label && $0.frame == under[0].frame }) else { return (note, "NOT PROVEN: the second tap fell on \(under.map(\.label)), not inside the key it was meant for") }
        return (note, nil)
    }

    /// A command of a choice whose row had just opened (pure, self-tested): the app's fault whenever it came, and said before anything else.
    static func choiceSent(_ steps: [[String: Any]], services: [String]) -> String? {
        for step in steps where step["newKey"] as? String == "choice" {
            guard let service = step["service"] as? String else { continue }
            let n = services.filter { $0 == service }.count
            if n > 0 { return "WRONG: \(service) was sent \(n) times, though the row had just opened" }
        }
        return nil
    }

    /// How long a blind tap still waits (pure, self-tested): until `delay` after the read itself, not after it was noticed.
    static func blindWait(read: Double?, delay: Double, now: Double) -> Double { max(0, (read ?? now) + delay - now) }

    /// The Alarm card at rest before a double-tap case, however the case before it ended: nothing asked of the home for 3 s, no command under
    /// way, and the same keys in two looks `restLook` apart with no drawing between. Nothing is tapped meanwhile, so the last tap in each of
    /// the card's places is more than 1 s ago, and so is each key's first drawing. A new launch doesn't clear what Hearth keeps of either.
    private static let restLook: TimeInterval = 1.5
    private func restCard(_ frame: CGRect) -> String? {
        var fault: String?
        for _ in 0..<3 {   // a line of the card may just have changed by itself ("1 min ago"): looked at again, never tapped meanwhile
            guard quietLog() else { return "SETUP: the card isn't at rest: its reads didn't end in 45 s" }
            let from = Date().timeIntervalSince1970, first = liveLabels(in: frame)
            Thread.sleep(forTimeInterval: Self.restLook)
            fault = Self.restFault(first, liveLabels(in: frame), marks: appSaid(category: "StepTiming", words: "STEP intent.start|STEP provider.start", since: from))
            if fault == nil { return nil }
        }
        return fault
    }

    static func restFault(_ first: [String], _ then: [String], marks: [Double]?) -> String? {
        guard let marks else { return "SETUP: the card isn't known to be at rest: Hearth's log can't be read" }
        guard !first.isEmpty, first == then else { return "SETUP: the card isn't at rest: it changed from \(first) to \(then)" }
        if let running = first.first(where: { $0.range(of: "^(Working|Arming|Disarming|Locking|Unlocking|Opening|Closing|Stopping)…", options: .regularExpression) != nil }) {
            return "SETUP: the card isn't at rest: it says '\(running)'"
        }
        return marks.isEmpty ? nil : "SETUP: the card isn't at rest: Hearth drew it, or took a tap, during the look"
    }

    enum NewKeyWant: String {
        case held      // tapped in its first second: refused, nothing sent
        case free      // tapped after it: sent once
        case always    // tapped in its first second, and sent once all the same (Disarm and Stop, when nothing says double tap)
        case sends     // tapped as soon as it is seen, however old it is by then: sent once. The result names its age
    }
    /// The app's second is judged with 0.1 s to spare on both sides, as the marks are not the app's own two times.
    static let newKeyHeld = 0.9, newKeyFree = 1.1

    /// How old the key (or the tap before) was when this tap reached Hearth, at least and at most (pure, self-tested). nil: not known.
    static func newKeyAge(from: ClosedRange<Double>?, tapped: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let from, let tapped, tapped.upperBound >= from.lowerBound else { return nil }
        let least = tapped.lowerBound - from.upperBound
        return min(least, tapped.upperBound - from.lowerBound)...(tapped.upperBound - from.lowerBound)
    }

    /// The earliest drawing that can have brought the key: begun since `from`, and ended. One begun before and not ended by then could have
    /// brought it too: then its age isn't known (pure, self-tested).
    static func firstDrawing(from: Double, starts: [Double], dones: [Double]) -> Double? {
        if let before = starts.filter({ $0 < from }).max(), !dones.contains(where: { $0 >= before && $0 < from }) { return nil }
        guard let last = dones.max() else { return nil }
        return starts.filter { $0 >= from && $0 <= last }.min()
    }

    /// Where an age counts from. The drawing itself is never logged, so for a drawn key it is off in one direction, and blames the app only in the other.
    enum NewKeySource: String {
        case tap = "the tap before"             // exact enough both ways
        case start = "its drawing's start"      // at or before the drawing: the key may be younger
        case look = "the first look at it"      // after the drawing: the key may be older
        case read = "the read that brought it"  // before the drawing (a row the app logs no drawing of): the key may be younger
    }

    /// The verdict on that one tap; nil: as it must be (pure, self-tested). WRONG is the app's fault. NOT PROVEN says nothing about it.
    /// `unproven`: for Disarm after Hearth's own Arm, what isn't shown of that Arm (`armFault`); nil: all of it is, or there is no such Arm.
    static func newKeyFault(_ want: NewKeyWant, refused: Int?, sent: Int?, age: ClosedRange<Double>?, from source: NewKeySource, unproven: String? = nil) -> String? {
        guard let refused, let sent else { return "NOT PROVEN: Hearth's log or the stub's can't be read" }
        if sent > 1 { return "WRONG: the new key sent \(sent) commands" }
        if refused + sent > 1 { return "WRONG: one tap on the new key was refused \(refused) times and sent \(sent)" }
        if let unproven { return unproven }
        if want == .always || want == .sends, refused > 0 { return "WRONG: the new key was refused, and nothing said double tap" }
        guard let age else { return "NOT PROVEN: how old the new key was isn't known" }
        let old = String(format: "%.2f to %.2f s after %@", age.lowerBound, age.upperBound, source.rawValue)
        if want == .sends { return sent == 1 ? nil : "NOT PROVEN: Hearth neither sent nor refused the tap (\(old)), so it met another key" }
        let young = age.upperBound < newKeyHeld, grown = age.lowerBound > newKeyFree
        if young, want != .always, sent > 0 {
            if source == .look { return "NOT PROVEN: sent \(old), so the key may have been old enough" }
            return "WRONG: the tap was sent \(old)"
        }
        if grown, refused > 0 {
            return source == .start || source == .read ? "NOT PROVEN: refused \(old), so the key may have been younger" : "WRONG: the tap was refused \(old)"
        }
        guard refused + sent == 1 else { return "NOT PROVEN: Hearth neither sent nor refused the tap (\(old)), so it met another key" }
        switch want {
        case .held, .always: return young ? nil : "NOT PROVEN: \(old), less than \(newKeyHeld) s is meant"
        case .free: return grown ? nil : "NOT PROVEN: \(old), more than \(newKeyFree) s is meant"
        case .sends: return nil   // judged above
        }
    }

    /// The longest from Hearth's own Arm to the house's change; how long Hearth waits for a command's answer; and how far another state's read
    /// must be from the alarm's for that one to be alone (the Arm's own look, not a redraw's, which reads the whole card at once).
    static let armLasts = 15.0, armAnswered = 10.0, readAlone = 0.3

    /// What isn't shown of Hearth's own Arm (pure, self-tested); nil: exactly one was sent since the tap, and answered; then the widget read the
    /// alarm alone, before the house changed (`changed`: it has by now); and that change came in time. The stub's log keeps no answers: Hearth
    /// reads the alarm alone only once its Arm is answered or given up, so a read before it can have given up says that it was answered.
    static func armFault(_ entries: [[String: Any]], alarm: String, tapped: Double, changed: Bool) -> String? {
        let at = { (e: [String: Any]) in e["t"] as? Double ?? 0 }
        let arms = entries.filter { isCall($0, "alarm_control_panel.alarm_arm_home") && at($0) >= tapped }.map(at)
        guard arms.count < 2 else { return "WRONG: \(arms.count) Arms were sent for one tap" }
        guard let arm = arms.first else { return "NOT PROVEN: no Arm was sent since the tap" }
        let change = entries.first { $0["kind"] as? String == "control" && $0["stage"] is String && at($0) > arm }.map(at)
        if changed, change == nil { return "NOT PROVEN: when the alarm was armed isn't in the log" }
        let states = entries.filter { $0["method"] as? String == "GET" && ($0["path"] as? String)?.hasPrefix("/api/states") == true }
        let alone = states.filter { e in
            e["path"] as? String == "/api/states/\(alarm)" && ((e["headers"] as? [String: Any])?["User-Agent"] as? String ?? "").contains("HearthWidgets")
                && at(e) > arm && at(e) < (change ?? .infinity) - 0.1
                && !states.contains { $0["path"] as? String != e["path"] as? String && abs(at($0) - at(e)) < readAlone }
        }.map(at)
        guard let read = alone.min() else { return "NOT PROVEN: the widget didn't read the alarm alone between its Arm and the change" }
        guard read - arm < armAnswered else { return String(format: "NOT PROVEN: the Arm's first own read came %.1f s after it: it may have had no answer", read - arm) }
        if let change, change - arm > armLasts { return String(format: "NOT PROVEN: the alarm was armed %.1f s after the Arm, at most %.0f s is meant", change - arm, armLasts) }
        return nil
    }

    /// What the card showed of the running Arm, in words (pure, self-tested). It neither passes nor fails the case: QA-462 has cases of its own.
    static func armShown(_ drawn: [String]) -> String {
        let shows = drawn.contains { $0.range(of: "^(\\[b\\] )?(Working|Arming)…", options: .regularExpression) != nil }
        return (shows ? " before armed_home the card showed the Arm's progress" : " QA-462: before armed_home the card showed no progress of the Arm") + ": \(drawn)"
    }

    /// Reads what became of the last touch: refused by Hearth's own log, sent by the stub's. `afterTap`: the second counts from the tap before.
    /// `mark`: Hearth's own words for the refusal. `entity`: no drawing is logged; the read of it that the first tap made stands for it.
    /// `arm`: the alarm whose own Arm by Hearth must still have run when the house brought this key.
    private func whyNewKeyFails(_ action: String, _ want: NewKeyWant, afterTap: Bool, service: String, arm: String?,
                                mark: String, entity: String?) -> String? {
        guard touches.count > 1, let touch = touches.last else { return "NOT PROVEN: no two taps to judge" }
        let before = touches[touches.count - 2], from = touch.lowerBound, until = Date().addingTimeInterval(20)
        let said = { (words: String, since: Double) in self.appSaid(category: "StepTiming", words: words, since: since) }
        var refused: [Double]?, sent: [Double]?
        repeat {
            refused = said(mark, from)
            let log = stubLog(since: caseSeq)
            sent = log.readable ? log.entries.filter { Self.isCall($0, service) && ($0["t"] as? Double ?? 0) >= from }.compactMap { $0["t"] as? Double } : nil
            if (refused?.count ?? 0) + (sent?.count ?? 0) == 0 { Thread.sleep(forTimeInterval: 1) }
        } while (refused?.count ?? 0) + (sent?.count ?? 0) == 0 && Date() < until
        // The garage's and the door's actions say when they began; the panel's doesn't: then from the touch to what came of it.
        let begun = said("STEP intent.start", before.lowerBound)
        let own = begun.map { $0.filter { $0 >= from } } ?? [], earlier = begun.map { $0.filter { $0 < from } } ?? []
        let end = max(from, refused?.first ?? sent?.first ?? touch.upperBound)
        let tapped = own.count == 1 && !service.hasPrefix("alarm_control_panel.") ? own[0]...own[0] : from...end
        var since: ClosedRange<Double>?, source = NewKeySource.tap, unproven: String?, starts: [Double]?, dones: [Double]?
        if afterTap {
            since = earlier.count == 1 ? earlier[0]...earlier[0] : before
        } else if want == .free {
            source = .look; since = seenDrawnAt.map { $0...$0 }
        } else if let entity {
            source = .read
            since = Self.firstRead(before.lowerBound, entity, stubLog(since: caseSeq).entries).map { $0...$0 }
        } else {
            source = .start
            let first = newKeyFrom ?? before.lowerBound
            starts = said("STEP provider.start", first - 10); dones = said("STEP provider.done", first - 10)
            let drawing = starts.flatMap { s in dones.flatMap { Self.firstDrawing(from: first, starts: s, dones: $0) } }
            since = drawing.map { $0...$0 }
        }
        if let arm {
            let log = stubLog(since: caseSeq)
            unproven = log.readable ? Self.armFault(log.entries, alarm: arm, tapped: before.lowerBound, changed: true) : "NOT PROVEN: the stub's log can't be read"
        }
        let age = Self.newKeyAge(from: since, tapped: tapped)
        let times = { (t: [Double]?) in t.map { "[" + $0.map { String(format: "%.3f", $0) }.joined(separator: " ") + "]" } ?? "unread" }
        doubleTapMarks = String(format: " new key '%@' (%@): refused %d, sent %d, ", action, want.rawValue, refused?.count ?? -1, sent?.count ?? -1)
            + (age.map { String(format: "%.3f to %.3f s after %@", $0.lowerBound, $0.upperBound, source.rawValue) } ?? "age after \(source.rawValue) not known")
            + "; from \(times(since.map { [$0.lowerBound, $0.upperBound] })), tapped \(times([tapped.lowerBound, tapped.upperBound])), refused at \(times(refused)), sent at \(times(sent)), intent.start \(times(begun))"
            + (source == .start ? ", provider.start \(times(starts)), provider.done \(times(dones))" : "")
            + (source == .read ? ", the first tap \(times([before.lowerBound, before.upperBound]))" : "")
            + (blindRead.map { ", tapped blind after the read of \($0.entity) at \($0.at.map { String(format: "%.3f", $0) } ?? "(not known)")" } ?? "")
            + (arm == nil ? "" : ", Hearth's own Arm: \(unproven ?? "proven")")
        NSLog("TAPMATRIX%@", doubleTapMarks ?? "")
        return Self.newKeyFault(want, refused: refused?.count, sent: sent?.count, age: age, from: source, unproven: unproven).map { $0 + (seenNote ?? "") + (doubleTapMarks ?? "") }
    }

    static func isCall(_ entry: [String: Any], _ service: String) -> Bool {
        entry["method"] as? String == "POST" && entry["path"] as? String == "/api/services/" + service.replacingOccurrences(of: ".", with: "/")
    }

    /// What tile_times.py lists; null: not drawn within the limit.
    static func tileFacts(_ turn: TileTurn?) -> [String: Any] {
        guard let turn else { return [:] }
        return ["tile": ["seconds": turn.seconds as Any? ?? NSNull(), "notYet": turn.notYet as Any? ?? NSNull(), "wentBack": turn.wentBack] as [String: Any]]
    }

    static func tileNote(_ turn: TileTurn) -> String {
        guard let s = turn.seconds else { return "" }
        return String(format: " new state drawn %.1f s after the command", s) + (turn.notYet.map { String(format: " (not yet at %.1f s)", $0) } ?? "")
            + (turn.wentBack ? ", after going back once" : "")
    }

    /// What reached the stub between the tap's own reading and its verdict (pure, self-tested). The verdict and the facts
    /// use the later, complete reading; the detail shows both, so the two never seem to disagree.
    static func lateNote(_ early: [String], _ last: [String]) -> String { early == last ? "" : " (at the verdict: \(last))" }

    /// A tap that must read (↻, Check again): by what came in the judge's own window alone. A late answer fails, on any machine (pure, self-tested).
    static func readsPass(front: String, judged log: StubLog) -> Bool {
        front == "springboard" && (log.commandsBesidesRecheck.map { $0.0 } + log.services).isEmpty && log.opens.isEmpty && log.reads > 0
    }

    /// When the answer to such a tap came, in time or not. It changes no verdict: with no read in the window it looks up to 30 s more, only to
    /// tell a late answer from none; `verdictFault` then judges all that came meanwhile, as for any tap.
    private static let lateLook: TimeInterval = 30
    private func lateAnswer(_ judged: StubLog, front: String, seq: Int) -> String {
        let tapped = lastTap.timeIntervalSince1970
        var log = judged
        if judged.readable, judged.reads == 0, front == "springboard" {
            let until = Date().addingTimeInterval(Self.lateLook)
            while Date() < until, log.readable, log.reads == 0, frontmost() == "springboard" {
                Thread.sleep(forTimeInterval: 0.5); log = stubLog(since: seq)
            }
        }
        return Self.answerNote(log, inTime: judged.reads > 0, tapped: tapped, looked: Date().timeIntervalSince1970 - tapped)
    }

    /// The first request after the tap and its first read, each with who asked: a read the widget had planned is no answer to a tap (pure, self-tested).
    static func answerNote(_ log: StubLog, inTime: Bool, tapped: TimeInterval, looked: TimeInterval) -> String {
        guard log.readable else { return "ANSWER: the stub's log couldn't be read" }
        func said(_ e: [String: Any]) -> String {
            let agent = (e["headers"] as? [String: Any])?["User-Agent"] as? String ?? ""
            let who = agent.contains("HearthWidgets") ? "the widget" : agent.hasPrefix("Hearth/") ? "the app" : "an unknown sender"
            let command = ((e["body"] as? [String: Any])?["command"] as? String).map { " " + $0 } ?? ""
            let after = (e["t"] as? Double).map { String(format: "%.1f s", $0 - tapped) } ?? "an unknown time"
            return "after \(after) by \(who) (\(e["method"] as? String ?? "?")\(command))"
        }
        let requests = log.entries.filter { $0["method"] is String }
        guard let first = requests.first else { return String(format: "ANSWER: none in %.0f s", looked) }
        let read = requests.first { StubLog(entries: [$0]).reads > 0 }
        return "ANSWER\(inTime ? "" : read == nil ? ", no read" : " LATE, a failure"): first request \(said(first)), first read "
            + (read.map(said) ?? String(format: "none in %.0f s", looked))
    }

    /// The part of a verdict's fault that says it can't be trusted (what was sent or opened is in the facts themselves).
    /// A connection that brought no request is said even when another reason comes first: a missing send may be only that.
    static func harnessFault(_ sealed: String?, _ last: StubLog) -> String? {
        sealed.flatMap { s in ["LOG FAULT", "SETUP", "CRASH", "LEFT"].contains { s.hasPrefix($0) } ? s : nil } ?? logFault(last)
    }

    /// `byLink`: the tap or link comes from outside Hearth, so a page it opens is reported to the stub by its link.
    private func judge(gid: String, row: String, target: String, expect: [String: Any], seq: Int,
                       before: String, byLink: Bool = true, frame: () -> CGRect) {
        let outcome = expect["outcome"] as? String ?? "noop"
        islandStaysOpen(outcome)
        titleMiss = nil
        var stepDetail = ""
        defer { stepBefore = nil; keysBefore = nil; sigBefore = nil; blindTap = nil; doubleTapGap = nil; seenNote = nil; doubleTapMarks = nil; alertNote = nil; rehostFault = nil; pictureBefore = nil; openStep = nil }   // measured before each tap, used by this judge only
        let window: TimeInterval = outcome == "sends" ? (expect["wait"] as? Double ?? Self.sendWait) : 4
        var front = "springboard"
        let judgeStart = Date()
        // A step is looked for at once (it lives 10 s, and its re-host must come before it goes): its
        // watch for anything sent or opened then runs on after it (the same 5.2 s, or longer).
        let stepFirst = outcome == "step" && !(expect["all"] as? [String] ?? []).isEmpty
        let deadline = Date().addingTimeInterval(stepFirst ? 0 : window)
        var log = StubLog(entries: [])
        while Date() < deadline {
            let looked = Date()
            front = frontmost()
            if front == "springboard" { homeSeenAt = looked }
            log = stubLog(since: seq)
            if front != "springboard" { break }
            if outcome == "sends", log.matches(expect) { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
        // Settle: a second (duplicate) send or an open after the first match is still seen (review I6).
        // A tile that must turn is followed from here instead, at least as long: its time is part of the result.
        var tile: (turn: TileTurn?, miss: String?)?
        if outcome == "sends", expect["turns"] as? Bool == true, front == "springboard", log.matches(expect) {
            tile = followTile(expect["tile"] as? String ?? target, in: frame(), sentAt: log.serviceTimes.last)
        }
        if front == "springboard", !stepFirst, tile?.turn == nil { Thread.sleep(forTimeInterval: outcome == "sends" ? 2.5 : 1.2) }
        // A step can draw late (the intent, then WidgetKit's redraw): wait for its words, up to 10 s in
        // all, so no case moves on while it is still coming (rerun 1). By live query of the card's own
        // elements, never by its pixels (2026-12-21: the Home Screen's pixels held still for 20 s while
        // the step was drawn).
        var stepAfter = Set<String>()
        let stepAll = expect["all"] as? [String] ?? []
        if front == "springboard", outcome == "step", !stepAll.isEmpty {
            // Up to 12 s: a read of a widget swapping in its step can itself take ~6 s and fail (rerun D).
            let until = Date().addingTimeInterval(12)
            stepAfter = liveDrawn(stepAll, baseKeys: caseBaseKeys, in: frame()) ?? []
            while Date() < until, stepAfter.count < stepAll.count {
                Thread.sleep(forTimeInterval: 0.3)
                front = frontmost()
                if front != "springboard" { break }
                stepAfter = liveDrawn(stepAll, baseKeys: caseBaseKeys, in: frame()) ?? []
            }
        }
        // Seen while it is up: re-hosted at once (rerun F: re-hosted ~10 s after the tap, the step had
        // already gone by itself).
        var stepSeen: [ScreenText.Line]?
        if stepFirst, front == "springboard", stepAfter.count == stepAll.count, scope != nil { stepSeen = rehostedText(frame()) }
        if stepFirst {   // then the same watch as any case: 5.2 s from the judge's start at least
            let rest = window + 1.2 - Date().timeIntervalSince(judgeStart)
            if rest > 0 { Thread.sleep(forTimeInterval: rest) }
            front = frontmost()
        }
        // A close redraws the stage's keys the same way: by live query, up to 6 s.
        var closeCounts: [String: Int] = [:], closeLeft: [String] = []
        let closeAbsent = ["Not yet", "Cancel"] + (expect["absent"] as? [String] ?? [])
        if front == "springboard", outcome == "closes" {
            func readClose() {   // by query counts (no snapshot, no element read)
                closeCounts = Dictionary(uniqueKeysWithValues: Set(caseBaseKeys).map { ($0, liveCount($0, button: true, in: frame())) })
                closeLeft = closeAbsent.filter { liveCount($0, button: Self.stepButtonWords.contains($0), in: frame()) != 0 }
            }
            let until = Date().addingTimeInterval(12)
            readClose()
            while Date() < until, !Self.liveCloses(keyCounts: closeCounts, absentDrawn: closeLeft) {
                Thread.sleep(forTimeInterval: 0.5); readClose()
            }
        }
        log = stubLog(since: seq)
        let landing = self.landing(log, front: front, byLink: byLink, outcome: outcome, expect: expect, seq: seq), screen = landing.screen
        log = landing.log; stepDetail = landing.note
        let linked = awaitLinks(log, front: front, outcome: outcome, expect: expect, seq: seq)
        log = linked.log; front = linked.front
        readFaults = []; lastReadPath = "pre-tap"   // what this judge reads itself, below
        // A no-op's "after" is fresh too (re-hosted after its watch), so both pictures compare (ruling (A)).
        let after = front != "springboard" ? "" : outcome == "noop" && !before.isEmpty ? freshBodyHash(frame()) : bodyHash(frame())
        let changed = !before.isEmpty && after != before
        let sent = log.commands.map { $0.0 } + log.services
        var pass: Bool
        switch outcome {
        case _ where expect["coveredPoint"] as? Bool == true && outcome != "noop":
            pass = false   // a covered point is only ever judged as a no-op (fail closed)
        case "noop":
            // Pixels alone never prove "nothing changed" (2026-12-21: the Home Screen's pictures can hold
            // still while the card redraws): the card's keys, and the absence of a step's keys, by live query too.
            let keysAfter = front == "springboard" ? liveKeys(in: frame()) : [:]
            // And every key and text the card holds, by digit shape (a text-only change fails too).
            let sigAfter = front == "springboard" ? cardSignature(frame()) : nil
            // (A working case's ring moves: its whole-card picture below, with only that left out, decides what changed.)
            pass = Self.noopPass(quiet: Self.isQuiet(front: front, log), changed: changed && workingText == nil, keysBefore: keysBefore, keysAfter: keysAfter,
                                 sigBefore: sigBefore, sigAfter: sigAfter)
            let landed = (expect["blankTaps"] as? Int ?? flowBlankTaps).map { was in (was, blankTaps() ?? -1) }
            let noReads = expect["noReads"] as? Bool == true || flowReadsFrom != nil
            let after = flowReadsFrom.map { stubLog(since: $0) } ?? log   // unreadable: not proven
            if !after.readable { pass = false }
            noteCaught(landed, seq: seq)
            stepDetail = landed.map { " taken by the catcher: \($0.0) → \($0.1)" } ?? ""
            if let nearest = expect["nearest"] as? [String] { stepDetail += " expected: no key acts, the nearest by its frame is \(nearest.joined(separator: " or "))" }
            stepDetail += (keysBefore == keysAfter ? "" : " keys before=\(Self.describeCounts(keysBefore ?? [:])) after=\(Self.describeCounts(keysAfter))")
                + (sigBefore != nil && sigBefore == sigAfter ? "" : " card before=\(sigBefore ?? ["(unread)"]) after=\(sigAfter ?? ["(unread)"])")
            if let open = openStep {
                let card = frame()
                let read = { (p: CardPicture?) in p?.image.map { ScreenText.stacked(ScreenText.recognize($0, region: card)) } ?? [] }
                let fault = Self.openStepFault(words: open.words, before: open.before, after: open.after,
                                               seenBefore: ScreenText.drawsAll(open.words, in: read(pictureBefore)),
                                               seenAfter: ScreenText.drawsAll(open.words, in: read(open.picture)), watched: open.watched,
                                               picture: Self.pictureDiffers(before: pictureBefore, after: open.picture))
                pass = Self.isQuiet(front: front, log) && log.reads == 0 && fault == nil
                stepDetail = String(format: " on the open step: tapped %.1f s after it was drawn, read until %.1f s after the tap, done at %.1f s", open.tappedAt, open.watched, open.seconds) + (fault.map { ": \($0)" } ?? ", unchanged")
            } else if expect["coveredPoint"] as? Bool == true {
                let last = front == "springboard" ? cardPicture(frame()) : nil
                let differs = Self.pictureDiffers(before: pictureBefore, after: last)
                pass = pass && log.reads == 0 && differs == nil
                stepDetail += differs.map { " whole card: \($0)" } ?? ""
                if differs != nil {   // for the reader only, the verdict stands: what was left out, and both pictures
                    stepDetail += " (left out before: \(Self.leftOut(pictureBefore)), after: \(Self.leftOut(last)))"
                    for (name, picture) in [("before", pictureBefore), ("after", last)] { keepPicture(picture, "differs-\(name)-\(currentCase ?? "case")") }
                }
                if differs != nil, let workingFault { stepDetail += " (\(workingFault))" }
                if let word = workingText {   // the busy word itself, still drawn
                    let still = front == "springboard" && liveTextLabels(in: frame()).contains(word)
                    pass = pass && still
                    stepDetail += " '\(word)' still drawn=\(still)"
                }
            }
            if let watch = expect["quietFor"] as? Double {   // no read later either: nothing taps or seeds the widget meanwhile
                Thread.sleep(forTimeInterval: max(0, watch - Date().timeIntervalSince(lastTap)))
                log = stubLog(since: seq)
                pass = pass && Self.staysQuiet(reads: log.reads, readable: log.readable)
                stepDetail += " reads in the \(Int(watch)) s after the tap: \(log.reads)" + (log.readable ? "" : ", the log unreadable")
            }
            // Last, so no branch above answers over it.
            pass = pass && Self.caught(reads: after.reads, noReads: noReads, was: landed?.0, now: landed?.1)
        case "reads":   // a real re-read; the plug re-check is the only send allowed beside it
            pass = Self.readsPass(front: front, judged: log)
            stepDetail += " " + lateAnswer(log, front: front, seq: seq)
            if let was = waitingBlankTaps {   // the tap while the read waited: the catcher's, or it hit nothing and proves nothing
                let taken = blankTaps() ?? -1
                pass = pass && Self.allCaught(was: was, taken: taken, taps: waitingTaps)
                stepDetail += " the \(waitingTaps) taps while it waited taken by the catcher: \(was) → \(taken)"
            }
        case "step":
            // Every word the step draws (its caption and answers), not one of a generic list, in the
            // card's own scope (a "Not yet" on another widget is not this step's), by live query; the
            // step's own words absent before the tap (the tap caused it). Pixels never decide a step
            // (2026-12-21): `changed` is kept in the detail only.
            if stepAll.isEmpty, expect["changedOnly"] as? Bool == true {
                // A picker that names no words (W-THERMO-PICK): pixels only.
                pass = Self.isQuiet(front: front, log) && changed
            } else {
                pass = Self.stepPass(quiet: Self.isQuiet(front: front, log), all: stepAll, baseKeys: caseBaseKeys,
                                     before: stepBefore ?? Set(stepAll), after: stepAfter)
            }
            stepDetail = " step before=\(stepBefore.map { $0.sorted() } ?? ["(not read)"]) after=\(stepAfter.sorted())"
                + (stepAfter.count < stepAll.count ? " card: \(labelDump(frame()))" : "")
            // Seen, not only in the tree: the headless Simulator redraws a Home Screen widget only at
            // discrete moments (2026-12-21 experiments), so the card is re-hosted (a page away and back)
            // and its words read by OCR. Recorded per case.
            if pass, scope != nil {
                let seen = stepSeen ?? []
                let keys = stepAll.filter { Self.stepButtonWords.contains($0) || caseBaseKeys.contains($0) }
                let visible = Self.stepVisible(all: stepAll, keys: keys, keyCount: { ScreenText.keys($0, in: seen).count },
                                               drawsAll: { ScreenText.drawsAll($0, in: seen) })
                pass = visible
                stepDetail += " visible(re-host OCR)=\(visible): \(ScreenText.describe(seen).prefix(160))"
                    + (lastWrapped.isEmpty ? "" : " keys drawn on two lines: \(lastWrapped)")
            }
        case "closes":
            // Positive evidence, as on the Lock Screen (re-review I-4): each of its base keys is back
            // exactly once and the step's words are gone, by live query; and the card's full read (live:
            // never a cached picture after a tap) agrees.
            pass = Self.isQuiet(front: front, log)
                && Self.liveCloses(keyCounts: closeCounts, absentDrawn: closeLeft)
                && Self.cardCloses(labels(in: frame()), baseKeys: caseBaseKeys, absent: closeAbsent)
            stepDetail = " close keys=\(closeCounts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }) left=\(closeLeft)"
            if pass, scope != nil {
                // Seen: the card, re-hosted, draws what it drew at its base (OCR of its body: the key row's
                // words as drawn, e.g. "Join + Auto" where the key says "Join and start Auto"), no step word.
                let seen = rehostedText(frame())
                let visible = Self.closeVisible(base: closeBaseSeen ?? [], after: Self.seenLines(seen),
                                                absentDrawn: ScreenText.drawsAny(closeAbsent, in: seen))
                pass = visible
                stepDetail += " visible(re-host OCR)=\(visible): \(ScreenText.describe(seen).prefix(160))"
                    + (lastWrapped.isEmpty ? "" : " keys drawn on two lines: \(lastWrapped)")
            }
        case "early":
            // Nothing sent or opened, "Tap again" drawn, and the step's own caption still on the card (a
            // blind second tap that hit the base's key instead opens another step: another caption).
            // The step stays open with "Tap again" as its caption (intent table CPW-11-EARLY; CpCardMapping) and
            // its own keys: a blind second tap that hit the base's key opens another step (other words). The
            // tree shows the redraw ~2 s late: up to 12 s, by exact counts.
            let keys = (expect["all"] as? [String] ?? []).filter { $0 != "Tap again" }
            var tapAgain = false, keysDrawn = false
            let until = Date().addingTimeInterval(12)
            repeat {
                tapAgain = liveCount("Tap again", button: false, in: frame()) > 0 || liveCount("Tap again", button: true, in: frame()) > 0
                keysDrawn = (liveDrawn(keys, baseKeys: caseBaseKeys, in: frame()) ?? []).count == keys.count
                if tapAgain && keysDrawn { break }
                Thread.sleep(forTimeInterval: 0.5)
            } while Date() < until
            // Nothing sent or opened over the whole wait, not only its first seconds (review of bf707634).
            log = stubLog(since: seq); front = frontmost()
            pass = Self.earlyPass(quiet: Self.isQuiet(front: front, log), tapAgain: tapAgain, keys: keys, keysDrawn: keysDrawn)
            stepDetail = " sent=\(log.commands.map { $0.0 } + log.services) Tap again drawn=\(tapAgain) the step's keys \(keys) drawn=\(keysDrawn)" + (pass ? "" : " card: \(labelDump(frame()))")
        case "refused":
            // The key is refused where it is: nothing sent, and the card says so in its own words.
            let words = expect["contains"] as? [String] ?? []
            // On the card itself (minor: never anywhere on screen).
            let scoped = labels(in: frame()).map(\.label)
            pass = front == "springboard" && log.commands.isEmpty && log.opens.isEmpty && !words.isEmpty
                && words.allSatisfy { w in scoped.contains { $0.contains(w) } }
        case "busy":
            // Positive evidence (review I10): the busy label is still drawn, and nothing new happened.
            let want = expect["all"] as? [String] ?? []
            let scoped = labels(in: frame()).map(\.label)
            pass = front == "springboard" && sent.isEmpty && log.opens.isEmpty && !want.isEmpty
                && want.allSatisfy { w in scoped.contains { $0.hasPrefix(w) } }
            if expect["keysSame"] as? Bool == true {   // every key the working step drew is still there (its line may count seconds)
                let keysNow = scopeFor(frame()).map { $0.buttons.count }
                pass = Self.busyStill(pass, keysBefore: busyKeys, keysNow: keysNow)
                stepDetail = " keys before=\(busyKeys.map(String.init) ?? "(unread)") after=\(keysNow.map(String.init) ?? "(unread)") card: \(scoped)"
            }
            if let was = flowBlankTaps {   // W-NEAR-WORKING: the tap landed on the catcher, on no key and not on ↻
                let taken = blankTaps() ?? -1
                if taken != was + 1 { pass = false }
                stepDetail = " taken by the catcher: \(was) → \(taken)"
            }
        case "drawn":
            let want = expect["all"] as? [String] ?? []
            let scoped = labels(in: frame()).map(\.label)
            pass = front == "springboard" && Self.isDrawn(scoped, all: want, absent: expect["absent"] as? [String] ?? [])
            if expect["quiet"] as? Bool == true { pass = pass && log.commandsBesidesRecheck.isEmpty && log.services.isEmpty && log.opens.isEmpty }   // and nothing was sent
        case "inPlace":
            // Acts on the card, proven by what it does (review I10): its words drawn, or its send.
            let want = expect["all"] as? [String] ?? []
            let scoped = labels(in: frame()).map(\.label)
            let acted = (!want.isEmpty && want.allSatisfy { w in scoped.contains { $0.hasPrefix(w) } })
                || ((expect["command"] ?? expect["service"]) != nil && log.matches(expect))
            pass = front == "springboard" && log.opens.isEmpty && acted
        case "openAppKey":
            // The key's promise on a Simulator without ChargePoint (coordinator, 2026-12-24): Hearth hands it on exactly once
            // (the case's `links`) and leaves the front to the app it opened; nothing is sent, and the card is still there afterwards.
            let handed = Self.isHandedOver(front: front, fault: linked.fault)
            var cardStays = true
            if front != "springboard" {
                home()
                if let relocate = cardRelocate {
                    let f = relocate(); cardStays = f != nil
                    if let f { cardCache = f; rebaselineHome() }   // the proof re-taken, as restore() does (fix A)
                } else { cardStays = currentMarker == nil }
            }
            pass = handed && log.commands.isEmpty && log.services.isEmpty && cardStays
        case "sends":
            let want = Self.counting(expect, openings: tileOpenings?.sent)
            pass = front == "springboard" && log.opens.isEmpty && log.matches(want)
            if let was = waitingBlankTaps {
                let taken = blankTaps() ?? -1
                pass = pass && Self.allCaught(was: was, taken: taken, taps: waitingTaps)
                stepDetail = " the \(waitingTaps) taps while it waited taken by the catcher: \(was) → \(taken)" + (rowLanding.map { (Self.allCaught(was: was, taken: taken, taps: waitingTaps) ? "; caught while the row was changing:" : "; NOT CAUGHT while the row was changing:") + $0 } ?? "")
            }
            if let was = flowBlankTaps, heldTimes == nil {   // a tap beside a live key while the first one's answer waits: one command alone doesn't show it landed on none
                let taken = blankTaps() ?? -1
                pass = pass && Self.allCaught(was: was, taken: taken, taps: 1)
                stepDetail = " taken by the catcher: \(was) → \(taken)"
            }
            if let tile = tileOpenings {
                stepDetail += " \(tile.sent) commands of its own; a key again after " + tile.back.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " s"
            }
            if !tileWords.isEmpty { stepDetail += "; " + tileWords.joined(separator: "; ") }
            if expect["secondAfter"] != nil {
                let times = log.serviceTimes
                if let why = StubLog.spacingFault(expect, times: times) { pass = false; stepDetail += " " + why }
                else { stepDetail += String(format: " the second send came %.1f s after the first", times[1] - times[0]) }
            }
            if expect["turns"] as? Bool == true {
                if let turn = tile?.turn { stepDetail += Self.tileNote(turn) }
                if pass, tile?.turn?.seconds == nil { pass = false; titleMiss = tile?.miss ?? "TILE: its new state was never looked for" }
            }
            if let then = expect["then"] as? [String] {
                // What the card says once the command went through: these keys, and the step gone. Up to 20 s (the redraw is
                // WidgetKit's), then the log again: still that one command.
                let until = Date().addingTimeInterval(20)
                var counts: [String: Int] = [:]
                repeat {
                    counts = Dictionary(uniqueKeysWithValues: (then + Self.stepButtonWords.sorted()).map { ($0, liveCount($0, button: true, in: frame())) })
                    if Self.afterSend(counts, then: then) { break }
                    Thread.sleep(forTimeInterval: 0.5)
                } while Date() < until
                log = stubLog(since: seq); front = frontmost()
                pass = pass && front == "springboard" && log.opens.isEmpty && log.matches(expect) && Self.afterSend(counts, then: then)
                stepDetail += " then drawn=\(Self.describeCounts(counts))"
            }
            if let held = heldTimes {   // the second tap: taken by the key, refused by the app
                let was = flowBlankTaps ?? -1, taken = blankTaps() ?? -1
                pass = pass && Self.secondTap(log: log, expect: expect, was: was, taken: taken, refused: held.refused)
                stepDetail = String(format: " first command sent at %.2f, second tap from %.2f to %.2f (%.1f to %.1f s later), refused in the app's log: %@, taken by the catcher: %d → %d",
                                    held.sent, held.tapping, held.tapped, held.tapping - held.sent, held.tapped - held.sent, held.refused ? "once" : "no", was, taken)
            }
        case "opensApp", "exception":
            let want = expect["screen"] as? String ?? ""
            // Hearth's own sheet, and no other app opened on the way (minor, re-review).
            pass = Self.opensAppPass(front: front, screen: screen, log: log, expect: expect)
            if pass, let title = expect["title"] as? String {   // APP-SHEETS: its own title, inside that sheet
                pass = pageShows(want, title, wait: 3)
                if !pass { titleMiss = "title '\(title)' not in screen.\(want); the app draws \(appLabels().prefix(15))" }
            }
            if let id = expect["notice"] as? String {   // which notice it was, what its page read, and that it doesn't come back
                let reads = expect["readsAfter"] as? [String] ?? [], until = Date().addingTimeInterval(10)
                var fault = Self.noticeFault(stubLog(since: seq).entries, id: id, reads: reads)
                while fault != nil, Date() < until { Thread.sleep(forTimeInterval: 0.5); fault = Self.noticeFault(stubLog(since: seq).entries, id: id, reads: reads) }
                let again = noticeTitle.map { title in
                    springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 5)
                } ?? true
                // After every notice, 10 s in which nothing more may be sent (`verdictFault` reads the log after them).
                Thread.sleep(forTimeInterval: max(0, 10 - Date().timeIntervalSince(noticeTappedAt)))
                if again { fault = [fault, "the notice came again after its tap"].compactMap { $0 }.joined(separator: "; ") }
                pass = pass && fault == nil
                stepDetail += fault.map { " " + $0 } ?? " its id \(id), read again: \(reads.joined(separator: ", ")), and it didn't come back"
                log = stubLog(since: seq); noticeTitle = nil
            }
            if pass, let absent = expect["absentText"] as? String {
                pass = !hearth.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", absent)).firstMatch.exists
            }
        case "opensUrl":
            let want = expect["url"] as? String ?? ""
            // Noted by the app, or (a SwiftUI openURL the app can't note) Safari in front SHOWING the
            // expected host (review minor: Safari merely in front proved nothing).
            let host = expect["safariHost"] as? String ?? ""
            pass = log.opens.contains { $0.hasPrefix(want) }
                || (front == "safari" && !host.isEmpty && others.first(where: { $0.0 == "safari" }).map { _, safari in
                    safari.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", host, host)).firstMatch.exists
                } == true)
        default: pass = false
        }
        // Review item 1: "stays on the Home Screen" is proven, not inferred from which known apps are
        // NOT in front: the card's own marker text must still be on screen and hittable.
        // A card read the judge made that lost elements can't prove anything (quick check of 5e1d4b75:
        // a fallback that dropped "Not yet" would pass a close).
        if !readFaults.isEmpty { pass = false }
        if landing.missed { pass = false }
        if linked.fault != nil { pass = false }
        if let why = linked.fault { NSLog("TAPMATRIX %@", why) }
        if rehostFault != nil { pass = false }   // a picture or a sighting that needed a re-host it couldn't prove
        let onHome = ["noop", "reads", "step", "closes", "early", "sends", "refused", "inPlace", "busy", "drawn"].contains(outcome) ? cardShowing() : true
        // (openAppKey proves its card is back above, after returning to the Home Screen.)
        if !onHome { pass = false }
        let last = provenLog(since: seq), sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome,
                                                                expect: Self.counting(expect, openings: tileOpenings?.sent), front: front, judged: log, last: last, seq: seq)
        let first = waitingBlankTaps == nil ? nil : Self.wrongCommand(expect: expect, steps: [], tiles: tileOpenings?.sent, log: last)
        if first != nil { pass = false }
        if sealed != nil { pass = false }
        let fault = Self.led(by: first, readFaults.first ?? rehostFault ?? Self.harnessFault(sealed, last))
        let detail = (first.map { $0 + "; " } ?? "") + "front=\(front) screen=\(screen ?? "-") sent=\(sent)\(Self.lateNote(sent, last.commands.map { $0.0 } + last.services)) opens=\(log.opens) reads=\(log.reads) changed=\(changed) onHome=\(onHome) read=\(lastReadPath.isEmpty ? "pre-tap" : lastReadPath)"
            + stepDetail + Self.gapNote(doubleTapGap) + (seenNote ?? "") + (doubleTapMarks ?? "") + (alertNote ?? "")
            + (blindTap.map { " the second tap was blind at the base's '\($0)' key slot (step not yet in AX)" } ?? "")
            + (rehostFault.map { " RE-HOST FAULT: \($0)" } ?? "") + (titleMiss.map { " " + $0 } ?? "")
            + (readFaults.isEmpty ? "" : " READ FAULT: \(readFaults.joined(separator: "; "))") + (sealed.map { " " + $0 } ?? "") + Self.silentNote(sealed, last)
        record(gid: gid, row: row, target: target, pass: pass, detail: detail, outcome: outcome,
               facts: facts(tapped: true, front: front, screen: screen, log: last, fault: fault).merging(Self.tileFacts(tile?.turn)) { own, _ in own })
        if !pass {
            Render.shot("tapmatrix__\(gid)__\(row)__\(Self.slug(target))", group: "tap-matrix", reached: "\(gid) \(target)",
                        shows: detail, source: "SpringBoard")
        }
    }

    /// The sheet in front, once it has settled (the same identifier twice, 0.8 s apart): a sheet
    /// still animating in, or replaced by another, never counts.
    private func currentScreen() -> String? {
        let query = hearth.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'screen.' AND NOT (identifier == 'screen.home')"))
        let homeQuery = hearth.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'screen.home'"))
        func read() -> String? {
            // The topmost presented sheet (round-4 minor): of the screens drawn, the one that takes taps;
            // nested sheets list under their presenter, so the last one when several do.
            let shown = (0..<min(query.count, 6)).map { query.element(boundBy: $0) }.filter(\.exists)
            // One screen drawn is the one on top: only several are told apart by which takes taps.
            if let top = (shown.count > 1 ? shown.last { liveRead($0)?.1 == true } : nil) ?? shown.last { return String(top.identifier.dropFirst("screen.".count)) }
            return homeQuery.firstMatch.exists ? "home" : nil
        }
        let deadline = Date().addingTimeInterval(4)
        var last = read()
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.8)
            let now = read()
            if now != nil && now == last { return now }
            last = now
        }
        return nil
    }

    // MARK: - Reset between cases

    /// The card back at its stage's base: false when it can't be shown to be (then no case is judged on it:
    /// review of bf707634).
    @discardableResult
    private func ensureBase(frame: () -> CGRect, base: String, reseed: () -> Void) -> Bool {
        awaitCatcherRead()
        if base.isEmpty {   // no pixel base (the island): close any open step by its own cancel
            for word in ["Not yet", "Cancel"] { if let b = button(word, in: frame()), b.tap() { Thread.sleep(forTimeInterval: 1.5) } }
            return true
        }
        // At its base: by the card's live elements where it has a scope (the headless display holds a
        // widget's old picture, so its pixels can't tell a step or a new stage, 2026-12-21), else pixels.
        func atBase() -> Bool {
            if let sig = baseSignature {
                guard let now = liveSignature(frame()) else { return false }
                if now == sig { return true }
                guard let line = stillSaid, Self.oneTextMore(now, than: sig), liveCount(line, button: false, in: frame()) == 1 else { return false }
                NSLog("TAPMATRIX base: every key as before, and one text more: '%@'", line)
                return true
            }
            return bodyHash(frame()) == base
        }
        if atBase() { return true }
        // A step left open: its own cancel (not a judged tap), then the stage again if needed. Found by
        // count and one live key, never by a whole-card read: a step's caption text has no hit point, and
        // asking its hittability ends the method (rerun G: "Not yet" StaticText).
        for word in ["Not yet", "Cancel"] {
            let key = scope == nil ? button(word, in: frame())
                : liveCount(word, button: true, in: frame()) == 1
                    ? liveTarget(word, in: frame()) : nil
            if let key, key.tap() { Thread.sleep(forTimeInterval: 2.5) }
        }
        let deadline = Date().addingTimeInterval(settleWait)
        while Date() < deadline {
            if atBase() { return true }
            Thread.sleep(forTimeInterval: 1)
        }
        reseed()
        guard baseSignature != nil else { return true }   // a pixel base only (no scope): as before, re-seeded
        let after = Date().addingTimeInterval(12)
        while Date() < after {
            if atBase() { return true }
            Thread.sleep(forTimeInterval: 1)
        }
        baseFault = "the stage's base isn't on screen after a re-seed (signature \(liveSignature(frame()) ?? []), base \(baseSignature ?? []))"
        NSLog("TAPMATRIX %@", baseFault ?? "")
        return false
    }

    /// How long ensureBase waits for the card to come back by itself before it seeds the stage again.
    private var settleWait: TimeInterval = 12

    /// Why the last ensureBase couldn't show the base (recorded as the case's fault).
    private var baseFault: String?

    /// The current group's marker (the card's site, a widget's marker text); nil off the Home Screen.
    var currentMarker: String?

    /// The card is on screen: SpringBoard is in front (only then is the Home Screen in its tree) and
    /// the current page holds the widget with the group's marker (review item 1).
    func cardShowing() -> Bool {
        guard currentMarker != nil else { return true }
        // Any app in front covers the dock: its strip of pixels must equal the Home Screen's.
        guard !homeBase.isEmpty else { return false }
        let now = homeStrip()
        if now.hash != homeBase { keepStrip(now.image, "judged-not-home") }
        return now.hash == homeBase
    }

    /// The Home Screen's dock strip, as pixels (it changes whenever any app is in front), and its picture.
    private func homeStrip() -> (hash: String, image: CGImage?) {
        let f = springboard.frame
        return regionPicture(CGRect(x: 0, y: f.height - 125, width: f.width, height: 95))
    }

    /// The dock strip the group's cases are compared with, and the one its Home Screen drew first, card in view.
    private var homeBase = "", homeFirst = "", strips = 0

    /// Takes the group's first strip.
    private func startHomeBase(_ gid: String) {
        stripGroup = gid
        let strip = homeStrip()
        homeBase = strip.hash; homeFirst = strip.hash; keepStrip(strip.image, "first")
    }
    private func endHomeBase() { homeBase = ""; homeFirst = "" }
    private var stripGroup = ""

    /// Every strip taken to compare with, and every one that differed, is kept with its reason (2026-12-22: 18 taps
    /// were judged "not on the Home Screen" against a strip nobody could look at).
    private func keepStrip(_ image: CGImage?, _ why: String) {
        strips += 1
        let name = String(format: "homestrip__%03d__", strips) + "\(Self.slug(stripGroup))__\(why)"
        NSLog("TAPMATRIX %@", name)
        guard let image, let data = UIImage(cgImage: image).pngData() else { return NSLog("TAPMATRIX %@: no picture", name) }
        do { try data.write(to: Render.outputDir.appendingPathComponent(name + ".png")) } catch { NSLog("TAPMATRIX %@ not kept: %@", name, "\(error)") }
    }

    /// Whether EVERY one of `labels` is drawn.
    func drawnAll(_ labels: [String]) -> Bool {
        labels.allSatisfy { springboard.descendants(matching: .any).matching(NSPredicate(format: "label == %@", $0)).firstMatch.exists }
    }

    /// Whether any of `labels` is drawn (by query: a label that exists anywhere on screen).
    func drawn(_ labels: [String], contains: Bool = false) -> Bool {
        let format = contains ? "label CONTAINS %@" : "label == %@"
        return labels.contains { springboard.descendants(matching: .any).matching(NSPredicate(format: format, $0)).firstMatch.exists }
    }

    /// The card's body, as pixels: right of the rail (its clock ticks) and under the header (its
    /// "Checked" stamp), so only a real redraw (a step, a working key, a new stage) changes it.
    func bodyHash(_ card: CGRect) -> String {
        guard card.width > 0 else { return "" }
        let rail = card.width * 0.38
        return regionHash(CGRect(x: card.minX + rail, y: card.minY + 30, width: card.width - rail - 4, height: card.height - 34))
    }

    /// The card's live elements at its base, by digit shape (sorted), for ensureBase; nil without a scope.
    private var baseSignature: [String]?
    /// The line a failed or unanswered command leaves on its card for 5 minutes, whatever is read then (CpBrainCommandFeedback.failureShownFor),
    /// in the groups that name one (`mayStillSay`): the next case starts on that card.
    private var stillSaid: String?

    /// Two signatures alike in every key and in the number of keys, the first with exactly one text more (pure, self-tested).
    static func oneTextMore(_ now: [String], than base: [String]) -> Bool {
        guard now.count == base.count, now.dropLast() == base.dropLast(), let a = now.last, let b = base.last, a.hasPrefix("texts="), b.hasPrefix("texts="),
              let more = Int(a.dropFirst(6)), let less = Int(b.dropFirst(6)) else { return false }
        return more == less + 1
    }
    /// The base's keys the signature counts (set with it).
    private var signatureKeys: [String] = []
    func liveSignature(_ frame: CGRect) -> [String]? {
        // By query counts (no snapshot: one of a card with a step up took >12 s, rerun E): each base key's
        // and each step key's count, and how many keys and texts the card has.
        guard let scope = scopeFor(frame) else { return nil }
        let keys = Set(signatureKeys).union(Self.stepButtonWords).sorted()
        return keys.map { "b:\($0)=\(scope.buttons.matching(NSPredicate(format: "label == %@", $0)).count)" }
            + ["buttons=\(scope.buttons.count)", "texts=\(scope.staticTexts.count)"]
    }

    private var widgetFamily = "medium"
    private var cardCache: CGRect?
    private var cardRelocate: (() -> CGRect?)?

    /// Wait until the card's picture holds still (two equal hashes 0.8 s apart), up to 8 s.
    private func settle(_ f: CGRect) {
        guard f.width > 0 else { return }
        var last = regionHash(f)
        let until = Date().addingTimeInterval(8)
        while Date() < until {
            Thread.sleep(forTimeInterval: 0.8)
            let now = regionHash(f)
            if now == last { return }
            last = now
        }
        NSLog("TAPMATRIX card didn't settle in 8 s")
    }

    /// The card was just found again on the Home Screen: re-take the dock-strip proof from here.
    private func rebaselineHome() {
        guard Self.mayRebaseline(front: frontmost(), cardFound: true) else { return }   // the callers just found the card
        var last: CGImage?
        let taken = Self.retakenBase(first: homeFirst, now: { Date().timeIntervalSinceReferenceDate },
                                     read: { let s = self.homeStrip(); last = s.image; return s.hash }, pause: { Thread.sleep(forTimeInterval: 0.5) })
        homeBase = taken.base; keepStrip(last, taken.why)
    }

    /// The strip to compare with after an app was in front (pure, self-tested): the group's first one as soon as it is
    /// drawn again (up to 10 s), never the last one taken, which may have been caught mid-animation. A strip that stays
    /// another (page dots for the search pill) is taken only when it held still for the last 2 s. "": none, and no tap passes.
    static func retakenBase(first: String, now: () -> TimeInterval, read: () -> String, pause: () -> Void) -> (base: String, why: String) {
        let start = now()
        var last = "", since = start, at = start
        repeat {
            let strip = read()
            at = now()
            if strip == first, !strip.isEmpty { return (first, "retaken-as-first") }
            if strip != last { last = strip; since = at }
            pause()
        } while now() - start < 10
        return at - since >= 2 && !last.isEmpty ? (last, "retaken-another") : ("", "retaken-never-still")
    }

    /// The dock-strip proof may be re-taken only from the Home Screen itself, with the card on it: never
    /// from an app in front, whose own pixels would then count as the Home Screen.
    static func mayRebaseline(front: String, cardFound: Bool) -> Bool { front == "springboard" && cardFound }

    private func restore(gid: String, frame: () -> CGRect, base: String, reseed: () -> Void) {
        if frontmost() != "springboard" {
            home()
            if let relocate = cardRelocate, let f = relocate() {
                cardCache = f
                // Back on the Home Screen with the card found again: the dock strip can come back drawn
                // differently (page dots for the search pill), so the "on the Home Screen" proof is
                // re-taken here, from a state the card itself proves (recorded run 1: one app coming
                // forward failed every later case of its group).
                rebaselineHome()
            }
        }
        if let since = resetSeq { resetAlarm(since: since, gid: gid, frame: frame, reseed: reseed) }
    }

    /// The stub log's place since when the alarm card's commands are counted; nil: not the alarm card.
    private var resetSeq: Int?

    /// The case under way put a record into Hearth's store, or tried to (`alarmRecord`: write).
    private var wroteRecord = false

    enum CleanUp: Equatable { case nothing, command, record }

    /// What a case leaves to be taken away: the command it sent; or, nothing sent, the record it wrote (345's red run: the next method started on it).
    static func cleanUp(sent: [String], wrote: Bool) -> CleanUp { !sent.isEmpty ? .command : wrote ? .record : .nothing }

    /// Why a group whose cases clear or write the alarm's record may not start: the card still says what a case before it left (345's red
    /// run: the cards after the first clear never looked like that start again). `keys`: the card's keys at the start. nil: clean.
    static func startFault(_ cases: [[String: Any]], keys: [String]) -> String? {
        let own = cases.contains { (($0["target"] as? [String: Any])?["steps"] as? [[String: Any]] ?? []).contains { $0["alarmRecord"] != nil } }
        let left = keys.filter { $0.hasPrefix("Try again") || $0.hasPrefix("Check again") && $0 != "Check again" }   // the plain one is the header's
        return own && !left.isEmpty ? "HARNESS FAULT: start not clean, nothing tapped: \(left.joined(separator: "; "))" : nil
    }

    /// Services that leave an operation on the alarm card (its panel, its door, its garage).
    static func leavesOperation(_ services: [String]) -> [String] {
        services.filter { s in ["alarm_control_panel.", "lock.", "cover."].contains { s.hasPrefix($0) } }
    }

    /// The alarm card keeps a command that wasn't confirmed ("Didn't arm", "Try again") until its next one
    /// (QA-174, a product bug, judged by its own cases), so a case that sent one would hand it to the next.
    /// The app's own DEBUG-only `-tapMatrixStubOff` forgets the connection and that command with it; then the
    /// group's seed again. Each reset is written down with what it cleared. Two launches, inside the limit.
    private func resetAlarm(since: Int, gid: String, frame: () -> CGRect, reseed: () -> Void) {
        let log = stubLog(since: since)
        guard log.readable else {
            return record(gid: gid, row: "*", target: "alarm state", pass: false, detail: "LOG FAULT: the stub's log couldn't be read before the reset")
        }
        let sent = Self.leavesOperation(log.services), wrote = wroteRecord
        wroteRecord = false
        switch Self.cleanUp(sent: sent, wrote: wrote) {
        case .nothing: return
        case .command: break
        case .record:
            // No RESET row: that one means a tap sent a command. The stub's log says "cleared". Only Hearth's store is clean now: a failed step's own
            // re-seed ran before this, so the card may show the old key until its next read. startFault guards the next start.
            if stubAnswer("/_stub/alarm-record", ["do": "clear"])?["ok"] as? Bool != true {
                record(gid: gid, row: "*", target: "alarm state", pass: false, detail: "HARNESS FAULT: the record this case wrote couldn't be taken away")
            }
            return
        }
        let keys = labels(in: frame()).filter(\.isButton).map(\.label)
        launch(["-tapMatrixStubOff"], appearance: .dark, demoHouse: false).terminate()
        reseed()
        let after = stubLog(since: since), late = Self.sentInReset(readable: after.readable, before: sent, now: Self.leavesOperation(after.services))
        resetSeq = after.readable ? after.end : stubSeq()   // from exactly there, so nothing falls between the two
        if let late { record(gid: gid, row: "*", target: "alarm state", pass: false, detail: late) }
        // It means a tap sent a command (review of d140f8d2): in a scoped run none may, in a full run only its case's own.
        let fine = !scoped && Self.expected(sent, by: operations)
        write(gid: gid, row: "RESET", target: "alarm state", result: fine ? "reset" : "failed",
              detail: "cleared the operation of \(sent.joined(separator: ", ")); the card's keys then: \(keys.joined(separator: ", "))",
              facts: ["sent": sent, "expected": operations])
    }

    /// A command sent while the reset ran, after its case was judged (pure, self-tested); nil: none, and the log says so.
    static func sentInReset(readable: Bool, before: [String], now: [String]) -> String? {
        guard readable else { return "LOG FAULT: the stub's log couldn't be read after the reset" }
        return now.sorted() == before.sorted() ? nil : "SENT DURING THE RESET: \(now.joined(separator: ", ")), before it \(before.joined(separator: ", "))"
    }

    /// The alarm, lock and garage commands the case under way may send, and which key sends which (the alarm card's own rules).
    private var operations: [String] = []
    private lazy var operationKeys: [String: String] = {
        let rules = (groups.first { $0["id"] as? String == "w:Home Alarm" }?["discover"] as? [String: Any])?["rules"] as? [[String: Any]] ?? []
        return Dictionary(rules.compactMap { r in
            guard let m = r["match"] as? String, let service = (r["expect"] as? [String: Any])?["service"] as? String else { return nil }
            return (m.trimmingCharacters(in: CharacterSet(charactersIn: "^$")), service)
        }, uniquingKeysWith: { a, _ in a })
    }()

    /// One command for each key the case taps (a "Try again" is its key again), or the one it names.
    static func operations(of target: [String: Any], expect: [String: Any], keys: [String: String]) -> [String] {
        let taps = target["kind"] as? String == "flow" ? (target["steps"] as? [[String: Any]] ?? []).compactMap { $0["tap"] as? String }
            : [target["label"] as? String].compactMap { $0 }
        var out = taps.compactMap { tap in
            keys[tap.replacingOccurrences(of: "^Try again[:,] ", with: "", options: .regularExpression)]
        }
        if let service = expect["service"] as? String, !leavesOperation([service]).isEmpty, !out.contains(service) { out.append(service) }
        // A Goodnight run's own commands, as its case names them.
        out += (target["steps"] as? [[String: Any]] ?? []).compactMap { $0["goodnight"] as? [String: Any] }.flatMap { leavesOperation($0["sends"] as? [String] ?? []) }
        // The one case whose command Hearth itself sends again (W-ALARM-SAFETY-ARM, #333): exactly as often as it says. The table's
        // tests let no other case have `secondAfter`.
        if expect["secondAfter"] != nil, let service = expect["service"] as? String, let count = expect["count"] as? Int {
            while out.filter({ $0 == service }).count < count { out.append(service) }
        }
        return out
    }

    /// Every command sent is one the case may send, each at most as often.
    static func expected(_ sent: [String], by operations: [String]) -> Bool {
        var left = operations
        return !sent.isEmpty && sent.allSatisfy { s in left.firstIndex(of: s).map { left.remove(at: $0) } != nil }
    }

    // MARK: - The Live Activity, the island, the compact island

    /// The Lock Screen card is one cell with no accessible children (probe P2, 2026-12-20): its keys
    /// are tapped where the card's own layout draws them (`beaconSplit`, 160 pt, the key row at the
    /// foot), and what it draws is read as a pixel hash of the key row (the rail's clock ticks).
    private func runLiveActivity(_ group: [String: Any], gid: String, seed: [String: Any]) {
        scope = nil
        let start = { () -> Bool in
            guard seed["liveSeam"] as? Bool == true else { return self.seedStage(seed, foreground: 5) }
            if seed["stubFirst"] as? Bool == true {   // the links a tap opens are told to the stub this launch names
                guard self.postStage(seed) else { return false }
                let first = self.launch(["-tapMatrixStub", self.config.stub.absoluteString], appearance: .dark, demoHouse: false)
                Thread.sleep(forTimeInterval: 5); self.answerHearthPermissions(wait: 0); first.terminate()
            }
            // The DEBUG seam's activity: the stage's content with its origin dropped (CpCardStageLiveScreen).
            let app = self.launch(["-cpCardStage", seed["stage"] as? String ?? ""], appearance: .dark, demoHouse: false)
            Thread.sleep(forTimeInterval: 5); app.terminate(); return true
        }
        guard start() else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stage not seeded") }
        home(); lockAndWake()
        guard let cell = lockCell() else {
            Render.shot("tapmatrix__\(gid)__no-lock-card", group: "tap-matrix", reached: gid, shows: "no Live Activity", source: "SpringBoard")
            unlock()
            return record(gid: gid, row: "*", target: "locate", pass: false, detail: "no Live Activity cell on the Lock Screen")
        }
        allowLiveActivities()
        // The cell's frame is in the Lock Screen list's own space (probe P2: it reads y 0 while the
        // card is drawn under the clock): the list's top on this device is added.
        // Where the card is: its site line found by OCR (recorded rerun: it sat ~100 pt below the old
        // constant); the constant only when the site isn't drawn (a notice).
        var top = Self.lockListTop + cell.minY
        if let site = ScreenText.find(Self.site, in: ScreenText.read(springboard.frame)).first(where: { $0.minY > 200 }) {
            top = site.minY - Self.lockSiteInset
        }
        let card = CGRect(x: cell.minX, y: top, width: cell.width, height: 160)
        let stageKeys = seed["keys"] as? [String] ?? []
        let reseed = { self.unlock(); _ = start(); self.home(); self.lockAndWake() }
        let baseRow = regionHash(keyRow(card))
        // The stage's own keys must be drawn (by OCR) before anything is judged on it.
        let drawnBase = readCard(card)
        let baseRowText = readKeys(card)
        guard stageKeys.allSatisfy({ ScreenText.keys($0, in: baseRowText).count == 1 }) else {
            Render.shot("tapmatrix__\(gid)__keys-not-drawn", group: "tap-matrix", reached: gid, shows: ScreenText.describe(drawnBase), source: "SpringBoard")
            unlock()
            return record(gid: gid, row: "*", target: "stage keys", pass: false,
                          detail: "the Live Activity doesn't draw its keys \(stageKeys) (OCR read: \(ScreenText.describe(drawnBase)))")
        }
        let foreign = (seed["notKeys"] as? [String] ?? []).filter { !ScreenText.keys($0, in: baseRowText).isEmpty }
        guard foreign.isEmpty else {
            Render.shot("tapmatrix__\(gid)__foreign-key", group: "tap-matrix", reached: gid, shows: ScreenText.describe(drawnBase), source: "SpringBoard")
            unlock()
            return record(gid: gid, row: "*", target: "stage keys", pass: false,
                          detail: "the Live Activity draws \(foreign), no key of this state (OCR read: \(ScreenText.describe(drawnBase)))")
        }
        if seed["contentSize"] != nil {   // another text size: its card is kept, green or red
            Render.shot("tapmatrix__\(gid)__as-drawn", group: "tap-matrix", reached: gid, shows: ScreenText.describe(drawnBase), source: "SpringBoard")
        }
        var ranOut = false, used = false
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            let row = c["row"] as? String ?? "?"
            let target = c["target"] as? [String: Any] ?? [:]
            // A card whose time runs out is made anew for each case, with its whole time before it.
            // So is one whose command went out, also where its keys look as before: on the same offer Hearth holds a Leave or Snooze for as long
            // as that command counts (QA-182).
            let again = ranOut || used; ranOut = seed["endsIn"] != nil; used = Self.sendsCommand(c); timeUpNote = ""
            if again || regionHash(keyRow(card)) != baseRow { reseed() } else if !stepClosed() {
                record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: the stub didn't forget the step before"); continue
            }
            guard stageShown else { record(gid: gid, row: row, target: describe(target), pass: false, detail: Self.notShown); continue }
            var before = regionHash(keyRow(card)), seq = caseStart()
            lockCaseSeq = seq
            let steps: [[String: Any]] = target["kind"] as? String == "flow" ? (target["steps"] as? [[String: Any]] ?? [])
                : [["tap": target["label"] as? String ?? ""]]
            // Every key, the first and each later one, is found where the card draws its word (OCR):
            // a later key found proves the step before it opened (review C1: no predicted key rows).
            var failure: String?, taps: [String] = [], provenByWords = false
            lastAmbiguity = nil; setupFault = nil; lockClosing = ""
            for step in steps where failure == nil {
                if let label = step["tap"] as? String {
                    guard let at = lockKey(label, in: card) else {
                        failure = "key '\(label)' isn't drawn\(taps.isEmpty ? "" : " after \(taps)") (OCR read: \(ScreenText.describe(readCard(card))))"
                        break
                    }
                    lockTappedAt = Date().timeIntervalSince1970
                    tap(CGPoint(x: at.midX, y: at.midY)); taps.append(label)
                } else if let label = step["tapWhere"] as? String {
                    // Where the stage drew this key: the question draws its answer there. Not waited for (reading the card takes longer than
                    // the question's first second, and the old key is read until then: LA-11-EARLY, 2026-12-24); the verdict still needs its words.
                    let drawn = ScreenText.keys(label, in: baseRowText)
                    guard drawn.count == 1 else { failure = "no one place of the stage's '\(label)'"; break }
                    // The question must be drawn in a picture before the tap (reviewer, 2026-12-24): the key row's first change, read afterwards.
                    let row = keyRow(card), until = lockTappedAt + 0.95
                    var seen: (hash: String, image: CGImage?) = (before, nil)
                    while seen.hash == before, Date().timeIntervalSince1970 < until { seen = regionPicture(row) }
                    guard seen.hash != before, Date().timeIntervalSince1970 < until else { failure = "NOT PROVEN: no tap was made: the question wasn't drawn within 0.95 s of the first tap"; break }
                    let first = lockTappedAt
                    lockTappedAt = Date().timeIntervalSince1970
                    earlyGap = String(format: " %.2f s between the starts of the two taps", lockTappedAt - first)
                    tap(CGPoint(x: drawn[0].midX, y: drawn[0].midY)); taps.append("the place of '\(label)'")
                    keepImage(seen.image, "before-the-early-tap-\(currentCase ?? "-")")
                    guard let image = seen.image, !ScreenText.keys("Not yet", in: ScreenText.recognize(image, region: row)).isEmpty else {
                        failure = "NOT PROVEN: the picture before the second tap doesn't show the question"; break
                    }
                } else if let label = step["waitKey"] as? String {
                    // Its key again after a command nobody answered: waited for, never forced.
                    let limit = step["within"] as? Double ?? 60, asked = Date()
                    var at = lockKey(label, in: card)
                    while at == nil, lastAmbiguity == nil, Date().timeIntervalSince(asked) < limit { at = lockKey(label, in: card) }
                    guard at != nil else {
                        lastAmbiguity = lastAmbiguity ?? "NOT TAPPED: '\(label)' couldn't be tapped again within \(Int(limit)) s"
                        failure = "the key '\(label)' didn't come back after \(taps) (OCR read: \(ScreenText.describe(readCard(card))))"; break
                    }
                } else if let label = step["lateTap"] as? String {
                    // The step is over but still drawn: iOS redraws the card late (QA-430). Its answer is tapped all the same.
                    Thread.sleep(forTimeInterval: max(0, lockTappedAt + Self.lateAfter - Date().timeIntervalSince1970))
                    guard ScreenText.drawsAny(["Not yet"], in: ScreenText.read(card)) else {
                        failure = "NOT TAPPED: the step had closed by itself within \(Int(Self.lateAfter)) s, so no tap could be late"; lastAmbiguity = failure; break
                    }
                    guard let at = lockKey(label, in: card) else { failure = "the open step's '\(label)' isn't drawn after \(taps)"; break }
                    lockTappedAt = Date().timeIntervalSince1970
                    tap(CGPoint(x: at.midX, y: at.midY)); taps.append(label)
                } else if let close = step["closesIn"] as? [String: Any] {
                    let gone = close["gone"] as? [String] ?? [], limit = close["within"] as? Double ?? 0
                    let timed = waitStepClosed(card, gone: gone, stageKeys: stageKeys, limit: limit)
                    lockClosing = " " + Self.closingNote(closed: timed.closed, open: timed.open, limit: limit)
                    NSLog("TAPMATRIX-CLOSING %@", "\(gid) \(currentCase ?? "?")\(lockClosing)")
                    guard timed.closed != nil else {
                        failure = "the step is still there after \(taps):\(lockClosing) (OCR read: \(ScreenText.describe(ScreenText.read(card))))"; break
                    }
                } else if step["reveal"] as? Bool == true {
                    guard stubPost("/_stub/reveal", [:]) else { failure = "HARNESS FAULT: the stub had no hidden request to show"; lastAmbiguity = failure; break }
                } else if let old = step["timeUp"] as? [String] {
                    failure = timeUp(old: old, new: step["thenKeys"] as? [String] ?? [], tapping: step["tapOld"] as? String, within: step["within"] as? Double ?? 0, card: card)
                    if step["tapOld"] != nil, failure == nil { taps.append("(at the time) " + (step["tapOld"] as? String ?? "")) }
                } else if let wait = step["wait"] as? Double {
                    Thread.sleep(forTimeInterval: wait)
                } else if let word = step["tapWorking"] as? String {
                    // The command's own word in the key row ("Accepting…"): the one line there that ends in "…".
                    let words = readKeys(card).filter { Self.isWorkingWord($0.text) }
                    guard words.count == 1 else {
                        failure = "\(words.count) working words in the key row after \(taps) (OCR read: \(ScreenText.describe(readCard(card))))"; break
                    }
                    guard Self.isWorkingWord(words[0].text, of: word) else {
                        failure = "the key row says '\(words[0].text)', not '\(word)', after \(taps)"; break
                    }
                    var at = CGPoint(x: words[0].frame.midX, y: words[0].frame.midY)
                    if let left = step["leftOf"] as? Double {   // the ring drawn before the word: the screen just before the tap, the spot marked, is its only proof
                        at.x = words[0].frame.minX - left
                        guard let id = currentCase, let shown = Self.marked(XCUIScreen.main.screenshot().image, at: at) else { failure = "NOT TAPPED: no picture of the ring"; lastAmbiguity = failure; break }
                        let name = (1...).lazy.map { Self.spotName(id, $0) }.first { !FileManager.default.fileExists(atPath: Render.outputDir.appendingPathComponent($0).path) } ?? ""
                        do { try shown.write(to: Render.outputDir.appendingPathComponent(name), options: .withoutOverwriting) } catch { failure = "NOT TAPPED: the ring's picture wasn't saved: \(error)"; lastAmbiguity = failure; break }
                        NSLog("TAPMATRIX-SPOT %@", "\(at), \(left) pt left of '\(words[0].text)' \(words[0].frame), picture \(name)")
                    }
                    tap(at); taps.append(words[0].text)
                } else if step["mark"] as? Bool == true {
                    // What is judged starts here (the steps before it set the state up, as on the widget).
                    seq = mark(since: seq, step: step); before = regionHash(keyRow(card))
                } else if let words = step["expectDrawn"] as? [String] {
                    // The step is proven open by its own words before anything else (LA-X-STALE, re-review I-4).
                    var drawn = readCard(card)
                    let until = Date().addingTimeInterval(3)
                    while !ScreenText.drawsAll(words, in: drawn) && Date() < until {   // it may still be drawing
                        Thread.sleep(forTimeInterval: 0.5); drawn = readCard(card)
                    }
                    guard ScreenText.drawsAll(words, in: drawn) else {
                        failure = "the step isn't drawn after \(taps): no \(words) (OCR read: \(ScreenText.describe(drawn)))"
                        break
                    }
                    provenByWords = true
                }
            }
            if let failure {
                // As on the widget: the key row's lines, all of them, exactly; anything misread is no symptom.
                let front = frontmost(), log = provenLog(since: seq)
                let fault = lastAmbiguity ?? (lockCell() == nil ? "the Live Activity isn't showing" : nil) ?? Self.logFault(log)
                let keys = readKeys(card).map(\.text).sorted()
                record(gid: gid, row: row, target: describe(target), pass: false, detail: failure,
                       facts: facts(tapped: !taps.isEmpty, front: front, screen: nil, log: log, keys: keys, fault: fault))
                if frontmost() != "springboard" { home(); lockAndWake() }
                continue
            }
            // A close is judged only after a step was proven open: its answer key was found drawn and
            // is not one of the stage's own keys.
            let provenOpen = provenByWords || (taps.count >= 2 && !(stageKeys.contains(taps.last ?? "")))
            judgeLock(gid: gid, row: row, target: describe(target), expect: c["expect"] as? [String: Any] ?? [:], seq: seq,
                      before: before, card: card, stageKeys: stageKeys, provenOpen: provenOpen)
            if frontmost() != "springboard" { home(); lockAndWake() }
        }
        // The card's non-key areas: the rail, the site and body text, and blank corners.
        var points: [(String, String, CGPoint)] = [
            ("LA-ALL-TEXT", "rail", CGPoint(x: card.minX + 50, y: card.minY + 60)),
            ("LA-ALL-TEXT", "site", CGPoint(x: card.minX + 175, y: card.minY + 16)),
            ("LA-ALL-TEXT", "body", CGPoint(x: card.minX + 230, y: card.minY + 70)),
            ("LA-ALL-BLANK", "top-right", CGPoint(x: card.maxX - 12, y: card.minY + 40)),
            ("LA-ALL-BLANK", "under-rail", CGPoint(x: card.minX + 20, y: card.maxY - 8)),
            // F-109b: 3 pt above the key row, toward the caption and body.
            ("LA-ALL-EDGE", "above-keys", CGPoint(x: keyPoint(0, of: max(1, stageKeys.count), in: card).x, y: card.maxY - 4 - 34 - 3)),
        ]
        if seed["dense"] as? Bool == true {   // QA-366: what ticks on this card has no catcher of its own; tapped all over, and so is the strip over its keys
            let clocks = drawnBase.filter { $0.text.range(of: #"[0-9]+:[0-9]{2}"#, options: .regularExpression) != nil && $0.frame.maxY < card.maxY - 38 }
            points = NearPoints.dense(clocks: clocks.map(\.frame), keys: keyRow(card))
            // The lower edge of the last digit, the clock's point nearest the keys, twice (the clock is "28:07" in 30 pt, the card 349.7 pt wide).
            points += (1...2).map { ("LA-ALL-TEXT", "the last digit's lower edge, \($0)", CGPoint(x: card.minX + 78, y: card.minY + 85)) }
            Render.shot("tapmatrix__\(gid)__clock", group: "tap-matrix", reached: gid, shows: ScreenText.describe(drawnBase), source: "SpringBoard")
            if clocks.isEmpty { record(gid: gid, row: "LA-ALL-TEXT", target: "the ticking clock", pass: false, detail: "NOT PROVEN: no clock is drawn over the keys (OCR read: \(ScreenText.describe(drawnBase)))") }
        }
        let wanted = seed["points"] as? [String]   // a stage may name the ones it taps (cases.py says why); nil: all
        for (row, name, p) in points where wanted?.contains(name) ?? true {
            if regionHash(keyRow(card)) != baseRow { reseed() }
            guard stageShown else { record(gid: gid, row: row, target: "point \(name)", pass: false, detail: Self.notShown); continue }
            let before = regionHash(keyRow(card)), seq = caseStart()
            lockClosing = ""
            tap(p)
            judgeLock(gid: gid, row: row, target: "point \(name)", expect: ["outcome": "noop"], seq: seq, before: before,
                      card: card, stageKeys: stageKeys, provenOpen: false)
            if frontmost() != "springboard" { home(); lockAndWake() }
        }
        unlock()
    }

    /// When the stage's offer, hold or snooze ends (this Mac's clock, as the stub's); and what `timeUp` saw, for the case's result.
    private var stageEnds: Double?, timeUpNote = ""
    /// How long a card is watched after its time before "never" is said.
    static let timeUpWatch = 180.0
    /// A card that takes longer than this is reported, though it passes (main, QA-430: a Simulator redraws a stale card about 95 s late).
    static let timeUpLate = 120.0

    /// Hearth's records of the tap made last (`lockTappedAt`), waited for up to 12 s (a held tap asks the brain first); nil: they can't be read. `watching`: ends the wait early.
    private func tapRecord(_ name: String, watching: () -> String? = { nil }) -> [[String: Any]]? {
        let until = Date().addingTimeInterval(12)
        var found: [[String: Any]]?
        repeat {
            // (The app's clock is this Mac's; the tap is noted just before it is made.)
            found = (stubGet("/_stub/intents?name=\(name)&since=\(lockTappedAt - 0.2)")?["intents"] as? [[String: Any]])?.filter { $0["surface"] as? String == "liveActivity" }
            if found?.isEmpty == false || watching() != nil { break }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < until
        return found
    }

    /// Why one tap that must open nothing isn't proven to have (pure, self-tested), or nil. `outcome`: how it must have ended and why, else any refusal does.
    static func tapFault(_ said: [[String: Any]]?, outcome: (String, String)?) -> String? {
        guard let said else { return "NOT PROVEN: Hearth's own record of the tap can't be read" }
        guard let one = said.first else { return "NOT PROVEN: Hearth has no record of the tap: it may have missed the key" }
        guard said.count == 1 else { return "WRONG: \(said.count) taps recorded for one" }
        let how = one["outcome"] as? String ?? "", code = one["code"] as? String ?? ""
        if how == "done" || how.isEmpty { return "WRONG: the tap opened its question" }
        if let outcome, (how, code) != outcome { return "WRONG: the tap ended \(how), \(code), not \(outcome.0), \(outcome.1)" }
        return nil
    }

    /// QA-429: the card is up with its keys (`old`) when its time runs out, with Hearth not running. It must draw the ended card's keys (`new`)
    /// within `within` seconds; how many it took is noted either way. `tapping`: that old key is tapped once, in its place, half a second after the time.
    /// Nil: it changed in time; otherwise what was wrong.
    private func timeUp(old: [String], new: [String], tapping: String?, within: Double, card: CGRect) -> String? {
        func drawn(_ keys: [String], _ row: [ScreenText.Line]) -> Bool { keys.allSatisfy { ScreenText.keys($0, in: row).count == 1 } }
        func since(_ t: Double) -> String { String(format: "%.1f s", Date().timeIntervalSince1970 - t) }
        let place = tapping.flatMap { lockKey($0, in: card) }
        guard let ends = stageEnds, drawn(old, readKeys(card)), tapping == nil || place != nil, Date().timeIntervalSince1970 < ends - 2 else {
            lastAmbiguity = "NOT PROVEN: the card wasn't up with \(old) before its time ran out"
            return lastAmbiguity
        }
        Thread.sleep(forTimeInterval: max(0, ends + 0.5 - Date().timeIntervalSince1970))
        if let tapping, let place {
            Render.shot("tapmatrix__time-up__before-the-old-key", group: "tap-matrix", reached: currentCase ?? "", shows: "the card as '\(tapping)' is tapped", source: "SpringBoard")
            guard drawn(old, readKeys(card)) else {
                lastAmbiguity = "NOT PROVEN: '\(tapping)' was no longer drawn \(since(ends)) after the time: not tapped"; return lastAmbiguity
            }
            lockTappedAt = Date().timeIntervalSince1970
            timeUpNote = "'\(tapping)' tapped \(since(ends)) after the time, still drawn; "
            tap(CGPoint(x: place.midX, y: place.midY))
            let opened = { () -> String? in let f = self.frontmost(); return f == "springboard" ? nil : "WRONG: the old key opened \(f) after its time" }
            // Hearth's own record that the tap arrived: without it nothing is proven, and one that opened its question is wrong.
            let said = tapRecord("confirmOpen", watching: opened)
            if let front = opened() { home(); lockAndWake(); return front }
            if let why = Self.tapFault(said, outcome: nil) { if !why.hasPrefix("WRONG") { lastAmbiguity = why }; return why }
            timeUpNote += "Hearth refused it (\(said?.first?["code"] as? String ?? "-")); "
        }
        let gone = old.filter { !new.contains($0) } + ["Not yet"]
        while Date().timeIntervalSince1970 < ends + Self.timeUpWatch {
            let row = readKeys(card)
            if drawn(new, row), gone.allSatisfy({ ScreenText.keys($0, in: row).isEmpty }) {
                let took = Date().timeIntervalSince1970 - ends
                let log = stubLog(since: lockCaseSeq), later = StubLog(entries: log.entries.filter { ($0["t"] as? Double ?? 0) > ends })
                timeUpNote += "the card seen changed \(since(ends)) after its time\(took > Self.timeUpLate ? " (LATE: over \(Int(Self.timeUpLate)) s, to be reported)" : ""), "
                    + (log.readable ? "reads by Hearth's widget from its time to then: \(later.widgetReads)" : "whether Hearth's widget read before it isn't known")
                return took <= within ? nil : "LATE CARD: \(timeUpNote), not within \(Int(within)) s"
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return "OLD CARD: \(timeUpNote)no \(new) \(Int(Self.timeUpWatch)) s after its time (OCR read: \(ScreenText.describe(readCard(card))))"
    }

    /// Where the Lock Screen's list starts (iPhone 17 Pro, no Lock Screen widgets; probe P2's
    /// screenshot: the card's top at ~481 pt). TAPMATRIX_LOCK_LIST_TOP overrides it.
    /// The site line's top inside the Lock Screen card (probe screenshot 2026-12-21: ~14 pt).
    static let lockSiteInset: CGFloat = 14

    static var lockListTop: CGFloat {
        CGFloat(Double(ProcessInfo.processInfo.environment["TAPMATRIX_LOCK_LIST_TOP"] ?? "") ?? 481)
    }

    /// The first Live Activity asks "Allow Live Activities from Hearth?" over its own card.
    private func allowLiveActivities() {
        answerHearthPermissions(wait: 2)   // only Hearth's own ask (review I7)
    }

    private func lockCell() -> CGRect? {
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let root = try? springboard.snapshot() {
                var hit: CGRect?
                func walk(_ s: XCUIElementSnapshot) { if hit == nil, s.identifier == "ListCell", s.frame.height > 120 { hit = s.frame }; s.children.forEach(walk) }
                walk(root)
                if let hit { return hit }
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return nil
    }

    private func keyRow(_ card: CGRect) -> CGRect {
        CGRect(x: card.minX + 150, y: card.maxY - 46, width: card.width - 160, height: 40)
    }

    /// The key row's words, a key drawn on two lines ("Not" over "yet", Snooze's four: QA-427) as one. Each word must still be read whole:
    /// a key that is missing, cut off or says something else is no key.
    private func readKeys(_ card: CGRect) -> [ScreenText.Line] { ScreenText.stacked(ScreenText.read(keyRow(card))) }

    /// The whole card's words, its key row read as `readKeys` does; nothing above the keys is joined.
    private func readCard(_ card: CGRect) -> [ScreenText.Line] { Self.keysJoined(ScreenText.read(card), keysFrom: keyRow(card).minY) }

    static func keysJoined(_ lines: [ScreenText.Line], keysFrom y: CGFloat) -> [ScreenText.Line] {
        lines.filter { $0.frame.midY < y } + ScreenText.stacked(lines.filter { $0.frame.midY >= y })
    }

    /// Key i of n in the card's key row: the surface panel right of the rail, split evenly.
    private func keyPoint(_ i: Int, of n: Int, in card: CGRect) -> CGPoint {
        let w = card.width, sx = min(1, w / 352), t = max(0, min(1, (w - 352) / 51))
        let rail = (130 + 16 * t) * sx, inset = (12 + 2 * t) * sx
        let left = card.minX + rail + inset + 13, right = card.maxX - inset - 13
        let share = (right - left) / CGFloat(max(1, n))
        return CGPoint(x: left + share * (CGFloat(i) + 0.5), y: card.maxY - 4 - 17)
    }

    /// Where the card's key row draws `label` (OCR, up to 3 s while it redraws). Exactly one match:
    /// two keys drawing one word are ambiguous (nil, like a locator that matches twice).
    private func lockKey(_ label: String, in card: CGRect) -> CGRect? {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            let hits = ScreenText.keys(label, in: readKeys(card))
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { lastAmbiguity = "AMBIGUOUS: '\(label)' drawn \(hits.count) times in the key row"; return nil }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return nil
    }

    private func judgeLock(gid: String, row: String, target: String, expect: [String: Any], seq: Int,
                           before: String, card: CGRect, stageKeys: [String], provenOpen: Bool) {
        let outcome = expect["outcome"] as? String ?? "noop"
        let window: TimeInterval = outcome == "sends" ? 12 : 4
        var front = "springboard"
        let deadline = Date().addingTimeInterval(window)
        var log = StubLog(entries: [])
        while Date() < deadline {
            let looked = Date()
            front = frontmost(); log = stubLog(since: seq)
            if front == "springboard" { homeSeenAt = looked }   // (the Lock Screen is SpringBoard's too)
            if front != "springboard" { break }
            if outcome == "sends", log.matches(expect) { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
        if front == "springboard" { Thread.sleep(forTimeInterval: outcome == "sends" ? 2.5 : 1.2) }   // a duplicate is seen
        log = stubLog(since: seq)
        let landing = self.landing(log, front: front, byLink: true, outcome: outcome, expect: expect, seq: seq), screen = landing.screen
        log = landing.log
        let linked = awaitLinks(log, front: front, outcome: outcome, expect: expect, seq: seq)
        log = linked.log; front = linked.front
        let after = front == "springboard" ? regionHash(keyRow(card)) : ""
        let changed = after != before
        let sent = log.commands.map { $0.0 } + log.services
        // Words, not pixels (review C1): what the card draws after the tap, read by OCR.
        let drawn = front == "springboard" ? readCard(card) : []
        let quiet = Self.isQuiet(front: front, log)
        var pass: Bool
        switch outcome {
        case "noop", "reads", "step", "early", "closes":
            let row = front == "springboard" ? readKeys(card) : []
            // The plug re-check is allowed only beside a read (round-4 review); anything else sent is a send.
            let calm = outcome == "reads"
                ? front == "springboard" && (log.commandsBesidesRecheck.map { $0.0 } + log.services).isEmpty && log.opens.isEmpty
                : quiet
            pass = Self.lockPass(outcome, quiet: calm, changed: changed, reads: log.reads,
                                 drawsAll: { ScreenText.drawsAll($0, in: drawn) },
                                 drawsAny: { ScreenText.drawsAny($0, in: drawn) },
                                 keyCount: { ScreenText.keys($0, in: row).count },
                                 all: expect["all"] as? [String] ?? [], absent: ["Not yet"] + (expect["absent"] as? [String] ?? []),
                                 stageKeys: stageKeys, provenOpen: provenOpen)
        case "sends": pass = front == "springboard" && log.opens.isEmpty && log.matches(expect)
        case "busy":   // the working word alone in the key row, still, and nothing sent or opened (its ring moves: no pixels)
            let row = front == "springboard" ? readKeys(card).map(\.text) : []
            pass = Self.lockBusy(quiet: quiet, row: row) || expect["orKeys"] as? Bool == true && Self.lockKeysOnly(quiet: quiet, row: row, keys: stageKeys)
        case "openAppKey":   // as on the widget: handed on exactly once, Hearth no longer in front, nothing sent
            // and the card still in place on the Lock Screen afterwards (its site drawn where it was).
            if front != "springboard" || lockCell() == nil { home(); lockAndWake() }
            // The Lock Screen must be showing (its own activity cell in the tree) before its words count: a
            // Home Screen card draws the same site.
            let locked = lockCell() != nil
            let cardStays = locked && !ScreenText.find(Self.site, in: readCard(card)).isEmpty
            pass = Self.isHandedOver(front: front, fault: linked.fault) && log.commands.isEmpty && log.services.isEmpty && cardStays
            if !cardStays { NSLog("TAPMATRIX the Live Activity isn't in place after the Open-app key (Lock Screen showing: %@)", "\(locked)") }
        case "expired":   // an old key tapped after its time: nothing sent or opened, and the ended card's keys stand
            let row = front == "springboard" ? readKeys(card) : [], keys = expect["all"] as? [String] ?? []
            pass = quiet && !keys.isEmpty && keys.allSatisfy { ScreenText.keys($0, in: row).count == 1 }
        case "opensUrl": pass = log.opens.contains { $0.hasPrefix(expect["url"] as? String ?? "") }
        case "opensApp", "exception": pass = Self.opensAppPass(front: front, screen: screen, log: log, expect: expect)
        default: pass = false
        }
        if landing.missed { pass = false }
        if linked.fault != nil { pass = false }
        if let why = linked.fault { NSLog("TAPMATRIX %@", why) }
        if expect["held"] as? Bool == true, setupFault == nil {   // Hearth itself says it held this tap: a missed one would look the same
            let why = Self.tapFault(tapRecord("confirmOpen"), outcome: ("cancelled", "busy"))
            if let why { pass = false; timeUpNote = why } else { timeUpNote = "Hearth held the tap (busy)" }
        }
        var again = timeUpNote.isEmpty ? "" : " " + timeUpNote
        if let command = expect["again"] as? String {   // LA-21-KEEP: the second tap is the first one's request, looked for at the brain first
            let all = provenLog(since: lockCaseSeq), posts = expect["posts"] as? Int ?? 0, until = Date().addingTimeInterval(5)
            let words = "repeats the last one: looked for first"
            var said = appSaid(category: "CpBrainCommand", words: words, since: lockTappedAt)
            while said?.count == 0, Date() < until { Thread.sleep(forTimeInterval: 0.5); said = appSaid(category: "CpBrainCommand", words: words, since: lockTappedAt) }
            let fault = Self.logFault(all) ?? Self.repeatFault(all.entries, command: command, posts: posts, tapped: lockTappedAt)
                ?? (said?.count == 1 ? nil : "NOT PROVEN: Hearth's log says '\(words)' \(said.map { "\($0.count) times" } ?? "nothing readable") after the second tap")
            if fault != nil { pass = false }
            again += " " + (fault ?? "one request id in \(posts) '\(command)', the brain asked before anything was sent again")
        }
        let answered = outcome == "reads" ? " " + lateAnswer(log, front: front, seq: seq) : ""
        let last = provenLog(since: seq), sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect,
                                                                front: front, judged: log, last: last, seq: seq)
        if sealed != nil { pass = false }
        let detail = "front=\(front) screen=\(screen ?? "-") sent=\(sent) opens=\(log.opens) provenOpen=\(provenOpen) "
            + "drawn: \(ScreenText.describe(drawn))" + landing.note + again + answered + lockClosing + (sealed.map { " " + $0 } ?? "") + Self.silentNote(sealed, last)
        record(gid: gid, row: row, target: target, pass: pass, detail: detail, outcome: outcome,
               facts: facts(tapped: true, front: front, screen: screen, log: last, fault: Self.harnessFault(sealed, last)))
        if !pass {
            Render.shot("tapmatrix__\(gid)__\(row)__\(Self.slug(target))", group: "tap-matrix", reached: "\(gid) \(target)",
                        shows: detail, source: "SpringBoard")
        }
    }

    /// Where a Lock Screen case began in the stub's log, and when its last key was tapped (this Mac's clock, as the stub's).
    /// A step is over 10 s after it opened (`CP_PENDING_CONFIRM_SECONDS`), which was up to 4.1 s after its key's tap.
    static let lateAfter: TimeInterval = 16

    /// When the open step was first seen gone with the stage's keys back, in seconds after the last tap (nil: not by `limit`),
    /// and when it was last seen open: the true time lies between the two.
    private func waitStepClosed(_ card: CGRect, gone: [String], stageKeys: [String], limit: TimeInterval) -> (closed: Double?, open: Double) {
        var open = 0.0
        while true {
            let at = Date().timeIntervalSince1970 - lockTappedAt
            guard at <= limit else { return (nil, open) }
            let drawn = ScreenText.read(card), row = ScreenText.read(keyRow(card))
            if Self.lockPass("closes", quiet: true, changed: false, reads: 0, drawsAll: { _ in false },
                             drawsAny: { ScreenText.drawsAny($0, in: drawn) }, keyCount: { ScreenText.keys($0, in: row).count },
                             all: [], absent: gone, stageKeys: stageKeys, provenOpen: true) { return (at, open) }
            open = at
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// The measured close, for the report (pure, self-tested): over 120 s is said, over `limit` has failed.
    static func closingNote(closed: Double?, open: Double, limit: TimeInterval) -> String {
        guard let closed else { return String(format: "CLOSING: not closed %.0f s after the tap (last look at %.0f s)", limit, open) }
        return String(format: "CLOSING: closed between %.0f and %.0f s after the tap", open, closed) + (closed > 120 ? ", later than 120 s" : "")
    }

    private var lockClosing = ""
    private var lockCaseSeq = -1, lockTappedAt = 0.0

    /// Why a command tapped twice wasn't one request (pure, self-tested), or nil: `posts` times sent, every time under the first one's id, and
    /// after the second tap (`tapped`) the brain's requests read, before anything was sent again. No stage in between: a seed forgets the first.
    static func repeatFault(_ entries: [[String: Any]], command: String, posts: Int, tapped: Double) -> String? {
        if entries.contains(where: { $0["kind"] as? String == "control" && $0["stage"] != nil }) { return "SETUP: the stage was posted again between the two taps" }
        let sent = entries.filter {
            $0["kind"] as? String != "lost" && $0["method"] as? String == "POST" && ($0["path"] as? String)?.hasSuffix("/phone/command") == true
                && ($0["body"] as? [String: Any])?["command"] as? String == command
        }
        let ids = sent.map { ($0["body"] as? [String: Any])?["requestId"] as? String ?? "" }
        guard ids.count == posts, let first = ids.first, !first.isEmpty, Set(ids).count == 1 else { return "REPEAT: '\(command)' sent \(ids.count) times, \(Set(ids).count) request ids, not \(posts) with one" }
        let early = sent.filter { ($0["t"] as? Double ?? 0) < tapped }.count, late = sent.last { ($0["t"] as? Double ?? 0) >= tapped }
        guard early == 1 else { return "REPEAT: '\(command)' sent \(early) times before the second tap, not once" }
        let look = entries.first { $0["method"] as? String == "GET" && ($0["path"] as? String)?.hasSuffix("/phone/snapshot") == true && ($0["t"] as? Double ?? 0) >= tapped }
        guard let asked = look?["seq"] as? Int else { return "REPEAT: the brain wasn't asked after the second tap" }
        if let late, let at = late["seq"] as? Int, at < asked { return "REPEAT: sent again before the brain was asked" }
        return nil
    }

    /// A command's own word while it runs ("Accepting…"; OCR can read the "…" as dots).
    /// (Before it OCR may read the turning ring as a dot: "• Rejoining...".)
    static func isWorkingWord(_ text: String) -> Bool { text.range(of: "^(?:[•·∙◦○●()] ?)?\\p{L}[\\p{L}' ]*(…|\\.{2,3})$", options: .regularExpression) != nil }

    /// The working word is this command's own ("Stopping…" is not "Stopping Auto…"), its dots aside.
    static func isWorkingWord(_ text: String, of word: String) -> Bool {
        let letters = { (s: String) in s.trimmingCharacters(in: CharacterSet(charactersIn: "….•·∙◦○●() ")) }
        return isWorkingWord(text) && letters(text) == letters(word)
    }

    /// The key row while a command runs (pure, self-tested): its working word and nothing else.
    /// A held tap whose card has read a newer state meanwhile: the stage's own keys, each once, and no question.
    static func lockKeysOnly(quiet: Bool, row: [String], keys: [String]) -> Bool {
        quiet && !keys.isEmpty && row.filter { !$0.isEmpty }.count == keys.count && keys.allSatisfy { k in row.filter { ScreenText.isKey($0, label: k) }.count == 1 }
    }

    static func lockBusy(quiet: Bool, row: [String]) -> Bool { quiet && row.count == 1 && isWorkingWord(row[0]) }

    /// The Lock Screen's in-place verdicts, by words (review C1). Pure, so its self-test
    /// (`TapMatrixTests.testLockScreenJudgeRules`) proves each failure mode without a Simulator.
    /// `quiet`: Home Screen in front, nothing sent or opened.
    static func lockPass(_ outcome: String, quiet: Bool, changed: Bool, reads: Int, drawsAll: ([String]) -> Bool,
                         drawsAny: ([String]) -> Bool, keyCount: (String) -> Int, all: [String], absent: [String],
                         stageKeys: [String], provenOpen: Bool) -> Bool {
        switch outcome {
        case "noop": return quiet && !changed
        case "reads": return quiet && reads > 0
        // Every word the step draws (its caption and answers); pixels alone never prove a step.
        case "step": return quiet && !all.isEmpty && drawsAll(all)
        case "early": return quiet && drawsAll(["Tap again"])
        // Only after the step was proven open; then each stage key is drawn exactly once in the key
        // row, as itself, and the step's "Not yet" and caption are gone (re-review C-1).
        case "closes": return quiet && provenOpen && !stageKeys.isEmpty && stageKeys.allSatisfy { keyCount($0) == 1 }
            && !drawsAny(absent)
        default: return false
        }
    }

    /// A hash of the screen's pixels in `rect` (points): what a card draws there, without labels.
    func regionHash(_ rect: CGRect) -> String { regionPicture(rect).hash }

    private func regionPicture(_ rect: CGRect) -> (hash: String, image: CGImage?) {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage else { return ("", nil) }
        let scale = image.scale
        let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        guard let crop = cg.cropping(to: px), let data = crop.dataProvider?.data as Data? else { return ("", nil) }
        var hasher = Hasher()
        // Every 7th byte: robust to nothing, but cheap; a key row's words and fills change many.
        stride(from: 0, to: data.count, by: 7).forEach { hasher.combine(data[$0] / 16) }
        return (String(hasher.finalize()), crop)
    }

    /// Whether a case sends a command, as what it is judged by or on the way there (pure, self-tested).
    static func sendsCommand(_ c: [String: Any]) -> Bool {
        let steps = (c["target"] as? [String: Any])?["steps"] as? [[String: Any]] ?? []
        return (c["expect"] as? [String: Any])?["outcome"] as? String == "sends" || steps.contains { !($0["sent"] as? [String] ?? []).isEmpty }
    }

    /// Why the keys drawn aren't exactly the ones expected, each as often as expected (pure, self-tested).
    static func keyListFault(_ expected: [String], drawn: [String]) -> String? {
        expected.sorted() == drawn.sorted() ? nil : "the keys aren't exactly \(expected.sorted()): it draws \(drawn.sorted())"
    }

    private func runIsland(_ group: [String: Any], gid: String, seed: [String: Any]) {
        scope = nil
        guard seedStage(seed, foreground: 5) else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stage not seeded") }
        home()
        // Open means the picture shows its black shape, and it draws the site or one of the stage's keys (review I8: "any text on
        // screen" proved nothing).
        onIsland = true; islandFault = nil; islandShots = []
        defer { onIsland = false; islandKeys = [] }
        let rect = CGRect(x: 10, y: 10, width: springboard.frame.width - 20, height: 210)
        let marks = [Self.site] + (group["cases"] as? [[String: Any]] ?? []).compactMap { c -> String? in
            let t = c["target"] as? [String: Any] ?? [:]
            return t["label"] as? String ?? (t["steps"] as? [[String: Any]])?.first?["tap"] as? String
        }
        let expand = { () -> CGRect? in
            self.home()
            self.coordinate(self.islandPoint).press(forDuration: 1.2)
            let deadline = Date().addingTimeInterval(5)
            repeat {
                // Settled: the same shape twice.
                if let open = self.islandPicture().flatMap(IslandPicture.shape(in:)) {
                    Thread.sleep(forTimeInterval: 0.3)
                    if self.islandPicture().flatMap(IslandPicture.shape(in:)) == open,
                       self.labels(in: rect).contains(where: { item in marks.contains { item.label.hasPrefix($0) } }) { return open }
                }
                Thread.sleep(forTimeInterval: 0.3)
            } while Date() < deadline
            return nil
        }
        guard let frame = expand() else { return record(gid: gid, row: "*", target: "expand", pass: false, detail: "the island didn't expand") }
        // The island animates (its time bar), so no pixel base: steps are judged by their drawn words.
        let base = ""
        let reseed = { self.seedStage(seed, foreground: 5); _ = expand() }
        if let only = group["onlyKeys"] as? [String] {   // a stage without discovery: its keys are read once, before the first tap
            currentCase = nil
            let drawn = labels(in: frame).filter(\.isButton).map(\.label)
            let fault = lastReadFault.map { "read (\(lastReadPath)): \($0)" } ?? Self.keyListFault(only, drawn: drawn)
            if let fault { record(gid: gid, row: "DI-X-KEYS", target: "keys", pass: false, detail: fault) }
            else { record(gid: gid, row: "DISCOVERY", target: "keys", pass: true, detail: "draws exactly \(drawn)") }
        }
        var used = false
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            // No pixel base tells whether the keys are back after a command, so the stage is made anew.
            if used, !seedStage(seed, foreground: 5) {
                record(gid: gid, row: c["row"] as? String ?? "?", target: "seed", pass: false, detail: "SETUP: the stage wasn't seeded again after the last case's command"); continue
            }
            used = Self.sendsCommand(c)
            _ = expand()
            runCase(c, gid: gid, frame: { frame }, base: "", reseed: reseed)
        }
        if let rules = (group["discover"] as? [String: Any])?["rules"] as? [[String: Any]] {
            guard stageShown else { return record(gid: gid, row: "DISCOVERY", target: "keys", pass: false, detail: Self.notShown) }
            _ = expand()
            discover(rules: rules, gid: gid, frame: { frame }, base: base, skip: [], reseed: { _ = expand() })
        }
        home()
    }

    private func runCompact(_ group: [String: Any], gid: String, seed: [String: Any]) {
        scope = nil   // SpringBoard's own island, never a widget's scope left from an earlier group
        guard seedStage(seed, foreground: 5) else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stage not seeded") }
        let island = CGRect(x: islandPoint.x - 90, y: islandPoint.y - 18, width: 180, height: 36)
        onClosedIsland = true
        defer { onClosedIsland = false }
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            home()
            runCase(c, gid: gid, frame: { island }, base: "", reseed: { self.seedStage(seed, foreground: 5) })
        }
        home()
    }

    var islandPoint: CGPoint { CGPoint(x: springboard.frame.width / 2, y: 30) }

    // MARK: - The other widgets

    private func runWidget(_ group: [String: Any], gid: String, seed: [String: Any]) {
        scope = nil
        let gallery = seed["gallery"] as? String ?? ""
        widgetFamily = seed["family"] as? String ?? "medium"
        let marker = seed["marker"] as? String ?? gallery
        var widgetSeed: [String: Any] = ["stage": "B-idle"]
        if let ha = seed["ha"] as? Int { widgetSeed["ha"] = ha }
        for k in ["haPatch", "serviceMode", "confirmAfter", "home", "args", "lateReads", "afterService"] { if let v = seed[k] { widgetSeed[k] = v } }
        guard seedStage(widgetSeed) else { return record(gid: gid, row: "*", target: "seed", pass: false, detail: "stub not seeded") }
        placedSeed = widgetSeed
        home()
        widgetAt = nil; widgetFault = nil
        widgetIdentity = group["identity"] as? [String] ?? []; tellApart = group["tellApart"] as? [String] ?? []
        var frame = findWidget(marker: marker)
        // A widget with several sizes has a gallery page for each, all with its title (rerun L: Thermostat's
        // small came first, so the medium was never placed). The next page is tried until this size is found.
        if frame == nil, widgetFault == nil {
            let sent = sentWhile {
                frame = Self.placed(add: { self.widgetFault == nil && TapMatrixPlacement.add(galleryTitle: gallery, page: $0) },
                                    find: { self.home(); return self.findWidget(marker: marker) })
            }
            if let fault = sent ?? frame.flatMap(notHearths) {
                return record(gid: gid, row: "*", target: "locate \(marker)", pass: false, detail: "HARNESS FAULT: \(fault)")
            }
        }
        ownRead = group["ownRead"] as? String ?? ""
        if frame != nil, group["alone"] as? Bool == true {   // a Gate: no other widget of Hearth's may read while it taps
            let there = hearthWidgets()
            if let fault = Self.aloneFault(there) { return record(gid: gid, row: "*", target: "the Home Screen", pass: false, detail: "NOT TAPPED, not run: \(fault)") }
            frame = findWidget(marker: marker)
        }
        if let frame { NSLog("TAPMATRIX widget %@ (%@) at %@", gid, widgetFamily, "\(frame)") }
        guard let found = frame else {
            Render.shot("tapmatrix__\(gid)__missing", group: "tap-matrix", reached: gid, shows: "widget missing", source: "SpringBoard")
            let shown = nodes().filter { !$0.label.isEmpty && ($0.type == .staticText || $0.type == .icon) }.prefix(40).map(\.label)
            return record(gid: gid, row: "*", target: "locate \(marker)", pass: false,
                          detail: "\(widgetFault ?? "the widget isn't on the Home Screen") (texts drawn: \(shown))")
        }
        let locate = { self.findWidget(marker: marker, swipe: false) ?? found }
        catcher = "widget"; defer { catcher = nil }
        // As runCard: after a tap brought an app forward the card is found again and the "on the Home
        // Screen" proof re-taken (rerun L: without it every later row of the group failed onHome).
        cardCache = found
        cardRelocate = { self.findWidget(marker: marker) }
        defer { cardRelocate = nil; resetSeq = nil }
        resetSeq = gallery == "Home Alarm" ? stubSeq() : nil
        let base = bodyHash(found)
        markerPrefix = false   // the other widgets are found by their marker inside a text (findWidget)
        currentMarker = marker
        startHomeBase(gid)
        signatureKeys = labels(in: found).filter(\.isButton).map(\.label)
        baseSignature = liveSignature(found)
        defer { currentMarker = nil; endHomeBase(); baseSignature = nil }
        if let fault = Self.startFault(group["cases"] as? [[String: Any]] ?? [], keys: signatureKeys) {
            return record(gid: gid, row: "*", target: "start", pass: false, detail: fault)
        }
        // A re-seed launches the app: as after any app in front, the Home Screen's proof is re-taken.
        let reseed = {
            self.seedStage(widgetSeed); self.home()
            if self.findWidget(marker: marker) != nil { self.rebaselineHome() }
        }
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            runCase(c, gid: gid, frame: locate, base: base, reseed: reseed)
        }
        if let rules = (group["discover"] as? [String: Any])?["rules"] as? [[String: Any]] {
            discover(rules: rules, gid: gid, frame: locate, base: base, skip: Set(explicitKeys(group)), reseed: reseed)
        }
        if let rules = group["near"] as? [[String: Any]] {
            near(rules: rules, identity: group["identity"] as? [String] ?? [], gid: gid, frame: locate, base: base, reseed: reseed)
        }
    }

    /// Adds gallery page 0, then 1, then 2, looking for the widget after each, and before giving up when a page
    /// wasn't there (check of d140f8d2: a card just added was never looked for).
    static func placed(add: (Int) -> Bool, find: () -> CGRect?) -> CGRect? {
        for page in 0..<3 {
            let added = add(page)
            if let frame = find() { return frame }
            if !added { return nil }
        }
        return nil
    }

    /// The keys explicit cases name by index: label -> the indexes answered there.
    static func namedTwins(_ cases: [[String: Any]]) -> [String: Set<Int>] {
        var out: [String: Set<Int>] = [:]
        for c in cases {
            guard let t = c["target"] as? [String: Any], t["kind"] as? String == "key", let label = t["label"] as? String,
                  let nth = t["nth"] as? Int else { continue }
            out[label, default: []].insert(nth)
        }
        return out
    }

    private func explicitKeys(_ group: [String: Any]) -> [String] {
        (group["cases"] as? [[String: Any]] ?? []).compactMap { c in
            guard let t = c["target"] as? [String: Any], t["kind"] as? String == "key" else { return nil }
            return t["label"] as? String
        }
    }

    /// What the group's own widget draws (`identity`: all of it, required), or what tells it from another one with
    /// its marker (`tellApart`); where it was found; why it can't be told (two match).
    private var widgetIdentity: [String] = [], tellApart: [String] = []
    private var widgetAt: CGRect?, widgetFault: String?

    /// This page's one widget with the marker. First by its identity (a leftover widget can draw the marker too:
    /// Quick's "All lights off" for Lights, Apple's own Batteries); then where it was found, since a step or a
    /// working line can replace what identified it.
    private func widget(marker: String) -> CGRect? {
        let found = widgetCandidates(containing: marker, prefix: false, family: widgetFamily)
        let draws = { (el: XCUIElement, patterns: [String]) in
            patterns.allSatisfy { el.descendants(matching: .any).matching(Self.identityPredicate($0)).count > 0 }
        }
        let own = widgetAt == nil ? found.map { draws($0.element, widgetIdentity) } : []
        let apart = widgetAt == nil && found.count > 1 && !tellApart.isEmpty ? found.map { draws($0.element, tellApart) } : own
        switch Self.pick(found.map(\.frame), at: widgetAt, own: apart) {
        case .one(let i): scope = found[i].element; widgetAt = found[i].frame; return found[i].frame
        case .several(let n): widgetFault = "HARNESS FAULT: \(n) widgets match '\(marker)' and \(widgetIdentity + tellApart)"; return nil
        case .none: return nil
        }
    }

    enum Pick: Equatable { case none, one(Int), several(Int) }

    /// Which widget is the group's: the one where it was found before; else the only one that is its own.
    static func pick(_ frames: [CGRect], at: CGRect?, own: [Bool]) -> Pick {
        let hits = frames.indices.filter { i in
            at.map { $0.insetBy(dx: -8, dy: -8).contains(CGPoint(x: frames[i].midX, y: frames[i].midY)) && abs($0.midX - frames[i].midX) < 24 } ?? own[i]
        }
        return hits.isEmpty ? .none : hits.count == 1 ? .one(hits[0]) : .several(hits.count)
    }

    /// The containers of separate widgets: of those over one another (a widget's own layers), the smallest.
    static func distinct(_ frames: [CGRect]) -> [Int] {
        var kept: [Int] = []
        for i in frames.indices.sorted(by: { frames[$0].width * frames[$0].height < frames[$1].width * frames[$1].height })
        where !kept.contains(where: { frames[i].contains(CGPoint(x: frames[$0].midX, y: frames[$0].midY)) }) { kept.append(i) }
        return kept
    }

    /// An identity pattern as a live query: exact when it is plain words, else by the words it starts with
    /// (XCUITest's own MATCHES can't be trusted, rerun C; discovery checks the whole pattern).
    static func identityPredicate(_ pattern: String) -> NSPredicate {
        let body = pattern.hasPrefix("^") ? String(pattern.dropFirst()) : pattern
        let words = String(body.prefix { !"([{\\.?*+|$^".contains($0) })
        return body == words + "$" ? NSPredicate(format: "label == %@", words) : NSPredicate(format: "label BEGINSWITH %@", words)
    }

    /// The widget holding `marker`, paging through the Home Screen (at most five pages).
    private func findWidget(marker: String, swipe: Bool = true) -> CGRect? {
        for page in 0..<(swipe ? 6 : 1) {
            if let f = widget(marker: marker) { return f }
            if widgetFault != nil { return nil }
            guard swipe else { return nil }
            if springboard.descendants(matching: .any)["App Library"].exists { break }
            if page < 5 { springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.8) }
        }
        for _ in 0..<6 { springboard.swipeRight(); Thread.sleep(forTimeInterval: 0.4) }
        return nil
    }

    // MARK: - Deep links and the app

    private func runDeepLinks(_ group: [String: Any], gid: String) {
        guard seedStage(["stage": "B-idle"]) else { return }
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            home()
            let row = c["row"] as? String ?? "?"
            let seq = caseStart()
            guard perform(c["target"] as? [String: Any] ?? [:], frame: .zero) else {
                record(gid: gid, row: row, target: "url", pass: false, detail: "no url"); continue
            }
            judge(gid: gid, row: row, target: describe(c["target"] as? [String: Any] ?? [:]),
                  expect: c["expect"] as? [String: Any] ?? [:], seq: seq, before: "", frame: { .zero })
            hearth.terminate()
        }
    }

    private func runApp(_ group: [String: Any], gid: String) {
        lastAppSeed = ""; stubDirty = false
        var lastSeq: Int?   // where the case before began in the stub's log
        for c in group["cases"] as? [[String: Any]] ?? [] {
            currentCase = c["id"] as? String   // review C2: every case answers exactly once
            let row = c["row"] as? String ?? "?"
            let target = c["target"] as? [String: Any] ?? [:]
            if skipped(gid: gid, row: row, target: describe(target)) { continue }
            var seed: [String: Any] = ["stage": target["stage"] as? String ?? "B-idle"]
            if let link = target["link"] { seed["link"] = link }
            if let probe = target["probe"] { seed["probe"] = probe }
            // This Simulator was never asked about notifications: no launch before the case's own, and nobody answers for it.
            let fresh = group["neverAsked"] as? Bool == true && lastSeq == nil
            // Seed only when this case's stage or link differs from the last one: each seed is a launch,
            // and a method has ~12 (rerun 1: testAppScreens00 hit 13 and failed).
            let seedKey = "\(seed["stage"] ?? "")|\(seed["link"] ?? "")|\(seed["probe"] ?? "")"
            // The same stage after a case that changed the stub mid-case (a probe code, a mode): served again
            // without a launch, so no case inherits another's stub state (review of bf707634).
            if let lastSeq, Self.leavesState(stubLog(since: lastSeq)) { stubDirty = true }   // it switched something: the house is put back
            let seeded = fresh ? postStage(seed) : seedKey != lastAppSeed ? seedStage(seed, foreground: 0.5) : (stubDirty ? postStage(seed) : true)
            lastAppSeed = seedKey; stubDirty = false
            guard seeded else {
                record(gid: gid, row: row, target: describe(target), pass: false, detail: "HARNESS FAULT: the stub didn't take the stage \(seedKey)")
                continue
            }
            if (target["steps"] as? [[String: Any]] ?? []).contains(where: { $0["stub"] != nil }) { stubDirty = true }
            if target["asksCalendar"] as? Bool == true {   // the calendar's permission as on a new phone (notifications have no such reset)
                hearth.terminate(); hearth.resetAuthorizationStatus(for: .calendar)
            }
            if target["background"] as? Bool == true {
                // A notification case: Hearth launched once (its permission asked and allowed), then sent home.
                _ = launch(["-tapMatrixStub", config.stub.absoluteString], appearance: .dark, demoHouse: false)
                answerHearthPermissions(wait: 4)
                home()
            } else {
                _ = launch(["-tapMatrixStub", config.stub.absoluteString] + (target["args"] as? [String] ?? []),
                                  appearance: .dark, demoHouse: false)
                Thread.sleep(forTimeInterval: 2)
                if !fresh { answerHearthPermissions(wait: 0.5) }
            }
            let seq = caseStart(); lastSeq = seq
            if fresh, springboard.alerts.matching(Self.notificationsAsk).firstMatch.exists {
                record(gid: gid, row: row, target: describe(target), pass: false, detail: "NOT TAPPED, not run: Hearth asked for notifications before the switch was tapped")
                hearth.terminate(); continue
            }
            markSeq = nil; markHash = nil; caseSeq = seq; setupFault = nil; lastAmbiguity = nil   // never an earlier case's reason
            switchDrawn = []; switchTook = []
            let ex = c["expect"] as? [String: Any] ?? [:]
            proofWords = (ex["all"] as? [String] ?? []) + (ex["resultAny"] as? [String] ?? [])
            proofBefore = nil
            let startShown = proofWords.filter(appHasText)
            guard perform(target, frame: .zero) else {
                record(gid: gid, row: row, target: describe(c["target"] as? [String: Any] ?? [:]), pass: false,
                       detail: lastAmbiguity ?? "the app control wasn't found (it draws: \(appLabels()))"); hearth.terminate(); continue
            }
            let expect = c["expect"] as? [String: Any] ?? [:]
            if proofBefore == nil { proofBefore = startShown }   // no mark: the state before the action
            if (expect["outcome"] as? String ?? "").hasPrefix("app") || expect["outcome"] as? String == "systemAlert" {
                judgeApp(gid: gid, row: row, target: describe(target), expect: expect, seq: markSeq ?? seq)
            } else {
                judge(gid: gid, row: row, target: describe(target), expect: expect, seq: markSeq ?? seq, before: "", byLink: false, frame: { .zero })
            }
            hearth.terminate()
        }
    }

    /// A case after which the stub's house or brain isn't the stage's own any more: a service call switches a light, a
    /// saved setting stays, a command adds its row (the plug re-check changes nothing). A log that can't be read counts as one (pure, self-tested).
    static func leavesState(_ log: StubLog) -> Bool { !log.readable || !log.services.isEmpty || !log.commandsBesidesRecheck.isEmpty || log.settingsSent > 0 }

    /// An effect inside the app: judged after its window (Hearth is in front throughout).
    private func judgeApp(gid: String, row: String, target: String, expect: [String: Any], seq: Int) {
        let outcome = expect["outcome"] as? String ?? ""
        let deadline = Date().addingTimeInterval(expect["wait"] as? Double ?? 6)
        var log = stubLog(since: seq)
        // A proof is drawn in the topmost layer AFTER the action, and was not there before it (re-review I-4).
        let before = Set(proofBefore ?? [])
        func shows(_ text: String) -> Bool { Self.proofIsNew(text, before: before, drawnNow: appShowsHittable(text)) }
        var pass = false, stillMiss = ""
        repeat {
            log = stubLog(since: seq)
            switch outcome {
            case "appSends":
                // resultAny: one of these words must be drawn as the send's feedback (DL-CONFIRM, F-104).
                pass = log.matches(expect) && ((expect["resultAny"] as? [String]).map { $0.contains(where: shows) } ?? true)
            case "appReads": pass = Self.appReadsPass(log)
            case "appSaves": pass = Self.savesFault(log, want: expect["setting"] as? [String: Any]) == nil && Self.appNoSendPass(log)
            case "appShows": pass = (expect["all"] as? [String] ?? []).allSatisfy(shows)
            case "appLeaves": pass = Self.leftFor(expect["front"] as? String, front: frontmost(), log)   // to iOS Settings, say: nothing in it is touched
            case "systemAlert":
                let text = expect["contains"] as? String ?? ""
                pass = springboard.alerts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
            default: pass = false
            }
            if pass { break }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        if ["appSends", "appSaves"].contains(outcome) && pass {   // settle: a duplicate send after the first match fails (review I6)
            Thread.sleep(forTimeInterval: 2.5)
            log = stubLog(since: seq)
            pass = log.opens.isEmpty && (outcome == "appSaves" ? Self.appNoSendPass(log) : log.matches(expect))
            if expect["noAlert"] as? Bool == true, hearth.alerts.count > 0 { pass = false; stillMiss = " an alert is up: \(hearth.alerts.firstMatch.label)" }
        }
        // Effects that must NOT happen are judged at the end of the window.
        switch outcome {
        case "appNoSend": log = stubLog(since: seq); pass = frontmost() == "hearth" && Self.appNoSendPass(log)
        case "appAbsent": pass = frontmost() == "hearth" && log.settingsSent == 0 && !(expect["all"] as? [String] ?? []).contains(where: appHasText)   // anywhere, even below the fold
            // `still`: what must be there instead (a closed sheet's page, an open one's field), by label or by value.
            let gone = (expect["still"] as? [String] ?? []).filter { !appHasText($0) && !appHasValue($0) }
            if !gone.isEmpty { pass = false; stillMiss = " not drawn: \(gone)" }
            if let want = expect["screen"] as? String {   // and no page came over it
                let now = currentScreen()
                if now != want { pass = false; stillMiss += " the page in front: \(now ?? "none")" }
            }
        default: break
        }
        if !switchTook.isEmpty { stillMiss += " \(switchTook.joined(separator: ", ")) (the 1 s rest and the page's own read included)" }
        if let want = expect["kept"] as? String {   // a setting: what its switch shows is what was saved
            if let fault = Self.keptFault(switchDrawn, want: want) { pass = false; stillMiss += " \(fault)" }
            else { stillMiss += " its switch: \(switchDrawn.map { $0 ? "On" : "Off" })" }
            let missing = (expect["words"] as? [String] ?? []).filter { !appHasText($0) }
            if !missing.isEmpty { pass = false; stillMiss += " not drawn: \(missing)" }
        }
        if ["appSends", "appSaves", "appReads", "appShows"].contains(outcome) { pass = pass && frontmost() == "hearth" }
        // Read again: what was sent is known, and is still what was judged (the plug re-check aside: the app's own).
        let last = provenLog(since: seq)
        // What a switch saved in the brain, once and nothing else; a setting of this phone's own, or one a command changes, saves none.
        if let fault = Self.settingFault(last, expect: expect, switched: !switchTook.isEmpty) { pass = false; stillMiss += " \(fault)" }
        switchTook = []
        let sealed = verdictFault(gid: gid, row: row, target: target, outcome: outcome, expect: expect, front: "hearth", judged: log, last: last, seq: seq)
        if sealed != nil { pass = false }
        let detail = "front=\(frontmost()) services=\(log.services) commands=\(log.commands.map { $0.0 }) reads=\(log.reads) opens=\(log.opens)"
            + (before.isEmpty ? "" : " drawn before the action: \(before.sorted())") + stillMiss
            + (sealed.map { " " + $0 } ?? "") + Self.silentNote(sealed, last)
        record(gid: gid, row: row, target: target, pass: pass, detail: detail, outcome: outcome,
               facts: facts(tapped: true, front: frontmost(), screen: nil, log: last, fault: Self.harnessFault(sealed, last)))
        if !pass { Render.shot("tapmatrix__\(gid)__\(row)", group: "tap-matrix", reached: "\(gid) \(target)", shows: detail, source: "Hearth") }
    }

    // MARK: - Probes: exactly one tap, then only watching (the Accept / Rejoin question, 2026-12-21)

    /// One key tapped ONCE on a fresh stage, by a single coordinate tap, then 20 s of watching only:
    /// every 2 s the stub's commands since the tap and what the card draws. No other tap, no reset,
    /// no re-read retry (labels are read without the settle loop). sim_session records the screen and
    /// the app's log around the method.
    private func runProbe(_ group: [String: Any], gid: String, seed: [String: Any]) {
        let key = seed["key"] as? String ?? ""
        let lock = seed["lock"] as? Bool == true
        // No accessibility query of SpringBoard or the card from the last Home press on (2026-12-21: does
        // the harness's own querying stall the widget's display?): placed first, then OCR only.
        let noAX = seed["noAX"] as? Bool == true
        if noAX, waitForCard({ self.cardFrame() }, timeout: 10) == nil { placeChargePoint() }
        // A control (2026-12-21): an unrelated system widget with a ticking second hand on the same page,
        // to tell a stalled display from our widget's entry.
        if let control = seed["control"] as? String {
            // Our own card as the control: two of them (the probe taps one; the fresh Simulator has none yet).
            let ours = seed["controlApp"] as? String == "Hearth"
            for _ in 0..<(ours ? 2 : 1) { TapMatrixPlacement.add(galleryTitle: control, app: seed["controlApp"] as? String ?? control) }
        }
        // The live check on a timer stage first, when the probe's own stage has no timer (Leave on 01).
        var liveLine = ""
        if let first = seed["liveCheckFirst"] as? String {
            seedStage(["stage": first], foreground: 5); home()
            if waitForCard({ self.cardFrame() }, timeout: 10) == nil { placeChargePoint(); seedStage(["stage": first]); home() }
            if let f = waitForCard({ self.cardFrame() }) { Thread.sleep(forTimeInterval: 3); liveLine = displayLiveCheck(f) }
        }
        guard seedStage(seed, foreground: 5) else { return record(gid: gid, row: "PROBE", target: key, pass: false, detail: "not seeded") }
        home()
        var at: CGPoint?
        var card = CGRect.zero
        if lock {
            lockAndWake(); Thread.sleep(forTimeInterval: 2)
            let shot = ScreenText.read(springboard.frame)
            if let site = ScreenText.find(Self.site, in: shot).first {
                card = CGRect(x: 10, y: site.minY - 16, width: springboard.frame.width - 20, height: 170)
            }
            at = ScreenText.keys(key, in: ScreenText.read(card)).first.map { CGPoint(x: $0.midX, y: $0.midY) }
        } else if noAX {
            Thread.sleep(forTimeInterval: 1)
            let width = XCUIScreen.main.screenshot().image.size.width   // not springboard.frame: no query
            card = CGRect(x: 10, y: Self.homeTop, width: width - 20, height: 200)   // page 1, first widget
            liveLine = displayLiveCheck(card)
            at = ScreenText.keys(key, in: ScreenText.read(card)).first.map { CGPoint(x: $0.midX, y: $0.midY) }
        } else {
            if waitForCard({ self.cardFrame() }, timeout: 10) == nil { placeChargePoint(); seedStage(seed); home() }
            guard let f = waitForCard({ self.cardFrame() }) else { return record(gid: gid, row: "PROBE", target: key, pass: false, detail: "no card") }
            card = f
            at = readCard(in: f).first(where: { $0.isButton && $0.label == key }).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        }
        guard let point = at else { return record(gid: gid, row: "PROBE", target: key, pass: false, detail: "'\(key)' not found") }
        Thread.sleep(forTimeInterval: 3)
        // Precondition (2026-12-21): is the display live? The card's own countdown read by OCR for 10 s,
        // with no accessibility query in between; a live display draws ~10 different times.
        if seed["liveCheck"] as? Bool == true { liveLine = displayLiveCheck(card) }
        let caption = seed["caption"] as? String ?? ""
        let seq = stubSeq()
        NSLog("TAPMATRIX-PROBE %@", "the one tap on '\(key)' at \(point)")
        let tappedAt = Date()
        tap(point)
        // Tap -> the step visible: OCR of the card (a screenshot and Vision, ~0.3 s a look; the
        // accessibility read takes ~5 s, too slow to time this), every look until 20 s.
        // And by live accessibility query (the card's own "Not yet" key and caption; the widget only, the
        // Lock Screen has no tree), alternating with OCR, so the two clocks can be compared; each
        // screenshot's hash of the card shows whether the picture moved at all (2026-12-21: a countdown
        // read the same for 20 s). Full screenshots at a few marks, for the video side by side.
        var visibleAfter: Double?, axAfter: Double?
        var lines: [String] = []
        var nextLog = 2.0, look = 0
        var hashes: [String] = []
        var marks: [Double] = [1, 3, 6, 12, 19]
        // A nudge (2026-12-21 experiment): one tap on blank wallpaper, away from every widget, at this time.
        var nudge = seed["nudgeAt"] as? Double
        // A page swipe away and back (2026-12-21 experiment): SpringBoard re-hosts the widget's view.
        var swipe = seed["swipeAt"] as? Double
        while Date().timeIntervalSince(tappedAt) < 20 {
            if let w = swipe, Date().timeIntervalSince(tappedAt) >= w {
                swipe = nil
                NSLog("TAPMATRIX-PROBE %@", String(format: "swipe: to page 2 and back at +%.2f s", Date().timeIntervalSince(tappedAt)))
                springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.8); springboard.swipeRight(); Thread.sleep(forTimeInterval: 0.8)
                NSLog("TAPMATRIX-PROBE %@", String(format: "swipe: back at +%.2f s", Date().timeIntervalSince(tappedAt)))
            }
            if let n = nudge, Date().timeIntervalSince(tappedAt) >= n {
                nudge = nil
                NSLog("TAPMATRIX-PROBE %@", String(format: "nudge: a tap on blank wallpaper at +%.2f s", Date().timeIntervalSince(tappedAt)))
                tap(CGPoint(x: springboard.frame.midX, y: springboard.frame.height * 0.66))
            }
            let shot = XCUIScreen.main.screenshot()
            let drawn = ScreenText.read(card)
            let t = Date().timeIntervalSince(tappedAt)
            hashes.append(regionHash(card))
            if visibleAfter == nil, !caption.isEmpty, ScreenText.drawsAll([caption], in: drawn) {
                visibleAfter = t
                NSLog("TAPMATRIX-PROBE %@", String(format: "step visible (OCR) %.2f s after the tap", t))
            }
            if !lock, !noAX, axAfter == nil, look % 2 == 0, !caption.isEmpty,
               liveCount("Not yet", button: true, in: card) == 1, liveCount(caption, button: false, in: card) == 1 {
                axAfter = Date().timeIntervalSince(tappedAt)
                NSLog("TAPMATRIX-PROBE %@", String(format: "step in the accessibility tree %.2f s after the tap", axAfter ?? 0))
            }
            if let m = marks.first, t >= m {
                marks.removeFirst()
                let name = String(format: "tapmatrix__probe__%@__%04.1fs.png", Self.slug(key), t)
                do { try shot.pngRepresentation.write(to: Render.outputDir.appendingPathComponent(name)) }
                catch { NSLog("TAPMATRIX-PROBE %@", "screenshot \(name) not saved: \(error)") }
            }
            if t >= nextLog {
                let log = stubLog(since: seq)
                let line = String(format: "+%.1fs", t) + " commands=\(log.commands.map { $0.0 }) services=\(log.services) opens=\(log.opens)"
                    + " pictures=\(Set(hashes).count)/\(hashes.count) card: \(ScreenText.describe(drawn))"
                NSLog("TAPMATRIX-PROBE %@", line); lines.append(line); nextLog += 2
            }
            look += 1
            Thread.sleep(forTimeInterval: 0.1)
        }
        lines.insert(axAfter.map { String(format: "step in the accessibility tree %.2f s after the one tap", $0) }
                     ?? (lock ? "accessibility: no tree on the Lock Screen" : "step NOT in the accessibility tree within 20 s"), at: 0)
        lines.insert(visibleAfter.map { String(format: "step visible (OCR) %.2f s after the one tap", $0) } ?? "step NOT visible (OCR) within 20 s", at: 0)
        if !liveLine.isEmpty { lines.insert(liveLine, at: 0) }
        record(gid: gid, row: "PROBE", target: key, pass: true, detail: lines.joined(separator: " || "))
        if lock { unlock() }
    }

    /// Is the display live? The card's own countdown read by OCR for 10 s, no accessibility query in
    /// between; a live display draws about ten different values (2026-12-21).
    func displayLiveCheck(_ card: CGRect) -> String {
        var seen: [String] = []
        let until = Date().addingTimeInterval(10)
        while Date() < until {
            let text = ScreenText.read(card).map(\.text).joined(separator: " ")
            if let r = text.range(of: "[0-9]+:[0-9][0-9](?! ?[AP]M)", options: .regularExpression) {
                let v = String(text[r]); if seen.last != v { seen.append(v) }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let line = "display live check: \(seen.count) countdown values in 10 s \(seen)"
        NSLog("TAPMATRIX-PROBE %@", line)
        return line
    }

    // MARK: - Seeding

    /// The stub serves `seed.stage` (and its probe / command mode); then Hearth is opened with the
    /// stub once, so the app reloads the widgets (and, in a run stage, starts its Live Activity).
    /// Waits until the widget extension read the stage (its User-Agent in the stub's log).
    @discardableResult
    func seedStage(_ seed: [String: Any], foreground: TimeInterval = 2.5) -> Bool {
        stageShown = seed["cardFrom"] == nil   // first of all: a seed that fails halfway leaves nothing to tap
        if let before = seed["cardFrom"] as? String {   // Hearth starts a card only in the waitlist: it is started there, then the stage comes
            guard postStage(["stage": before]) else { return false }
            let first = launch(["-tapMatrixStub", config.stub.absoluteString], appearance: .dark, demoHouse: false)
            Thread.sleep(forTimeInterval: foreground)
            answerHearthPermissions(wait: 0)
            first.terminate()
        }
        guard postStage(seed) else { return false }
        let seq = stubSeq()
        let extra = seed["args"] as? [String] ?? []
        let appearance: Render.Appearance = seed["appearance"] as? String == "light" ? .light : .dark   // a probe may ask for light
        let app = launch(["-tapMatrixStub", config.stub.absoluteString] + extra, appearance: appearance, demoHouse: false)
        Thread.sleep(forTimeInterval: foreground)
        answerHearthPermissions(wait: 0)
        app.terminate()
        answerHearthPermissions(wait: 1.5)
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if stubLog(since: seq).widgetReads > 0 { Thread.sleep(forTimeInterval: 2.5); return stageShown || showsStage(seed) }
            Thread.sleep(forTimeInterval: 1)
        }
        NSLog("TAPMATRIX seed %@: no widget read seen in 25 s (going on)", seed["stage"] as? String ?? "?")
        return stageShown || showsStage(seed)
    }

    /// False only after a stage started from another one (`cardFrom`) wasn't seen on its card: nothing is tapped then.
    private var stageShown = true
    static let notShown = "HARNESS FAULT: the card still shows the stage it was started from, or none: not tapped"

    /// The card on the Lock Screen (the island is the same activity) draws exactly the stage's keys and none of any other stage's: the card it
    /// was started from, a hold, would answer some of the same taps.
    private func showsStage(_ seed: [String: Any]) -> Bool {
        let keys = seed["cardKeys"] as? [String] ?? [], others = seed["cardNot"] as? [String] ?? []
        lockAndWake(); defer { unlock() }
        allowLiveActivities()   // a new Simulator's first card has iOS's ask over it
        let until = Date().addingTimeInterval(12)
        repeat {
            let lines = ScreenText.read(springboard.frame)
            stageShown = Self.isStage(lines.map(\.text), joined: ScreenText.stacked(lines).map(\.text), keys: keys, others: others)
            if stageShown { return true }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < until
        Render.shot("tapmatrix__stage-not-shown", group: "tap-matrix", reached: seed["stage"] as? String ?? "", shows: "another stage's card, or none", source: "SpringBoard")
        return false
    }

    /// `joined`: the same lines, a key on two lines as one. A foreign key counts wherever it is read: joined to a text above it, it is still there.
    static func isStage(_ lines: [String], joined: [String], keys: [String], others: [String]) -> Bool {
        func once(_ k: String) -> Bool { lines.filter { ScreenText.isKey($0, label: k) }.count == 1 || joined.filter { ScreenText.isKey($0, label: k) }.count == 1 }
        return !keys.isEmpty && !others.isEmpty && keys.allSatisfy(once)
            && !others.contains { o in (lines + joined).contains { ScreenText.isKey($0, label: o) } }
    }

    /// Whether the stage served now loses its commands: then the stub remembers each step's request (`stepClosed`).
    private var commandsLost = false

    /// The card is seen at its own keys, so the step of the case before is closed and the next one's request is rightly a new one: the stub
    /// forgets the old. Only at a case's start, never within one: there another id is a second command. False: it didn't.
    private func stepClosed() -> Bool {
        guard commandsLost, let url = URL(string: config.stub.absoluteString + "/_stub/step-closed") else { return !commandsLost }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        return send(request)?["ok"] as? Bool == true
    }

    /// The stub serves `seed`'s stage, modes and probe again (no launch): both posts must succeed.
    func postStage(_ seed: [String: Any]) -> Bool {
        guard let stage = seed["stage"] as? String else { return false }
        commandsLost = seed["commandMode"] as? String == "lost"
        var body: [String: Any] = ["id": stage]
        if let mode = seed["commandMode"] as? String { body["commandMode"] = mode }
        body["ha"] = seed["ha"] as? Int ?? 200
        for k in ["haPatch", "serviceMode", "confirmAfter", "home", "link", "after", "lateReads", "times", "endsIn", "endsAs", "afterService", "stopTarget"] { if let v = seed[k] { body[k] = v } }
        let answer = stubAnswer("/_stub/stage", body)
        stageEnds = answer?["ends"] as? Double
        return answer != nil && (seed["endsIn"] == nil || stageEnds != nil) && stubPost("/_stub/stage", ["probe": seed["probe"] as? Int ?? 200])
    }

    private func sentWhile(_ place: () -> Void) -> String? {
        let seq = stubSeq()
        place()
        return Self.placementSent(provenLog(since: seq))
    }

    /// What placing a widget sent or opened (its long press can land on a widget's key), or that the log couldn't be read
    /// (pure, self-tested); nil: nothing.
    static func placementSent(_ log: StubLog) -> String? {
        guard log.readable else { return "the log couldn't be read after placing the widget" }
        let sent = log.commands.map { $0.0 } + log.services, opens = log.opens
        return sent.isEmpty && opens.isEmpty ? log.unproven : "placing the widget sent \(sent) and opened \(opens)"
    }

    /// Why the widget just placed isn't proven Hearth's: SpringBoard's own icon around it must be Hearth's (Apple's
    /// Batteries has the same title). Which of Hearth's it is, its marker and identity say.
    /// Hearth's widgets on every page of the Home Screen, by where each is drawn; nil: the pages couldn't be walked to their end.
    private func hearthWidgets() -> [String]? {
        home()
        for _ in 0..<6 { springboard.swipeRight(); Thread.sleep(forTimeInterval: 0.4) }
        var there: [String] = [], ended = false
        for page in 0..<8 {
            let screen = springboard.frame
            let here = nodes().filter { $0.type == .icon && $0.label == "Hearth" && $0.frame.width > 120 && screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            there += here.map { "page \(page + 1) at \(Int($0.frame.minX)),\(Int($0.frame.minY)), \(Int($0.frame.width))×\(Int($0.frame.height))" }
            if springboard.descendants(matching: .any)["App Library"].exists { ended = true; break }
            springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.8)
        }
        NSLog("TAPMATRIX Hearth's widgets on the Home Screen: %@", ended ? "\(there)" : "not known, its last page wasn't reached")
        home()
        return ended ? there : nil
    }

    /// A Gate runs with its own widget only (pure, self-tested).
    static func aloneFault(_ widgets: [String]?) -> String? {
        guard let widgets else { return "which widgets of Hearth's are on the Home Screen isn't known" }
        return widgets.count == 1 ? nil : "\(widgets.count) widgets of Hearth's are on the Home Screen, not its own alone: \(widgets)"
    }

    private func notHearths(_ frame: CGRect) -> String? {
        let owners = nodes().filter { $0.type == .icon && $0.frame.width > 120 && $0.frame.insetBy(dx: -4, dy: -4).contains(frame) }.map(\.label)
        return Self.isHearths(owners) ? nil : "the widget found after placing is \(owners.isEmpty ? "nobody's" : "\(owners)"), not Hearth's"
    }

    static func isHearths(_ owners: [String]) -> Bool { owners == ["Hearth"] }

    private func placeChargePoint() {
        TapMatrixPlacement.add(galleryTitle: "ChargePoint")
    }

    // MARK: - SpringBoard

    struct Item: Hashable {
        let label: String
        let isButton: Bool
        let frame: CGRect
        /// Whether the element would take a tap at its point (not under a higher layer).
        var hittable = true
        func hash(into h: inout Hasher) { h.combine(label); h.combine(isButton) }
        static func == (a: Item, b: Item) -> Bool { a.label == b.label && a.isButton == b.isButton }
    }

    /// One element of a SpringBoard snapshot, its frame in SCREEN points.
    struct Node {
        let type: XCUIElement.ElementType
        let label: String
        let identifier: String
        let frame: CGRect
        /// The Home Screen widget (an `.icon`) it belongs to, in screen points; nil outside one.
        let widget: CGRect?
    }

    /// The snapshot, flattened. A widget's hosted content reports its frames in the widget's own
    /// space (probe 2026-12-20: the backstop at {0,0} under an icon at (24,88)), so its descendants
    /// are moved by the icon's origin (content centred in the icon's width, at its top).
    func nodes() -> [Node] {
        guard let root = try? springboard.snapshot() else { return [] }
        var out: [Node] = []
        func walk(_ s: XCUIElementSnapshot, offset: CGPoint, widget: CGRect?) {
            var f = s.frame.offsetBy(dx: offset.x, dy: offset.y)
            var nextOffset = offset, nextWidget = widget
            if s.elementType == .icon, let first = s.children.first, s.frame.width > 120 {
                let local = first.frame.minX < s.frame.minX - 1 || first.frame.minY < s.frame.minY - 1
                if local {
                    let dx = s.frame.minX + (s.frame.width - first.frame.width) / 2 - first.frame.minX
                    nextOffset = CGPoint(x: offset.x + dx, y: offset.y + s.frame.minY - first.frame.minY)
                }
                let content = CGRect(x: s.frame.minX + (s.frame.width - first.frame.width) / 2, y: s.frame.minY,
                                     width: first.frame.width, height: first.frame.height)
                nextWidget = content
                f = s.frame
            }
            out.append(Node(type: s.elementType, label: s.label, identifier: s.identifier, frame: f, widget: widget))
            s.children.forEach { walk($0, offset: nextOffset, widget: nextWidget) }
        }
        walk(root, offset: .zero, widget: nil)
        return out
    }

    /// The Home Screen widget whose content holds a text starting with (or containing) `marker`, in
    /// screen points, located as the fix lane's CpWidgetTapsTests does (queries reach a widget's remote
    /// content; SpringBoard's snapshot does not): the text by query, then the widget-sized container
    /// holding it. Kept as the scope `labels(in:)` reads.
    func widgetFrame(containing marker: String, prefix: Bool = true, family: String = "medium") -> CGRect? {
        guard let best = widgetCandidates(containing: marker, prefix: prefix, family: family).first else { return nil }
        scope = best.element
        return best.frame
    }

    /// Every widget of this page whose content holds the marker, the smallest container of each, smallest first.
    private func widgetCandidates(containing marker: String, prefix: Bool, family: String) -> [(element: XCUIElement, frame: CGRect)] {
        let predicate = prefix ? NSPredicate(format: "label BEGINSWITH %@", marker)
                               : NSPredicate(format: "label CONTAINS[c] %@", marker)
        // Any element type (a fitted line can be an "other"); never isHittable (a widget's remote
        // content may report false while drawn).
        // Debug run 2026-12-21: the Live Activity in the Dynamic Island also starts "ChargePoint…",
        // and its top-of-screen container was taken for the card (so the card was never placed and
        // blank taps hit the island and the Maps widget). Only text below the status bar and
        // island counts, inside a widget-sized container that also lies below it.
        let texts = springboard.descendants(matching: .any).matching(predicate)
        var centers: [CGPoint] = []
        for i in 0..<min(texts.count, 24) {   // past any text above the line: every candidate below it
            let t = texts.element(boundBy: i)
            if t.exists, t.frame.midY > Self.homeTop { centers.append(CGPoint(x: t.frame.midX, y: t.frame.midY)) }
        }
        guard !centers.isEmpty else { return [] }
        // Widget-sized, filtered here: XCUI query predicates can't read into `frame` (a key path like
        // frame.size.height is refused at run time: XCTElementQueryInvalidPredicate, full run 2).
        let containers = springboard.otherElements.containing(predicate)
        var fitting: [(element: XCUIElement, frame: CGRect)] = []
        for i in 0..<min(containers.count, 32) {
            let c = containers.element(boundBy: i)
            guard c.exists else { continue }
            let f = c.frame
            guard f.minY >= Self.homeTop, Self.fits(f, family: family) else { continue }
            guard centers.contains(where: f.contains), springboard.frame.contains(CGPoint(x: f.midX, y: f.midY)) else { continue }
            fitting.append((c, f))
        }
        return Self.distinct(fitting.map(\.frame)).map { fitting[$0] }
    }

    /// A container the size of a `family` widget (iPhone 17 Pro: small ≈ 170 pt square, medium ≈ 364 × 170,
    /// large ≈ 364 × 382; generous bounds), so a small widget is never taken for a medium one (round-4 minor).
    static func fits(_ f: CGRect, family: String) -> Bool {
        switch family {
        case "small": return f.width > 120 && f.width < 220 && f.height > 120 && f.height < 220
        case "large": return f.width > 280 && f.height > 300 && f.height < 460
        default: return f.width > 280 && f.height > 120 && f.height < 220
        }
    }

    /// Where the Home Screen's pages start (iPhone 17 Pro): above it are the status bar and the Dynamic
    /// Island, whose Live Activity draws the same words as the card.
    static let homeTop: CGFloat = 58

    /// An app outcome's proof words (appShows `all`, appSends `resultAny`), and which of them were
    /// already drawn at the mark (or before the action): a proof must be caused by the action.
    private var proofWords: [String] = []
    private var proofBefore: [String]?

    /// Why an APP-SHEETS title check failed, with what the app drew.
    private var titleMiss: String?

    /// The last app seed (stage and link), so a group seeds once per change.
    private var lastAppSeed = ""
    /// The last app case changed the stub mid-case: the next case re-serves its stage.
    private var stubDirty = false

    /// What the app draws (labels of its buttons and texts, from one snapshot), for a failure's detail.
    func appLabels() -> [String] {
        guard hearth.state == .runningForeground, let snap = try? hearth.snapshot() else { return [] }
        var out: [String] = []
        func walk(_ n: XCUIElementSnapshot) {
            if !n.label.isEmpty, n.elementType == .button || n.elementType == .staticText || n.elementType == .cell {
                out.append((n.elementType == .staticText ? "" : "[\(n.elementType == .button ? "b" : "c")] ") + n.label)
            }
            n.children.forEach(walk)
        }
        walk(snap)
        return Array(out.prefix(40))
    }

    /// A text anywhere in the app (any layer, scrolled out of view or not).
    func appHasText(_ text: String) -> Bool {
        guard hearth.state == .runningForeground else { return false }
        let q = hearth.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        return Self.hasText((0..<min(q.count, 6)).map { q.element(boundBy: $0).exists })
    }

    /// The same by what an element holds (a text field's words are its value, not its label).
    func appHasValue(_ text: String) -> Bool {
        guard hearth.state == .runningForeground else { return false }
        return hearth.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch.exists
    }

    /// Text is there if any match exists, covered or below the fold alike (round-4: never hittability).
    static func hasText(_ matches: [Bool]) -> Bool { matches.contains(true) }

    /// The Home Screen in front, nothing sent (any brain command, the plug re-check included, or
    /// service) and nothing opened: what a no-op, a step and a close all need (pure, self-tested).
    static func isQuiet(front: String, _ log: StubLog) -> Bool {
        log.readable && front == "springboard" && log.commands.isEmpty && log.services.isEmpty && log.opens.isEmpty
    }

    /// An in-app read: a real read, and nothing sent beside it but the plug re-check (round-4 check).
    static func appReadsPass(_ log: StubLog) -> Bool {
        log.reads > 0 && undeclared(outcome: "appReads", expect: [:], log: log, after: 0) == nil
    }

    /// An in-app change that sends nothing: no brain command at all and no service call.
    /// Exactly the app the key names came to the front, and Hearth sent nothing. Pure, self-tested.
    static func leftFor(_ want: String?, front: String, _ log: StubLog) -> Bool { want != nil && front == want && appNoSendPass(log) && log.settingsSent == 0 }
    static func appNoSendPass(_ log: StubLog) -> Bool { log.readable && log.commands.isEmpty && log.services.isEmpty }

    /// The live query for a label: exact, or with every run of digits as any digits (pure, self-tested).
    static func livePredicate(_ label: String) -> NSPredicate {
        guard label.rangeOfCharacter(from: .decimalDigits) != nil else { return NSPredicate(format: "label == %@", label) }
        return NSPredicate(format: "label MATCHES %@", livePattern(label))
    }

    /// The key a snapshot's labels are grouped by: the label, or its digit shape when it has digits.
    static func liveKey(_ label: String) -> String {
        label.rangeOfCharacter(from: .decimalDigits) == nil ? label : "~" + livePattern(label)
    }

    static func livePattern(_ label: String) -> String {
        var out = "", digits = false
        for ch in label {
            if ch.isNumber { if !digits { out += "[0-9]+" }; digits = true; continue }
            digits = false
            out += NSRegularExpression.escapedPattern(for: String(ch))
        }
        return out
    }

    /// A text drawn in the app's topmost layer: it exists and takes a tap (nothing covers it).
    func appShowsHittable(_ text: String) -> Bool {
        let q = hearth.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
        for i in 0..<min(q.count, 6) {
            let el = q.element(boundBy: i)
            if el.exists, liveRead(el)?.1 == true { return true }
        }
        return false
    }

    /// A widget step closed (pure, self-tested): the card is read and drawn, each base key is back
    /// exactly once, and none of the step's words is left.
    static func cardCloses(_ items: [Item], baseKeys: [String], absent: [String]) -> Bool {
        let buttons = items.filter(\.isButton).map(\.label)
        let keysBack = !baseKeys.isEmpty && Set(baseKeys).allSatisfy { k in buttons.filter { $0 == k }.count == 1 }
        return !items.isEmpty && keysBack && !items.contains { i in absent.contains { i.label.hasPrefix($0) } }
    }

    /// An app proof counts only if it is drawn now (topmost layer) and was not drawn before the action.
    static func proofIsNew(_ text: String, before: Set<String>, drawnNow: Bool) -> Bool { !before.contains(text) && drawnNow }

    /// The card's keys when the case began (its base), for a close.
    private var caseBaseKeys: [String] = []
    /// The card's elements when the case began (a flow's `tapWhere` taps a base key's place).
    private var caseBaseItems: [Item] = []
    /// The base key whose place a flow tapped blind (recorded in the case's detail).
    private var blindTap: String?
    /// How far apart the case's `tapTwice` came (recorded in its detail).
    private var doubleTapGap: TimeInterval?
    /// Whether the key a `seen` step waits for was seen between its two taps, and when.
    private var seenNote: String?
    /// Every tap on a card since the last result, with the case it was made for (taps inside Hearth's own app aren't in it).
    private var tapsMade: [(id: String, at: Date)] = []
    /// And how that fell between Hearth's own marks (QA-252), in words.
    private var doubleTapMarks: String?
    /// The touches of this case's flow, each from before it was asked for to after it was made (seconds since 1970).
    private var touches: [ClosedRange<Double>] = []
    /// Where the blind tap was made, and why it can't be said to have met its key (`landed`).
    private var blindAt: CGPoint?, landingFault: String?
    /// From when on the new key could come, when that isn't the tap before (`tapWhenRead`).
    private var newKeyFrom: Double?
    private var blindRead: (entity: String, at: Double?)?   // the read the last blind tap waited for
    /// The last look of `waitDrawn`: its start, its end, and the word it saw.
    private var oldRoundEnd: Int?   // the log's length at the last old-drawing round's last read
    private var seenDrawnAt: Double?
    /// What `alertSaid` read of Hearth's notification after the last tap.
    private var alertNote: String?
    /// Labels the last re-host read drew on two lines (recorded: coordinator, 2026-12-22, the Snooze keys).
    private var lastWrapped: [String] = []

    /// Which of the step's words the card drew (live) just before the judged tap (or the flow's mark);
    /// nil when not read, and then no step passes.
    private var stepBefore: Set<String>?
    /// The card's key counts (live) just before a no-op's tap (or its mark); nil: not read, no no-op passes.
    private var keysBefore: [String: Int]?
    /// The card's every key and text (digit shape) just before a no-op's tap; nil: not read, no no-op passes.
    private var sigBefore: [String]?

    /// Every key and text the card holds, by digit shape, sorted: one snapshot of its scope (a no-op's card
    /// is at its base, where a snapshot is quick); the island: SpringBoard's snapshot of its frame. nil: unread.
    func cardSignature(_ frame: CGRect) -> [String]? {
        if scope == nil { return labels(in: frame).map { ($0.isButton ? "b:" : "t:") + Self.liveKey($0.label) }.sorted() }
        guard let scope = scopeFor(frame), let snap = try? scope.snapshot() else { return nil }
        var out: [String] = []
        func walk(_ n: XCUIElementSnapshot) {
            if !n.label.isEmpty, n.elementType == .button || n.elementType == .staticText {
                out.append((n.elementType == .button ? "b:" : "t:") + Self.liveKey(n.label))
            }
            n.children.forEach(walk)
        }
        walk(snap)
        return out.sorted()
    }

    /// What the group's card must not draw (`hides`, pure, self-tested): with it, it is another card than the case names.
    static func hiddenDrawn(_ hides: [String], labels: [String]) -> String? {
        for pattern in hides {
            if let drawn = labels.first(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
                return "not the card this case names: it draws '\(drawn)'"
            }
        }
        return nil
    }

    /// Why the widget read isn't the group's own (pure, self-tested); nil when it is, or none is named.
    static func identityMissing(_ pattern: String?, labels: [String]) -> String? {
        guard let pattern else { return nil }
        return labels.contains { $0.range(of: pattern, options: .regularExpression) != nil }
            ? nil : "not the group's widget: no label matches its own /\(pattern)/"
    }

    /// Discovery's expected label (pure, self-tested): a key by its exact label, case aside; the group's
    /// marker inside a text, as the widget itself was found.
    static func expectedDrawn(_ want: String, label: String, isMarker: Bool) -> Bool {
        isMarker ? label.range(of: want, options: .caseInsensitive) != nil : label.caseInsensitiveCompare(want) == .orderedSame
    }

    /// An early second tap (pure, self-tested): nothing sent or opened, "Tap again" drawn, and the step's own
    /// keys drawn (named: a step with no keys named never passes).
    static func earlyPass(quiet: Bool, tapAgain: Bool, keys: [String], keysDrawn: Bool) -> Bool {
        quiet && tapAgain && !keys.isEmpty && keysDrawn
    }

    /// A no-op (pure, self-tested): nothing sent or opened, its fresh pictures equal, its keys' live counts
    /// equal, and every key and text it holds the same before and after (both read).
    static func noopPass(quiet: Bool, changed: Bool, keysBefore: [String: Int]?, keysAfter: [String: Int],
                         sigBefore: [String]?, sigAfter: [String]?) -> Bool {
        guard let sigBefore, let sigAfter, !sigBefore.isEmpty else { return false }
        return quiet && !changed && keysUnchanged(before: keysBefore, after: keysAfter) && sigBefore == sigAfter
    }

    /// The card's keys at its base and a step's own keys, each counted by live query.
    func liveKeys(in frame: CGRect) -> [String: Int] {
        // The card is looked up once for this read and never kept for another: a read after a tap finds it anew.
        let card = scope == nil ? nil : scopeFor(frame)
        return Dictionary(uniqueKeysWithValues: Set(caseBaseKeys).union(Self.stepButtonWords).map { word in
            (word, scope == nil ? liveCount(word, button: true, in: frame) : card.map { Self.count(word, button: true, on: $0) } ?? -1)
        })
    }

    /// A no-op left the card's keys as they were (pure, self-tested): read before and after, both real
    /// reads (no -1: the card's scope not found), and every count the same.
    static func keysUnchanged(before: [String: Int]?, after: [String: Int]) -> Bool {
        guard let before, !before.isEmpty, before.values.allSatisfy({ $0 >= 0 }) else { return false }
        return before == after
    }

    static func describeCounts(_ c: [String: Int]) -> String { c.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ",") }
    /// The current case's step words (its `all`), for a flow's mark.
    private var currentStepWords: [String]?

    /// A flow's `mark` step: what is judged starts there (the steps before it set the state up).
    private var markSeq: Int?
    private var markHash: String?

    /// The widget `labels(in:)` reads (its own queries), set by `widgetFrame`.
    private var scope: XCUIElement?

    /// Every labelled button and text inside `frame`, in screen points. Inside a widget: the scope
    /// widget's own buttons and texts by query (`count`, each `exists`-checked before it is read, so a
    /// redraw can't stop the test). Elsewhere (the island): SpringBoard's snapshot.
    func labels(in frame: CGRect) -> [Item] {
        // Settle and re-read (up to 3 reads, 0.8 s apart) while a read is faulty: a card mid-redraw
        // (a step opening) reads short once (recorded run 1). The verdict rule is unchanged: a fault
        // left after the third read still fails whatever judged it.
        var items = readCard(in: frame)
        for _ in 0..<2 where lastReadFault != nil {
            Thread.sleep(forTimeInterval: 0.8)
            readFaults.removeLast()   // only the read the judge keeps counts
            items = readCard(in: frame)
        }
        // One element exposed twice at the same place (an accessibility copy of a line, recorded run 1)
        // is one element; the same words at two places stay two (and are ambiguous).
        var seen: [Item] = []
        for i in items where !seen.contains(where: { $0.label == i.label && $0.isButton == i.isButton
            && abs($0.frame.midX - i.frame.midX) < 1 && abs($0.frame.midY - i.frame.midY) < 1 }) { seen.append(i) }
        return seen
    }

    private func readCard(in frame: CGRect) -> [Item] {
        lastReadFault = nil; lastReadPath = ""
        guard frame.width > 0 else { return [] }
        let started = Date()
        defer {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            readTimes.append(ms)
            if let f = lastReadFault { readFaults.append(f) }
        }
        if let scope = scopeFor(frame) {
            // The same picture of the card (pixel hash of the whole card) within 15 s is the same read: a
            // card read costs ~5 s (probe 4), and discovery reads before every tap. Only while nothing was
            // tapped since (2026-12-21 probe: the Home Screen's pixels held still for 20 s while the step
            // was drawn in the accessibility tree, so a post-tap read by picture returned the pre-tap card).
            let picture = regionHash(frame)
            if let cache = readCache, Self.cacheUsable(cachedEpoch: cache.epoch, epoch: tapEpoch, samePicture: cache.picture == picture,
                                                       sameFrame: cache.frame == frame, age: Date().timeIntervalSince(cache.at)) {
                lastReadPath = "snapshot (same picture)"
                return cache.items
            }
            var snapshotCount = 0
            settleTree(scope)
            if let trusted = snapshotLabels(scope, frame: frame, count: &snapshotCount) {
                lastReadPath = "snapshot"
                readCache = (picture, frame, Date(), tapEpoch, trusted)
                return trusted
            }
            readCache = nil
            lastReadPath = "fallback"
            // Per-element queries. Each element is confirmed by its own snapshot (which throws, never
            // fails the method) before its hittability is read; one that vanishes mid-read, or more
            // than the cap, or fewer than the snapshot saw, is a recorded fault (quick check of 2779bf51).
            var out: [Item] = []
            for (query, isButton) in [(scope.buttons, true), (scope.staticTexts, false)] {
                let n = query.count
                if n > Self.readCap { lastReadFault = "more than \(Self.readCap) \(isButton ? "buttons" : "texts") on the card" }
                for i in 0..<min(n, Self.readCap) {
                    let el = query.element(boundBy: i)
                    guard let snap = try? el.snapshot() else {
                        lastReadFault = "an element vanished mid-read (\(isButton ? "button" : "text") \(i))"; continue
                    }
                    guard !snap.label.isEmpty else { continue }
                    // Screen points (the element's own snapshot is in widget coordinates).
                    guard let (f, hittable) = liveRead(el, hittability: isButton) else {
                        lastReadFault = "an element vanished mid-read (\(isButton ? "button" : "text") \(i))"; continue
                    }
                    guard frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: f.midX, y: f.midY)) else {
                        lastReadFault = "'\(snap.label)' read outside the card"; continue
                    }
                    out.append(Item(label: snap.label, isButton: isButton, frame: f, hittable: hittable))
                }
            }
            if snapshotCount > 0, out.count < snapshotCount, lastReadFault == nil {
                lastReadFault = "the fallback read \(out.count) elements where the snapshot saw \(snapshotCount)"
            }
            return out
        }
        lastReadPath = "springboard-snapshot"
        if onIsland { return readIsland() }
        return nodes().compactMap { n in
            guard !n.label.isEmpty, n.widget == nil,
                  frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: n.frame.midX, y: n.frame.midY)) else { return nil }
            // A snapshot can't tell what a higher layer covers (review I8): hittable only when the
            // live element at that frame says so.
            switch n.type {
            case .button: return Item(label: n.label, isButton: true, frame: n.frame, hittable: liveHittable(n, type: .button))
            case .staticText, .image: return Item(label: n.label, isButton: false, frame: n.frame, hittable: false)   // never asked
            default: return nil
            }
        }
    }

    // MARK: - The open Dynamic Island (IslandPicture)

    /// Set while `runIsland` runs: every read and every tap is then one of the open Island, or none.
    private var onIsland = false
    /// How far apart an early tap came on the Lock Screen, and how each link of a case with `links` came: said with the case's result.
    private var earlyGap = "", linksCame = ""
    /// The card's keys and texts right after a judged tap (`list`): said with the case's result, green or red.
    private var listSeen = ""
    /// Connections of the set-up without a request (`SilentConnections.note`): the next result's own field "setup", never its detail, which
    /// other scripts read; after the last result, the method's end line.
    private var silentSetup: [String] = []
    /// Set while `runCompact` runs: its taps aren't checked in a picture, and each of its results says so.
    private var onClosedIsland = false
    /// The Island's keys as last read, on the screen (`tap` checks that they are drawn there).
    private var islandKeys: [(label: String, frame: CGRect)] = []
    /// Why the case's tap wasn't made; said with the case's result, which then never passes. No further tap until then.
    private var islandFault: String?
    /// The pictures just before the case's taps, saved with its result (not before the tap: a second tap has less than a second).
    private var islandShots: [(picture: CardPicture, at: CGPoint, keys: [CGRect], taken: Date, age: TimeInterval)] = []
    /// What XCUITest says of the tapped key (information only: it looks at the place the snapshot names, not where the key is drawn).
    private var islandHittable = ""
    /// The picture a tap stands on is at most this old when the tap is made.
    static let islandPictureAge: TimeInterval = 1

    /// The top of the screen now.
    private func islandPicture() -> CardPicture? {
        let image = XCUIScreen.main.screenshot().image, k = image.scale
        guard let crop = image.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: image.size.width * k, height: IslandPicture.height * k)) else { return nil }
        return Self.picture(crop, scale: k, origin: .zero, countdowns: [], working: [])
    }

    /// The open Island's keys and texts, on the screen; [] when it isn't open. A key takes a tap where it is drawn whole: XCUITest's
    /// own answer (`isHittable`) looks at the place the snapshot names, which isn't the key's, so it isn't asked here.
    private func readIsland() -> [Item] {
        islandKeys = []
        guard let picture = islandPicture(), let island = IslandPicture.shape(in: picture) else { lastReadPath = "springboard-snapshot (the Island isn't open)"; return [] }
        let all = nodes().filter { !$0.label.isEmpty && $0.widget == nil && [.button, .staticText, .image].contains($0.type) }
        func inside(_ n: Node, _ by: CGPoint) -> Bool { island.contains(CGPoint(x: n.frame.midX + by.x, y: n.frame.midY + by.y)) }
        for from in [island.origin, .zero] {
            let here = all.filter { inside($0, from) }, keys = here.filter { $0.type == .button }.map(\.frame)
            guard !here.isEmpty, IslandPicture.shift(keys: keys, texts: here.filter { $0.type == .staticText }.map(\.frame), island: island, in: picture) == from else { continue }
            let items = here.map { Item(label: $0.label, isButton: $0.type == .button, frame: $0.frame.offsetBy(dx: from.x, dy: from.y), hittable: $0.type == .button) }
            islandKeys = items.filter(\.isButton).map { ($0.label, $0.frame) }
            return items
        }
        lastReadFault = "NOT PROVEN: the Island (\(island)) doesn't draw its keys and texts where they are read: \(all.filter { inside($0, island.origin) }.map { "'\($0.label)' \($0.frame)" })"
        return []
    }

    /// Whether the tap at `p` may be made: a fresh picture shows the Island open and its keys where they were read. Not: `islandFault`.
    private func islandAllows(_ p: CGPoint) -> Bool {
        guard islandFault == nil else { return false }
        let taken = Date(), picture = islandPicture()
        var why = IslandPicture.tapFault(at: p, keys: islandKeys, in: picture)
        let age = Date().timeIntervalSince(taken)
        if why == nil, age > Self.islandPictureAge { why = String(format: "the picture is %.2f s old", age) }
        islandFault = why.map { "NOT PROVEN: no tap was made: \($0)" }
        if let picture { islandShots.append((picture, p, islandKeys.map(\.frame), taken, age)) }
        if let islandFault { NSLog("TAPMATRIX %@ (%@)", islandFault, currentCase ?? "-") }
        return islandFault == nil
    }

    /// A tap beside the keys has no counter on the Island: it proves nothing unless the Island is still open right after it.
    private func islandStaysOpen(_ outcome: String) {
        guard onIsland, islandFault == nil, !islandShots.isEmpty, ["noop", "busy", "drawn"].contains(outcome) else { return }
        if islandPicture().flatMap(IslandPicture.shape(in:)) == nil { islandFault = "NOT PROVEN: the Island isn't open right after the tap" }
    }

    /// Notes what XCUITest says of the key `label`, before its tap's picture is taken.
    private func noteIslandHittable(_ label: String) {
        let q = springboard.buttons.matching(NSPredicate(format: "label == %@", label))
        let said = (0..<min(q.count, 4)).map { liveRead(q.element(boundBy: $0)).map { $0.1 ? "yes" : "no" } ?? "unread" }
        islandHittable += "; XCUITest finds '\(label)' hittable: \(said.joined(separator: ", "))"
    }

    /// Saves the pictures of the case's taps and says where; what isn't saved proves nothing.
    private func islandEvidence(_ name: String) -> (fault: String?, words: String) {
        defer { islandFault = nil; islandShots = []; islandHittable = "" }
        var saved: [String] = [], unsaved: String?
        for shot in islandShots {
            let file = (1...).lazy.map { Self.spotName(name, $0) }.first { !FileManager.default.fileExists(atPath: Render.outputDir.appendingPathComponent($0).path) } ?? ""
            do {
                guard let data = IslandPicture.marked(shot.picture, at: shot.at, keys: shot.keys) else { unsaved = "it can't be drawn"; continue }
                try data.write(to: Render.outputDir.appendingPathComponent(file), options: .withoutOverwriting)
                saved.append(String(format: "%.1f,%.1f on a picture %.2f s old %@", shot.at.x, shot.at.y, shot.age, file))
            } catch { unsaved = error.localizedDescription }
        }
        return (islandFault ?? unsaved.map { "NOT PROVEN: a tap's picture wasn't saved: \($0)" }, saved.isEmpty ? "" : " island taps: " + saved.joined(separator: ", ") + islandHittable)
    }

    /// The widget's one snapshot, moved to screen points and trusted only item by item: each must match
    /// a live element (same label, frame within 2 pt), whose hittability it then takes (quick check of
    /// 2779bf51: a snapshot alone can't tell a covered control). Any unmatched item: not trusted (nil).
    private func snapshotLabels(_ scope: XCUIElement, frame: CGRect, count: inout Int) -> [Item]? {
        guard let snap = try? scope.snapshot() else { return nil }
        var raw: [Item] = []
        func walk(_ n: XCUIElementSnapshot) {
            if !n.label.isEmpty, n.elementType == .button || n.elementType == .staticText {
                raw.append(Item(label: n.label, isButton: n.elementType == .button, frame: n.frame))
            }
            n.children.forEach(walk)
        }
        walk(snap)
        count = raw.count
        guard raw.count >= 2 else { NSLog("TAPMATRIX snapshot not trusted: %@", "\(raw.count) items"); return nil }
        // The snapshot is the card's SET of elements (one consistent picture). Its frames can't be mapped
        // to the screen by one offset (probe 4: in a step, its subtrees move differently), so every
        // element's frame and hittability come from its own live element: for each (label, type), the
        // live elements must be exactly as many as the snapshot's, paired in reading order, each on the
        // card. Any mismatch and the snapshot isn't trusted.
        // Grouped by the label's SHAPE where it has digits ("P2" with "P1", "P3", "P4"; "0/11" with "1/10"):
        // that is what the live query matches (rerun 3: "'P2': 1 in the snapshot, 4 live" sent every
        // Beacon read to the slow fallback). Each live element's own label is the one kept.
        let groups = Dictionary(grouping: raw) { ($0.isButton ? "b:" : "t:") + Self.liveKey($0.label) }
        // Only a key is asked whether it takes a tap. A text is not: XCUITest can fail on the question ("shut", run O;
        // "Not yet", rerun G) and then ends the method. Unknown counts as covered, which is judged more strictly.
        var out: [Item] = []
        for (_, items) in groups {
            let isButton = items[0].isButton, label = items[0].label
            // A label with digits is matched digit-insensitively ("26:50" as a time of the same shape): a
            // countdown ticks between the query and the frame read, and an exact-label element that no
            // longer exists fails the whole method (rerun 1: three methods failed and then lingered).
            let q = (isButton ? scope.buttons : scope.staticTexts).matching(Self.livePredicate(label))
            var live: [(label: String, frame: CGRect, hittable: Bool)] = []
            for i in 0..<min(q.count, 12) {
                let el = q.element(boundBy: i)
                guard let snap = try? el.snapshot(), let read = liveRead(el, hittability: isButton) else { continue }   // read without failing the method
                live.append((snap.label, read.0, read.1))
            }
            guard live.count == items.count else {
                NSLog("TAPMATRIX snapshot not trusted: %@", "'\(label)' (by shape): \(items.count) in the snapshot, \(live.count) live")
                return nil
            }
            for l in live {
                guard frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: l.frame.midX, y: l.frame.midY)) else {
                    NSLog("TAPMATRIX snapshot not trusted: %@", "'\(l.label)' live at \(l.frame), outside the card \(frame)")
                    return nil
                }
                out.append(Item(label: l.label, isButton: isButton, frame: l.frame, hittable: l.hittable))
            }
        }
        return out.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    /// The last trusted snapshot read, by the card's picture, and the tap epoch it was read in.
    private var readCache: (picture: String, frame: CGRect, at: Date, epoch: Int, items: [Item])?

    /// Bumped by every tap, Home press and lock (anything that can change what the card draws).
    private(set) var tapEpoch = 0

    /// A cached card read is reused only for the same picture and frame within 15 s, and never across
    /// a tap (pure, self-tested): after a tap the card is always read live.
    static func cacheUsable(cachedEpoch: Int, epoch: Int, samePicture: Bool, sameFrame: Bool, age: TimeInterval) -> Bool {
        cachedEpoch == epoch && samePicture && sameFrame && age < 15
    }

    /// How many of the card's own live elements carry `label` (buttons, or texts), by a fresh
    /// accessibility query of the card's scope: each confirmed by its own snapshot and centred on the
    /// card. Never a cached read, never pixels. -1 when the card's scope isn't the card at `frame`.
    func liveCount(_ label: String, button: Bool, in frame: CGRect) -> Int {
        if scope == nil { return labels(in: frame).filter { $0.label == label && $0.isButton == button }.count }
        // A query's count (~0.3 s): no element attribute is read, so nothing can vanish mid-read, and no
        // snapshot of the whole card (one took >12 s while the Snooze step was up, rerun E).
        guard let scope = scopeFor(frame) else { return -1 }
        // Exact: a step's words and keys never tick, and a MATCHES count blocked 12 s with the Snooze step up
        // (rerun F, "[0-9]+ min"), where exact counts took 0.2 s.
        return Self.count(label, button: button, on: scope)
    }

    private static func count(_ label: String, button: Bool, on card: XCUIElement) -> Int {
        (button ? card.buttons : card.staticTexts).matching(NSPredicate(format: "label == %@", label)).count
    }

    /// Which of `words` the card draws now, by query counts: a step's "Not yet"/"Cancel" and the stage's
    /// own keys must be keys; any other word is a key of the step ("10 min") or its caption, so it counts
    /// drawn once as a key, or (no key of it) once as a text. nil when the card's scope isn't found.
    func liveDrawn(_ words: [String], baseKeys: [String], in frame: CGRect) -> Set<String>? {
        if scope != nil, scopeFor(frame) == nil { return nil }
        return Set(words.filter { w in
            let mustBeKey = Self.stepButtonWords.contains(w) || baseKeys.contains(w)
            return Self.drawnOnce(mustBeKey: mustBeKey, keys: liveCount(w, button: true, in: frame),
                                  texts: { self.liveCount(w, button: false, in: frame) })
        })
    }

    static let stepButtonWords: Set<String> = ["Not yet", "Cancel"]

    /// The card after a command went through (pure, self-tested): each key of `then` exactly once, and no step's cancel.
    static func afterSend(_ counts: [String: Int], then: [String]) -> Bool {
        !then.isEmpty && then.allSatisfy { counts[$0] == 1 } && stepButtonWords.allSatisfy { counts[$0] == 0 }
    }

    /// A working step that took a tap and did nothing (pure, self-tested): as `quiet` says, and as many keys as before.
    /// (What was read isn't asked: the phone reads the brain by itself while a command runs. The detail says how many.)
    static func busyStill(_ quiet: Bool, keysBefore: Int?, keysNow: Int?) -> Bool {
        guard quiet, let keysBefore, let keysNow, keysBefore > 0 else { return false }
        return keysBefore == keysNow
    }

    /// What the card's tree holds now ("[b] " for keys), for a failure's detail: one snapshot, no element read.
    func labelDump(_ frame: CGRect) -> [String] {
        if scope == nil { return labels(in: frame).map { ($0.isButton ? "[b] " : "") + $0.label } }
        guard let scope = scopeFor(frame), let snap = try? scope.snapshot() else { return ["(unread)"] }
        var out: [String] = []
        func walk(_ n: XCUIElementSnapshot) {
            if !n.label.isEmpty, n.elementType == .button || n.elementType == .staticText { out.append((n.elementType == .button ? "[b] " : "") + n.label) }
            n.children.forEach(walk)
        }
        walk(snap)
        return Array(out.prefix(30))
    }

    /// The card's text labels now (one snapshot of its scope; empty when it has none).
    func liveTextLabels(in frame: CGRect) -> [String] {
        guard let scope = scopeFor(frame), let snap = try? scope.snapshot() else { return [] }
        var out: [String] = []
        func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText, !n.label.isEmpty { out.append(n.label) }; n.children.forEach(walk) }
        walk(snap)
        return out
    }

    /// Everything the card says, whatever kind of element says it.
    private func liveLabels(in frame: CGRect) -> [String] {
        guard let scope = scopeFor(frame), let snap = try? scope.snapshot() else { return [] }
        var out: [String] = []
        func walk(_ n: XCUIElementSnapshot) { if !n.label.isEmpty { out.append(n.label) }; n.children.forEach(walk) }
        walk(snap)
        return out
    }

    /// "drawn": each of `all` begins a label of the card, and none of `absent` does. An absent "Disarm, " is a key's name with or without what
    /// follows the comma ("Disarm, Disarm", "Disarm"), never the state "Disarmed".
    static func isDrawn(_ labels: [String], all: [String], absent: [String]) -> Bool {
        func begins(_ w: String) -> Bool { labels.contains { $0.hasPrefix(w) } }
        func isThere(_ w: String) -> Bool { begins(w) || (w.hasSuffix(", ") && labels.contains(String(w.dropLast(2)))) }
        return !all.isEmpty && all.allSatisfy(begins) && !absent.contains(where: isThere)
    }

    /// Why a card's labels aren't what a case waits for, or nil (pure, self-tested): each of `rows` and of `line` is said in exactly one way.
    /// WRONG, the app's fault: with every row there, so the card knew of the door, it says `never`. Without them that line may be the card's plain
    /// "Main open" in place of rows it has no room for: NOT PROVEN, as everything else.
    static func labelFault(_ labels: [String], rows: [String], line: [String], never: String?) -> String? {
        func said(_ pattern: String) -> [String] { Set(labels.filter { $0.range(of: pattern, options: .regularExpression) != nil }).sorted() }
        if let never, case let wrong = said(never), !wrong.isEmpty {
            let known = !rows.isEmpty && rows.allSatisfy { said($0).count == 1 }
            return known ? "WRONG: the card names a door that opened after the Arm: \(wrong)" : "NOT PROVEN: the card says \(wrong), and draws no row of that door"
        }
        for pattern in rows + line where said(pattern).count != 1 { return "NOT PROVEN: \(said(pattern).count) labels match /\(pattern)/: \(said(pattern)); the card says \(Set(labels).sorted())" }
        return nil
    }

    /// The card's scope element for `frame`, re-found by the group's marker when it no longer is the card
    /// there: a page swipe (a re-host) re-indexes SpringBoard's containers, and the old index then names
    /// another element (rerun C: CPW-04-SNOOZE read nothing after CPW-04-ACCEPT's re-host).
    func scopeFor(_ frame: CGRect) -> XCUIElement? {
        func matches(_ el: XCUIElement?) -> Bool {
            guard let el, el.exists else { return false }
            let f = el.frame
            // The whole card, not a part of it at its corner (rerun F: with the Snooze step up, the old index
            // named a container at the card's origin that held only its header, so no step word counted).
            return abs(f.minX - frame.minX) < 3 && abs(f.minY - frame.minY) < 3
                && abs(f.width - frame.width) < 3 && abs(f.height - frame.height) < 3
        }
        if matches(scope) { return scope }
        guard let marker = currentMarker, marker != "placeholder" else { return nil }
        _ = widgetFrame(containing: marker, family: widgetFamily) ?? widgetFrame(containing: marker, prefix: false, family: widgetFamily)   // sets `scope`
        return matches(scope) ? scope : nil
    }

    /// A step word is drawn once (pure, self-tested): as exactly one key, or, for a word that need not be a
    /// key, as no key and exactly one text.
    static func drawnOnce(mustBeKey: Bool, keys: Int, texts: () -> Int) -> Bool {
        if keys == 1 { return true }
        return !mustBeKey && keys == 0 && texts() == 1
    }

    /// After any tap, per-element reads wait until the card's tree holds still (the same labels in two
    /// snapshots 0.3 s apart, up to 3 s): an element read while WidgetKit swaps the entry can vanish
    /// between its query and its frame, and XCUITest then ends the method (rerun A, "[0-9]+ min").
    private var settledEpoch = -1
    func settleTree(_ scope: XCUIElement) {
        guard settledEpoch != tapEpoch else { return }
        // By counts (a query's count reads no element, and never waits on a snapshot of the whole card).
        func labels() -> [Int]? { [scope.buttons.count, scope.staticTexts.count] }
        let until = Date().addingTimeInterval(3)
        var last = labels()
        while Date() < until {
            Thread.sleep(forTimeInterval: 0.3)
            let now = labels()
            if now != nil, now == last { settledEpoch = tapEpoch; return }
            last = now
        }
        NSLog("TAPMATRIX card tree didn't hold still in 3 s")
    }

    /// A no-op's "before" picture, fresh: the headless display holds an old picture until the widget is
    /// re-hosted, and the judged tap itself re-hosts it, so both pictures must be fresh to compare
    /// (rerun H: CPW-ALL-SITE "changed" on a tap that did nothing; coordinator ruling (A), 2026-12-22).
    /// Without a widget scope (the island), as drawn.
    func freshBodyHash(_ card: CGRect) -> String {
        guard scope != nil else { return bodyHash(card) }
        if Self.stillFresh(swiped, epoch: tapEpoch, card: card, seq: swiped == nil ? nil : logSeq()), scopeFor(card) != nil {
            NSLog("TAPMATRIX-SWIPE not again: nothing was tapped, opened or logged since the last one")
            return bodyHash(card)
        }
        rehost(card)
        return bodyHash(card)
    }

    /// The last proven swipe away and back: the tap counter after it, the card's place, and the log's end before it.
    struct Swipe { let epoch: Int, card: CGRect, seq: Int }
    private var swiped: Swipe?
    /// The log's last entry, whatever it is; nil: the stub didn't say.
    private func logSeq() -> Int? { stubGet("/_stub/log?since=\(Int32.max)")?["seq"] as? Int }

    /// The card is as fresh as a new swipe would draw it: no tap, opening or key press and not one log entry since the last (pure, self-tested).
    static func stillFresh(_ last: Swipe?, epoch: Int, card: CGRect, seq: Int?) -> Bool {
        guard let last, let seq else { return false }
        return last.epoch == epoch && last.card == card && last.seq == seq
    }

    /// A page away and back, proven: the card is gone from the screen after the first swipe and back at its
    /// place after the second (review of bf707634). A re-host that can't be proven is the case's fault
    /// (`rehostFault`), and no verdict that needed it passes.
    @discardableResult
    func rehost(_ card: CGRect) -> Bool {
        tapEpoch += 1; swiped = nil
        let seq = logSeq()
        springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.8)
        let marker = currentMarker ?? Self.site
        let left = widgetFrame(containing: marker, prefix: markerPrefix, family: widgetFamily) == nil
        springboard.swipeRight(); Thread.sleep(forTimeInterval: 1.0)
        let back = scopeFor(card) != nil
        if !left || !back {
            rehostFault = !left ? "the swipe didn't leave the card's page" : "the card isn't back at its place after the swipe"
            NSLog("TAPMATRIX re-host fault: %@", rehostFault ?? "")
            if !left { springboard.swipeRight(); Thread.sleep(forTimeInterval: 0.6) }   // never stranded on page 0's left
        }
        if left, back, let seq { swiped = Swipe(epoch: tapEpoch, card: card, seq: seq) }
        return left && back
    }

    /// Why the last re-host couldn't be proven; nil when it was (reset by each judge).
    private var rehostFault: String?
    /// Whether the group's marker starts its text (the ChargePoint card) or is inside it (the other widgets).
    private var markerPrefix = true

    /// What the card draws once SpringBoard has re-hosted it (a page away and back): the headless
    /// Simulator draws a Home Screen widget's new entries only then (2026-12-21, plan.md).
    func rehostedText(_ card: CGRect) -> [ScreenText.Line] {
        rehost(card)
        // Right of the rail, where the keys and the step's caption are drawn (the rail's hero can draw a
        // key's own word, e.g. the Beacon's "Join"). The Beacon's open step has no rail: its title and words begin
        // at the card's left edge (testCpBeaconStale, 2026-12-24: read as "n?" for "Start auto-run?").
        let rail = drawsRail(card) ? card.width * Self.railShare : 0
        let read = ScreenText.stackedWithJoins(ScreenText.read(CGRect(x: card.minX + rail, y: card.minY, width: card.width - rail, height: card.height)))
        lastWrapped = read.joined
        return read.lines
    }

    static let railShare: CGFloat = 0.36

    /// Whether the card draws a rail now; unread: yes (then a step without one isn't seen, and nothing passes by it).
    private func drawsRail(_ card: CGRect) -> Bool {
        let image = XCUIScreen.main.screenshot().image, k = image.scale
        guard let crop = image.cgImage?.cropping(to: CGRect(x: card.minX * k, y: card.minY * k, width: card.width * k, height: card.height * k).integral),
              let p = Self.picture(crop, scale: k, origin: .zero, countdowns: [], working: []) else { return true }
        return Self.railDrawn(p)
    }

    /// A rail has its own ground: at the card's left edge it isn't the ground right of it (pure, self-tested). Both are taken between a
    /// step's words and its keys, left of where any text begins.
    static func railDrawn(_ p: CardPicture) -> Bool {
        func ground(_ x: Int) -> [Int]? {
            let i = (p.height * 2 / 3 * p.width + x) * 4
            return x >= 0 && x < p.width && i + 2 < p.pixels.count ? (0..<3).map { Int(p.pixels[i + $0]) } : nil
        }
        guard let left = ground(Int(7 * p.scale)), let right = ground(Int(CGFloat(p.width) * railShare + 5 * p.scale)) else { return true }
        return zip(left, right).contains { abs($0 - $1) > 6 }
    }

    /// A step is seen when each of its keys is drawn once as a whole key line ("Accept now" inside the
    /// caption never counts) and its other words (the caption) are drawn (pure, self-tested).
    static func stepVisible(all: [String], keys: [String], keyCount: (String) -> Int, drawsAll: ([String]) -> Bool) -> Bool {
        !all.isEmpty && keys.allSatisfy { keyCount($0) == 1 } && drawsAll(all.filter { !keys.contains($0) })
    }

    /// A close is seen when the re-hosted card draws the same lines as at its base and no step word (pure).
    static func closeVisible(base: [String], after: [String], absentDrawn: Bool) -> Bool {
        !base.isEmpty && base == after && !absentDrawn
    }

    /// An OCR read's lines that carry words (two letters or more), digits as "#", sorted: a ticking time
    /// is one line, an icon's stray glyph is none.
    static func seenLines(_ lines: [ScreenText.Line]) -> [String] {
        lines.map(\.text).filter { $0.filter(\.isLetter).count >= 2 }
            .map { ScreenText.normalized($0).replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression) }.sorted()
    }

    /// The re-hosted card's lines at the base of a close case (nil: not read, and no close passes).
    private var closeBaseSeen: [String]?

    /// A live element's screen frame and hittability, read so that an element that vanishes or has no
    /// valid point never fails the method: XCUITest turns either into a test failure that ends the
    /// method, and its diagnostics then outlast the watchdog (rerun 3: testCpWidget02 "Failed to determine
    /// hittability of '6:13 PM'", testCpWidget03 "No matches found for 'Not yet'"). A failure inside is
    /// expected (non-strict) and means "not there": nil, so the read that needed it is untrusted.
    /// The guard keeps the failure off the record but can't keep the method going (run O: it ended on "shut"),
    /// so what can be told beforehand is never asked: the element exists, has a size, and is centred on the screen.
    func liveRead(_ el: XCUIElement, hittability: Bool = true) -> (CGRect, Bool)? {
        Self.liveRead(el, hittability: hittability, screen: springboard.frame)
    }

    static func liveRead(_ el: XCUIElement, hittability: Bool = true, screen: CGRect) -> (CGRect, Bool)? {
        guard (try? el.snapshot()) != nil else { return nil }   // throws, never fails the method
        final class Flag: @unchecked Sendable { var raised = false }
        let failed = Flag()
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        options.issueMatcher = { _ in failed.raised = true; return true }
        let read: (CGRect, Bool)? = XCTExpectFailure("a live element may vanish or redraw mid-read", options: options) {
            let f = el.frame
            // No valid point (empty, or off the screen): not hittable, without asking (that fails).
            guard hittability, hasHitPoint(f, screen: screen) else { return (f, false) }
            return (f, el.isHittable)
        }
        if failed.raised { NSLog("TAPMATRIX a live element vanished (or had no hit point) mid-read"); return nil }
        return read
    }

    /// Whether a frame has a point XCUITest can hit: non-empty, its centre on the screen (pure, self-tested).
    static func hasHitPoint(_ f: CGRect, screen: CGRect) -> Bool {
        noHitPoint(f, screen: screen) == nil
    }

    /// Why a key can't be tapped where it is (pure, self-tested): nil when its centre can be.
    static func noHitPoint(_ f: CGRect, screen: CGRect) -> String? {
        guard f.width > 0.5, f.height > 0.5 else { return "it has no size" }
        guard screen.contains(CGPoint(x: f.midX, y: f.midY)) else { return "it is off screen" }
        return nil
    }

    /// The home indicator's strip: a tap there may go to the system, so "nothing was sent" would prove nothing.
    static let homeStrip: CGFloat = 34

    /// Why an app's key can't be tapped where it is (pure, self-tested), also at the page's end or after the last scroll.
    static func appKeyFault(_ f: CGRect, screen: CGRect) -> String? {
        noHitPoint(f, screen: screen) ?? (f.midY >= screen.maxY - homeStrip ? "it is in the home indicator's strip" : nil)
    }

    /// One match of an app key's label. `inside`: the texts drawn inside it (its own title).
    struct AppMatch: Equatable {
        let kind: String, label: String, frame: CGRect, isText: Bool
        var inside: [AppMatch] = []
        var described: String { "\(kind) '\(label)' at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))" }
    }

    /// Which match is the key (pure, self-tested): the only one, or the only one that isn't a text when every
    /// other is a text that is its child in the tree and lies fully inside it (a row's own title). Anything else
    /// is ambiguous (nil), never "the first". A title whose own key was `refused` is never tapped in its place.
    static func appKey(_ hits: [AppMatch], refused: [AppMatch] = []) -> Int? {
        if hits.contains(where: { hit in hit.isText && refused.contains { !$0.isText && $0.inside.contains(hit) } }) { return nil }
        if hits.count == 1 { return 0 }
        let keys = hits.indices.filter { !hits[$0].isText }
        guard keys.count == 1, let key = keys.first else { return nil }
        return hits.indices.allSatisfy { $0 == key || (hits[$0].isText && hits[key].inside.contains(hits[$0]) && hits[key].frame.contains(hits[$0].frame)) } ? key : nil
    }

    private static func appMatch(_ s: XCUIElementSnapshot) -> AppMatch {
        func kind(_ t: XCUIElement.ElementType) -> String {
            [.button: "Button", .staticText: "Text", .link: "Link", .cell: "Cell", .switch: "Switch", .textField: "Field", .image: "Image"][t] ?? "Element(\(t.rawValue))"
        }
        func one(_ n: XCUIElementSnapshot) -> AppMatch { AppMatch(kind: kind(n.elementType), label: n.label, frame: n.frame, isText: n.elementType == .staticText) }
        var texts: [AppMatch] = []
        func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText { texts.append(one(n)) }; n.children.forEach(walk) }
        s.children.forEach(walk)
        var out = one(s); out.inside = texts
        return out
    }

    /// Taps the app's one key among `query`'s matches. A match off screen or without a size is never asked and never
    /// tapped (run O: "ChargePoint, 1 plugs free", scrolled off to x 1504, ended the method); none left: the step
    /// fails with why, and the run goes on. A key below or above what the page shows is scrolled to first, as a person does.
    /// `at`: the point of it to tap, else its middle. `then`: what is done with the match, a row's title, instead of tapping it.
    private func tapAppKey(_ query: XCUIElementQuery, name: String, at: CGVector? = nil, then: ((AppMatch) -> Bool)? = nil, scrolls: Int = 6, sought: AppMatch? = nil, only: ((CGRect) -> Bool)? = nil) -> Bool {
        var found: [(el: XCUIElement, match: AppMatch)] = [], refused: [String] = [], refusedKeys: [AppMatch] = []
        for i in 0..<min(query.count, 12) {
            let el = query.element(boundBy: i)
            guard let snap = try? el.snapshot() else { continue }
            if let only, !only(snap.frame) { continue }
            let match = Self.appMatch(snap)
            if let why = Self.appKeyFault(snap.frame, screen: springboard.frame) { refused.append("\(match.described): \(why)"); refusedKeys.append(match); continue }
            guard liveRead(el)?.1 == true else { refused.append("\(match.described): covered"); refusedKeys.append(match); continue }
            found.append((el, match))
        }
        if !refused.isEmpty { NSLog("TAPMATRIX %@ not tappable: %@", name, refused.joined(separator: "; ")) }
        // `sought`: the key being scrolled to, as last seen. Only that key goes on: not another one the page brings in.
        let seen = sought.map { was in (found.map(\.match) + refusedKeys).filter { Self.sameKey($0, was) } }
        if let seen, seen.count != 1 { lastAmbiguity = "LOST: \(name) was \(sought?.described ?? ""), \(seen.count) such keys after the scroll"; return false }
        let candidates = seen ?? Self.toScroll(found: found.map(\.match), refused: refusedKeys)
        // It stops moving at the page's end: then it is judged where it is, by the same rules.
        if scrolls > 0, let (key, drag) = Self.scrollTo(candidates, screen: springboard.frame, scrolling: sought != nil),
           sought.map({ abs($0.frame.midY - key.frame.midY) > 5 }) ?? true {
            let middle = hearth.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: drag)), withVelocity: .slow, thenHoldForDuration: 0.2)
            Thread.sleep(forTimeInterval: 0.6)
            return tapAppKey(query, name: name, at: at, then: then, scrolls: scrolls - 1, sought: key, only: only)
        }
        guard !found.isEmpty else { lastAmbiguity = "NOT TAPPABLE: \(name): \(refused)"; return false }
        guard let key = Self.appKey(found.map(\.match), refused: refusedKeys) else {
            lastAmbiguity = "AMBIGUOUS: \(found.count) hittable \(name) in the top layer: \(found.map(\.match.described)); not tappable: \(refused)"; return false
        }
        if let sought, !Self.sameKey(found[key].match, sought) { lastAmbiguity = "ANOTHER KEY: \(name) was \(sought.described), now \(found[key].match.described)"; return false }
        if let then { return then(found[key].match) }
        return tapStill(found[key].el, name: name, was: found[key].match, at: at)
    }

    /// What a setting's switch drew, each time a case read it: before its tap, after it, and once its page was left and opened again.
    private var switchDrawn: [Bool] = []
    /// How long after its tap each switch was first read as moved, or that it wasn't, for the result.
    private var switchTook: [String] = []

    /// A row's title, not its page's of the same words ("Leave-by" is both): that one is drawn much bigger. Pure, self-tested.
    static func isRowTitle(_ frame: CGRect) -> Bool { frame.height > 0 && frame.height < 30 }

    /// A setting's row by its title, scrolled to if need be. A row that is one button may have no title of its own.
    private func settingRow(_ label: String, then: @escaping (AppMatch) -> Bool) -> Bool {
        let titles = hearth.staticTexts.matching(NSPredicate(format: "label == %@", label))
        if titles.firstMatch.waitForExistence(timeout: 6) { return tapAppKey(titles, name: "'\(label)'", then: then, only: Self.isRowTitle) }
        return tapAppKey(hearth.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", ")), name: "'\(label)'", then: then)
    }

    /// The one switch beside a setting's title, of all these frames; nil: none, or more than one. Full size is 46 x 28 pt. iOS draws a sheet of part height
    /// a little smaller, about 96 % (44.2 x 26.9, practice of 12-23): both sides by the same factor. 0.9 only bounds the shape. `switchIn` wants 26 pt and
    /// more, so below roughly 94 % a switch found here is still NOT READ, the safe side. Pure, self-tested.
    static func switchBeside(_ frames: [CGRect], title: CGRect) -> CGRect? {
        let own = frames.filter { f in
            let wide = f.width / 46, high = f.height / 28
            let full = abs(f.width - 46) < 1 && abs(f.height - 28) < 1, smaller = (0.9...1).contains(wide) && (0.9...1).contains(high) && abs(wide - high) <= 0.01
            return isBeside(f, title: title) && (full || smaller)
        }
        return own.count == 1 ? own[0] : nil
    }

    /// The switch as drawn at the right end of the row level with `title`; its state joins `switchDrawn`.
    private func readSetting(_ title: AppMatch, name: String) -> (at: CGPoint, on: Bool)? {
        Thread.sleep(forTimeInterval: 1)   // at rest: it slides for 0.2 s
        // Where the app says it is (a sheet of part height is inset); else 16 pt outside the card and 16 inside it, then a 46 pt switch
        // (HearthMetrics). The column is 6 pt right of its middle.
        let said = [hearth.switches, hearth.buttons].flatMap { q in (0..<min(q.count, 60)).compactMap { try? q.element(boundBy: $0).snapshot().frame } }
        let x = Self.switchBeside(said, title: title.frame)?.midX ?? springboard.frame.maxX - 16 - 16 - 23, top = title.frame.midY - 44
        guard let found = drawnSwitch(x: x, top: top, name: name) else { return nil }
        switchDrawn.append(found.on)
        return found
    }
    /// The switch drawn in the 88 pt below `top`, its middle at `x`. `dimmed`: behind the app's own question.
    private func drawnSwitch(x: CGFloat, top: CGFloat, name: String, dimmed: Bool = false) -> (at: CGPoint, on: Bool)? {
        let image = XCUIScreen.main.screenshot().image, scale = image.scale
        let px = CGRect(x: (x + 6) * scale, y: top * scale, width: 1, height: 88 * scale).integral
        guard let crop = image.cgImage?.cropping(to: px), let strip = Self.picture(crop, scale: scale, origin: .zero, countdowns: [], working: []) else {
            lastAmbiguity = "SWITCH NOT READ: \(name): no picture"; return nil
        }
        let column = (0..<strip.height).map { y in strip.pixels[(y * strip.width * 4)..<(y * strip.width * 4 + 3)].max() ?? 0 }
        if dimmed { NSLog("TAPMATRIX %@: brightness %d to %d at x %.0f", name, column.min() ?? 0, column.max() ?? 0, x) }
        guard let found = Self.switchIn(column, scale: scale, dimmed: dimmed) else { lastAmbiguity = "SWITCH NOT READ: \(name): none drawn at x \(Int(x)), y \(Int(top)) to \(Int(top + 88))"; return nil }
        return (CGPoint(x: x, y: top + found.middle), found.on)
    }

    /// `movesIn`: how long the brain, or an answered permission, may take to move it; 0: at once. `answer`: the calendar's ask comes up and gets this.
    private func tapSetting(_ title: AppMatch, on part: String, name: String, movesIn: Double, answer: String?, notifies: String?, asks: [String]?, to: String?) -> Bool {
        let earlier = switchDrawn
        guard let before = readSetting(title, name: name) else { return false }
        let point = part == "switch" ? before.at : CGPoint(x: title.frame.midX, y: title.frame.midY)
        NSLog("TAPMATRIX %@ tapped on its %@ at %.0f,%.0f; its switch, drawn %@, is at %.0f,%.0f", name, part, point.x, point.y, before.on ? "On" : "Off", before.at.x, before.at.y)
        var began = Date()   // before the tap: XCUITest comes back from it only once the app is idle again
        coordinate(point).tap()
        if let answer { guard answerPermission(Self.calendarAsk, "the calendar", answer) else { return false }; began = Date() }
        if let notifies { guard answerNotifications(notifies) else { return false }; began = Date() }
        if let asks { guard answerQuestion(asks, switch: before, name: name) else { return false }; began = Date() }
        let tapped = Date(), kept = switchDrawn
        while true {   // the last look is what counts: a switch that never moves is said by `keptFault`
            switchDrawn = kept
            let now = readSetting(title, name: name)
            if let now, now.on != before.on || Date().timeIntervalSince(tapped) >= movesIn {
                let took = String(format: "%.1f s after %@", Date().timeIntervalSince(began), answer == nil && asks == nil && notifies == nil ? "its tap" : "the answer")
                NSLog("TAPMATRIX %@ drawn %@ %@", name, now.on ? "On" : "Off", took)
                switchTook.append(now.on == before.on ? "\(name) unmoved \(took)" : "\(name) moved \(took)")
                guard let to else { return true }
                switchDrawn = earlier   // one of several settings of a case: judged here, on its own
                if let fault = Self.movedFault(from: before.on, now: now.on, to: to) { lastAmbiguity = "\(fault): \(name)"; return false }
                return true
            }
            if now == nil, Date().timeIntervalSince(tapped) >= movesIn { return false }
            lastAmbiguity = nil   // drawn as busy meanwhile
        }
    }

    /// Hearth's own ask for the calendar, and nothing else, answered as the case says; no such ask fails the step.
    static let calendarAsk = NSPredicate(format: "label CONTAINS 'Hearth' AND label CONTAINS[c] 'calendar'")
    static let notificationsAsk = NSPredicate(format: "label CONTAINS 'Hearth' AND label CONTAINS[c] 'notifications'")
    private func answerPermission(_ which: NSPredicate, _ what: String, _ answer: String) -> Bool {
        let ask = springboard.alerts.matching(which).firstMatch
        guard ask.waitForExistence(timeout: 8) else { lastAmbiguity = "NOT ASKED: no ask for \(what) came up"; return false }
        let key = ask.buttons[answer]
        guard key.exists else { lastAmbiguity = "the ask for \(what) has no '\(answer)': \(ask.buttons.allElementsBoundByIndex.map(\.label))"; return false }
        key.tap()
        return ask.waitForNonExistence(timeout: 5)
    }

    /// iOS asks about notifications once in an install's life. `answer` "none": it was refused before, so nothing may come up again.
    private func answerNotifications(_ answer: String) -> Bool {
        guard answer == "none" else {
            if answerPermission(Self.notificationsAsk, "notifications", answer) { return true }
            if lastAmbiguity?.hasPrefix("NOT ASKED") == true { lastAmbiguity! += ": not run if this Simulator was asked before, else the app never asks" }
            return false
        }
        guard springboard.alerts.matching(Self.notificationsAsk).firstMatch.waitForExistence(timeout: 3) else { return true }
        lastAmbiguity = "ASKED AGAIN: notifications were refused, and the ask came up once more"
        return false
    }

    /// The app's own question over a switch just tapped, `asks` its title and the key to answer with. While it is up the switch is where it was.
    private func answerQuestion(_ asks: [String], switch was: (at: CGPoint, on: Bool), name: String) -> Bool {
        guard asks.count == 2 else { lastAmbiguity = "no question named"; return false }
        let ask = hearth.alerts.matching(NSPredicate(format: "label == %@", asks[0])).firstMatch
        guard ask.waitForExistence(timeout: 5) else { lastAmbiguity = "NOT ASKED: '\(asks[0])' didn't come up"; return false }
        Thread.sleep(forTimeInterval: 1)
        Render.shot("tapmatrix__question", group: "tap-matrix", reached: asks[0], shows: "\(name) at \(Int(was.at.x)),\(Int(was.at.y)) behind it", source: "Hearth")
        guard let behind = drawnSwitch(x: was.at.x, top: was.at.y - 44, name: "\(name) behind the question", dimmed: true) else { return false }
        guard behind.on == was.on else { lastAmbiguity = "NOT KEPT: \(name) moved before the question was answered"; return false }
        let key = ask.buttons[asks[1]]
        guard key.exists, tapStill(key, name: "'\(asks[1])'") else { lastAmbiguity = lastAmbiguity ?? "the question has no '\(asks[1])'"; return false }
        return ask.waitForNonExistence(timeout: 5)
    }

    /// One of several settings a case taps: it was the other way, and now is as meant. Pure, self-tested.
    static func movedFault(from: Bool, now: Bool, to: String) -> String? {
        guard ["On", "Off"].contains(to) else { return "NOT KEPT: no such state '\(to)'" }
        let want = to == "On"
        return from != want && now == want ? nil : "NOT KEPT: it was \(from ? "On" : "Off") and showed \(now ? "On" : "Off") after its tap, meant to go \(to)"
    }

    /// A HearthSwitch (28 pt high, dark appearance) in a column of brightnesses 6 pt right of its middle: its middle in points from the
    /// column's top, and whether it is on (a light track, the dark thumb in it) or off (a dark grey track alone). nil: none, or not sure.
    /// `dimmed` (behind a question): only one that is on can be told, by the same shape. Pure, self-tested.
    static func switchIn(_ column: [UInt8], scale: CGFloat, dimmed: Bool = false) -> (middle: CGFloat, on: Bool)? {
        let light = column.indices.filter { column[$0] > (dimmed ? 110 : 200) }, grey = dimmed ? [] : column.indices.filter { (50...75).contains(column[$0]) }
        let on = !light.isEmpty, drawn = on ? light : grey
        guard let first = drawn.first, let last = drawn.last else { return nil }
        let height = CGFloat(last - first + 1) / scale, filled = CGFloat(drawn.count) / scale
        guard (26...29).contains(height), on ? (5...13).contains(filled) : filled > height - 1 else { return nil }
        return (CGFloat(first + last + 1) / 2 / scale, on)
    }

    /// What is wrong with a setting read before its tap, after it, and on the page opened again; nil: what it showed is what was saved.
    /// `want` "changed": the tap also has to move it; "same": it needn't; "still": it mustn't (a switch that is off limits, or a question answered with Cancel); "off": it stays off (a permission refused). Pure, self-tested.
    static func keptFault(_ drawn: [Bool], want: String) -> String? {
        let said = drawn.map { $0 ? "On" : "Off" }
        guard drawn.count == 3, ["changed", "same", "still", "off"].contains(want) else { return "NOT KEPT: read \(drawn.count) times (\(said)), not 3" }
        if want == "changed", drawn[0] == drawn[1] { return "NOT KEPT: the tap didn't move it (\(said[0]))" }
        if want == "still", drawn[0] != drawn[1] { return "NOT KEPT: the tap moved a switch that has to stay (\(said))" }
        if want == "off", drawn[1] || drawn[2] { return "NOT KEPT: On without its permission (\(said))" }
        return drawn[1] == drawn[2] ? nil : "NOT KEPT: it was \(said[0]), showed \(said[1]) after the tap, and shows \(said[2]) on the page opened again"
    }

    /// What is wrong with what was saved in the brain; `want`: the one change, exactly, sent once; nil: none may be sent. Pure, self-tested.
    static func savesFault(_ log: StubLog, want: [String: Any]?) -> String? {
        guard log.readable else { return "NOT SAVED: the stub's log couldn't be read" }
        let sent = log.settingBodies
        guard sent.count == log.settingsSent, sent.count == (want == nil ? 0 : 1) else { return "NOT SAVED: \(log.settingsSent) saves, \(want == nil ? 0 : 1) meant: \(sent)" }
        guard let want else { return nil }
        return NSDictionary(dictionary: sent[0]).isEqual(to: want) ? nil : "NOT SAVED: sent \(sent[0]), meant \(want)"
    }

    /// A case that taps a setting's switch, or says what it keeps, saves in the brain exactly what it declares; most declare nothing. Pure, self-tested.
    static func settingFault(_ log: StubLog, expect: [String: Any], switched: Bool) -> String? {
        expect["kept"] != nil || switched ? savesFault(log, want: expect["setting"] as? [String: Any]) : nil
    }

    /// The one switch or menu of the row whose title is `title`.
    private func tapBeside(_ title: AppMatch, name: String) -> Bool {
        var keys: [(el: XCUIElement, match: AppMatch)] = []
        for query in [hearth.buttons, hearth.switches] {
            for i in 0..<min(query.count, 60) {
                let el = query.element(boundBy: i)
                guard let snap = try? el.snapshot(), Self.isBeside(snap.frame, title: title.frame), liveRead(el)?.1 == true else { continue }
                keys.append((el, Self.appMatch(snap)))
            }
        }
        guard keys.count == 1 else { lastAmbiguity = "\(keys.count) controls beside \(name) at \(title.frame): \(keys.map(\.match.described))"; return false }
        return tapStill(keys[0].el, name: "the control beside \(name)", was: keys[0].match)
    }

    /// Whether `key` is in the row of `title` (pure, self-tested): to its right, and its middle at most 30 pt above or below the
    /// title's. A row is at least 56 pt high; a subtitle of up to three lines puts the title under 30 pt from the row's middle.
    static func isBeside(_ key: CGRect, title: CGRect) -> Bool {
        key.width > 0 && key.minX >= title.maxX - 1 && abs(key.midY - title.midY) <= 30
    }

    /// The keys a scroll may be for (pure, self-tested): the refused ones, when nothing else can be tapped. A refused
    /// row's own title, still on the screen, is part of that row and stops no scroll.
    static func toScroll(found: [AppMatch], refused: [AppMatch]) -> [AppMatch] {
        found.allSatisfy { hit in hit.isText && refused.contains { !$0.isText && $0.inside.contains(hit) } } ? refused : []
    }

    /// The one key that is only scrolled out of view, and how far to drag the page toward it (pure, self-tested).
    /// nil: another key, a key off to the side, or one that is on the screen above the home indicator (covered): never scrolled for. Once
    /// `scrolling`, on until its centre is in the middle three fifths, clear of the page's own bars and the home indicator.
    static func scrollTo(_ hits: [AppMatch], screen: CGRect, scrolling: Bool) -> (key: AppMatch, drag: CGFloat)? {
        let keys = hits.filter { !$0.isText }
        guard keys.count == 1, let key = keys.first, case let f = key.frame, f.width > 0.5, f.height > 0.5,
              f.midX >= screen.minX, f.midX < screen.maxX else { return nil }
        let clear = scrolling ? screen.insetBy(dx: 0, dy: screen.height * 0.2) : screen.divided(atDistance: homeStrip, from: .maxYEdge).remainder
        guard f.midY < clear.minY || f.midY >= clear.maxY else { return nil }
        let most = screen.height * 0.35   // from the middle: the drag stays on the page
        return (key, min(most, max(-most, screen.midY - f.midY)))
    }

    /// Home's "Your widgets" row scrolls sideways. The one tile of that name in it (pure, self-tested): below the row's
    /// heading and above the next section, so never the heading's own "Add" or the Connections row "ChargePoint".
    static func stripTile(_ hits: [AppMatch], heading: CGRect, next: CGRect) -> AppMatch? {
        let tiles = hits.filter { !$0.isText && $0.frame.minY >= heading.maxY - 1 && $0.frame.maxY <= next.minY + 1 }
        return tiles.count == 1 ? tiles.first : nil
    }

    /// How long the stub takes over a service in its `late` modes (stub_server.py SERVICE_LATE_S).
    static let serviceLate: TimeInterval = 5

    /// Whether Home Assistant's states were read once the late answer to `service` was out (pure, self-tested).
    static func readAfter(_ service: String, entries: [[String: Any]]) -> Bool {
        let path = "/api/services/" + service.replacingOccurrences(of: ".", with: "/")
        guard let sent = entries.first(where: { $0["path"] as? String == path })?["t"] as? Double else { return false }
        return entries.contains { ($0["path"] as? String)?.hasPrefix("/api/states") == true && ($0["t"] as? Double ?? 0) >= sent + serviceLate }
    }

    /// How far to drag the row so the tile is wholly on the screen (pure, self-tested); nil: it is.
    static func stripDrag(_ tile: CGRect, screen: CGRect) -> CGFloat? {
        guard tile.minX < screen.minX || tile.maxX > screen.maxX else { return nil }
        let most = screen.width * 0.6
        return min(most, max(-most, screen.midX - tile.midX))
    }

    /// Taps one tile of the row, dragged sideways to it as a finger would. It fails, untapped, when the tile isn't there,
    /// isn't the only one, or can't be brought wholly onto the screen.
    private func tapStripTile(_ label: String) -> Bool {
        let name = "the tile '\(label)'"
        let query = hearth.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ", "))
        func text(_ words: String) -> CGRect? { hearth.staticTexts.matching(NSPredicate(format: "label ==[c] %@", words)).firstMatch.exists
            ? hearth.staticTexts.matching(NSPredicate(format: "label ==[c] %@", words)).firstMatch.frame : nil }
        func tile() -> (el: XCUIElement, match: AppMatch)? {
            guard let heading = text("Your widgets"), let next = text("Connections") else { return nil }
            let found = (0..<min(query.count, 12)).compactMap { i -> (el: XCUIElement, match: AppMatch)? in
                let el = query.element(boundBy: i)
                return (try? el.snapshot()).map { (el, Self.appMatch($0)) }
            }
            guard let one = Self.stripTile(found.map(\.match), heading: heading, next: next) else { return nil }
            return found.first { $0.match == one }
        }
        let until = Date().addingTimeInterval(10)   // ChargePoint's tile waits for Hearth Brain's answer
        var last = tile()
        while last == nil, Date() < until { Thread.sleep(forTimeInterval: 0.5); last = tile() }
        for _ in 0..<12 {
            guard let at = last else { lastAmbiguity = "NOT IN THE ROW: \(name), once, between 'Your widgets' and 'Connections'"; return false }
            guard let drag = Self.stripDrag(at.match.frame, screen: springboard.frame) else {
                // At rest first (two equal reads), then tapped only as the tile just read: a query's element is looked up
                // again at the tap, and the heading's own "Add" opens the same page.
                Thread.sleep(forTimeInterval: 0.3)
                if let again = tile(), !Self.samePlace(again.match, at.match) { last = again; continue }
                return tapStill(at.el, name: name, was: at.match)
            }
            let middle = coordinate(CGPoint(x: springboard.frame.midX - drag / 2, y: at.match.frame.midY))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: drag, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
            Thread.sleep(forTimeInterval: 0.6)
            last = tile()
            if let now = last, Self.stripDrag(now.match.frame, screen: springboard.frame) != nil, abs(now.match.frame.midX - at.match.frame.midX) < 5 {
                lastAmbiguity = "NOT REACHED: \(now.match.described) doesn't come onto the screen"; return false
            }
        }
        lastAmbiguity = "NOT REACHED: \(name) after 12 drags"
        return false
    }

    /// The same key before and after a scroll (pure, self-tested): only its height on the page may change.
    static func sameKey(_ a: AppMatch, _ b: AppMatch) -> Bool {
        a.label == b.label && a.kind == b.kind && abs(a.frame.minX - b.frame.minX) < 2
            && abs(a.frame.width - b.frame.width) < 2 && abs(a.frame.height - b.frame.height) < 2
    }

    /// Taps an element once two reads in a row agree on its label and place (up to 3 s: a banner slides in).
    /// `was`: what it must still be. It fails, untapped, when it moved, changed or has no point to tap.
    private func tapStill(_ el: XCUIElement, name: String, was: AppMatch? = nil, at: CGVector? = nil) -> Bool {
        let until = Date().addingTimeInterval(3)
        var last = was
        repeat {
            guard let snap = try? el.snapshot() else { lastAmbiguity = "GONE: \(name) before the tap"; return false }
            let now = Self.appMatch(snap)
            if let last, Self.samePlace(last, now) {
                if let why = Self.appKeyFault(now.frame, screen: springboard.frame) { lastAmbiguity = "NOT TAPPABLE: \(now.described): \(why)"; return false }
                guard let at else { el.tap(); return true }
                NSLog("TAPMATRIX %@ tapped at %.0f,%.0f of %@", name, now.frame.minX + now.frame.width * at.dx, now.frame.minY + now.frame.height * at.dy, now.described)
                el.coordinate(withNormalizedOffset: at).tap(); return true
            }
            if let was { lastAmbiguity = "MOVED: \(name) was \(was.described), now \(now.described)"; return false }
            last = now
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < until
        lastAmbiguity = "MOVED: \(name) didn't hold still in 3 s"
        return false
    }

    static func samePlace(_ a: AppMatch, _ b: AppMatch) -> Bool {
        a.label == b.label && abs(a.frame.midX - b.frame.midX) < 2 && abs(a.frame.midY - b.frame.midY) < 2
    }

    // MARK: - A text's tap: the whole card's picture

    /// A running countdown ("27:45", "1:02:03"): the one thing of a card that changes by itself.
    static func isCountdown(_ label: String) -> Bool {
        label.range(of: "^[0-9]{1,2}(:[0-9]{2}){1,2}$", options: .regularExpression) != nil
    }

    /// The whole card as drawn, with its running countdowns' own frames (in the card's points).
    struct CardPicture {
        let width: Int, height: Int, scale: CGFloat
        let pixels: [UInt8]   // RGBA, width x 4 bytes a row
        let countdowns: [CGRect]
        /// A working case only: what moves by itself, by its place in the app's own layout.
        var working: [Part] = []
        var image: CGImage?
    }

    /// A part of a working card that moves by itself: "ring" (beside the tapped word) or "line" (the lock's waiting line).
    struct Part: Equatable { let name: String; let at: CGRect }

    /// What moves in a working case (cases.py `working`): whether a ring is drawn before the tapped word, and the words
    /// the waiting line may say, each its spoken label (from 10 s the drawn line ends in a ticking time).
    struct Moving {
        let ring: Bool, line: [String]
        init(ring: Bool, line: [String]) { self.ring = ring; self.line = line }
        init(_ json: [String: Any]) { self.init(ring: json["ring"] as? Bool == true, line: json["line"] as? [String] ?? []) }
    }

    /// The app hides its rings from every query, so a ring is found by its place: BeaconPanelKey, AlarmBeaconView and
    /// AlarmCompactDoorRow draw it `ringGap` before the word, at most `ringSize` wide, on the word's middle line
    /// (test_cases.sh reads both numbers from the app's source). One point more on its outer sides for rounding.
    static let ringGap: CGFloat = 5, ringSize: CGFloat = 13
    static func ringPlace(before word: CGRect) -> CGRect {
        CGRect(x: word.minX - ringGap - ringSize - 1, y: word.midY - ringSize / 2 - 1, width: ringSize + 2, height: ringSize + 2)
    }

    /// Whether something is drawn at `r` (pure, self-tested): not every pixel there is its corner's color.
    static func drawsAnything(_ p: CardPicture, at r: CGRect) -> Bool {
        let xs = Int(r.minX * p.scale) ..< Int(r.maxX * p.scale), ys = Int(r.minY * p.scale) ..< Int(r.maxY * p.scale)
        guard let x0 = xs.first, let y0 = ys.first, x0 >= 0, y0 >= 0, xs.upperBound <= p.width, ys.upperBound <= p.height else { return false }
        let ground = (y0 * p.width + x0) * 4
        return ys.contains { y in xs.contains { x in (0..<4).contains { abs(Int(p.pixels[(y * p.width + x) * 4 + $0]) - Int(p.pixels[ground + $0])) > 48 } } }
    }

    /// Where a working card's moving parts are, from its texts (pure, self-tested). nil and why: the tapped word, or the
    /// waiting line, isn't drawn exactly once. One element exposed twice at one place is one.
    static func movingParts(texts: [Part], word: String, moving: Moving) -> (parts: [Part]?, fault: String?) {
        func only(_ labels: [String]) -> [Part] {
            texts.filter { labels.contains($0.name) }.reduce(into: []) { out, t in
                if !out.contains(where: { $0.name == t.name && abs($0.at.midX - t.at.midX) < 1 && abs($0.at.midY - t.at.midY) < 1 }) { out.append(t) }
            }
        }
        let words = only([word]), lines = only(moving.line)
        guard words.count == 1 else { return (nil, "'\(word)' is drawn \(words.count) times") }
        guard moving.line.isEmpty || lines.count == 1 else { return (nil, "\(lines.count) lines say one of \(moving.line)") }
        return ((moving.ring ? [Part(name: "ring", at: ringPlace(before: words[0].at))] : []) + lines.map { Part(name: "line", at: $0.at) }, nil)
    }

    /// Why two pictures of a card differ (pure, self-tested); nil: the same. A missing picture differs. The same
    /// countdown in both, and only one, is left out: its own frame before and after, nothing around it. Every other
    /// pixel is compared (to 1/16 of a level, as regionHash).
    static func pictureDiffers(before: CardPicture?, after: CardPicture?) -> String? {
        guard let a = before, let b = after, a.width > 0, a.height > 0,
              a.pixels.count == a.width * a.height * 4, b.pixels.count == b.width * b.height * 4 else { return "no picture to compare" }
        guard a.width == b.width, a.height == b.height, a.scale == b.scale else { return "another size" }
        guard a.countdowns.count == b.countdowns.count else { return "\(a.countdowns.count) countdowns before, \(b.countdowns.count) after" }
        guard a.countdowns.count <= 1 else { return "\(a.countdowns.count) countdowns: at most one is left out" }
        guard a.working.map(\.name) == b.working.map(\.name) else { return "moving parts \(a.working.map(\.name)) before, \(b.working.map(\.name)) after" }
        guard [[], ["ring"], ["line"], ["ring", "line"]].contains(a.working.map(\.name)) else { return "moving parts \(a.working.map(\.name)): at most one ring and one line are left out" }
        var out = CGRect.null, working: [CGRect] = []
        for (x, y) in zip(a.working, b.working) {
            // The line gets its time at 10 s: set right (the alarm's rail) it grows to the left, set left to the right.
            let kept = abs(x.at.minX - y.at.minX) < 2 || (x.name == "line" && abs(x.at.maxX - y.at.maxX) < 2)
            guard kept, abs(x.at.midY - y.at.midY) < 2 else { return "the \(x.name) moved" }
            guard x.name != "ring" || (drawsAnything(a, at: x.at) && drawsAnything(b, at: y.at)) else { return "no ring is drawn before the word" }
            working.append(x.at.union(y.at))
        }
        if let x = a.countdowns.first, let y = b.countdowns.first {
            guard abs(x.midX - y.midX) < 6, abs(x.midY - y.midY) < 6 else { return "the countdown moved" }
            out = x.union(y)
        }
        for y in 0..<a.height {
            let row = y * a.width * 4 ..< (y + 1) * a.width * 4
            if a.pixels[row] == b.pixels[row] { continue }
            for x in 0..<a.width {
                let i = (y * a.width + x) * 4
                if (0..<4).allSatisfy({ a.pixels[i + $0] / 16 == b.pixels[i + $0] / 16 }) { continue }
                let p = CGPoint(x: (CGFloat(x) + 0.5) / a.scale, y: (CGFloat(y) + 0.5) / a.scale)
                if !out.contains(p), !working.contains(where: { $0.contains(p) }) { return "changed at \(Int(p.x)),\(Int(p.y))" }
            }
        }
        return nil
    }

    /// The areas `pictureDiffers` leaves out of a picture, from the card's corner (pure, self-tested).
    static func leftOut(_ p: CardPicture?) -> String {
        guard let p else { return "no picture" }
        let areas = p.countdowns.map { ("countdown", $0) } + p.working.map { ($0.name, $0.at) }
        return areas.isEmpty ? "nothing" : areas.map { String(format: "%@ %.1f,%.1f %.1fx%.1f", $0.0, $0.1.minX, $0.1.minY, $0.1.width, $0.1.height) }.joined(separator: "; ")
    }

    private func keepPicture(_ p: CardPicture?, _ name: String) { keepImage(p?.image, name) }

    private func keepImage(_ image: CGImage?, _ name: String) {
        guard let image else { return }
        let kept = XCTAttachment(image: UIImage(cgImage: image))
        kept.name = name; kept.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(kept) }
    }

    /// The card's picture now; nil when it, or its countdowns' places, can't be read (then no text's tap passes).
    private func cardPicture(_ frame: CGRect) -> CardPicture? {
        let image = XCUIScreen.main.screenshot().image, scale = image.scale
        let px = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale).integral
        guard let crop = image.cgImage?.cropping(to: px), let countdowns = countdownFrames(frame), let working = workingParts(frame) else { return nil }
        return Self.picture(crop, scale: scale, origin: CGPoint(x: px.minX / scale, y: px.minY / scale), countdowns: countdowns, working: working)
    }

    /// A picture from a crop whose top left is `origin` on the screen; the frames are the screen's.
    static func picture(_ crop: CGImage, scale: CGFloat, origin: CGPoint, countdowns: [CGRect], working: [Part]) -> CardPicture? {
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                          bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            return true
        }
        guard drawn else { return nil }
        return CardPicture(width: crop.width, height: crop.height, scale: scale, pixels: pixels,
                           countdowns: countdowns.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) },
                           working: working.map { Part(name: $0.name, at: $0.at.offsetBy(dx: -origin.x, dy: -origin.y)) }, image: crop)
    }

    /// A working case's moving parts on the card now; [] in any other case; nil: not all read (`workingFault`), and then
    /// no picture is the same.
    private func workingParts(_ frame: CGRect) -> [Part]? {
        guard let word = workingText, let moving else { return [] }
        guard let scope = scopeFor(frame) else { workingFault = "the card wasn't read"; return nil }
        // Each from its live element: a snapshot's frames count from the card's corner, not from the screen's.
        var texts: [Part] = []
        for name in [word] + moving.line {
            let q = scope.staticTexts.matching(NSPredicate(format: "label == %@", name))
            for i in 0..<min(q.count, Self.readCap) {
                guard let at = liveRead(q.element(boundBy: i), hittability: false)?.0 else { workingFault = "'\(name)' vanished while it was read"; return nil }
                texts.append(Part(name: name, at: at))
            }
        }
        let found = Self.movingParts(texts: texts.filter { frame.contains(CGPoint(x: $0.at.midX, y: $0.at.midY)) }, word: word, moving: moving)
        workingFault = found.fault
        return found.parts
    }

    /// Every text a snapshot of the app holds, with its place on the screen. Never for a widget's card: its snapshot counts from the card's corner.
    static func drawnTexts(_ snap: XCUIElementSnapshot) -> [Part] {
        (snap.elementType == .staticText && !snap.label.isEmpty ? [Part(name: snap.label, at: snap.frame)] : []) + snap.children.flatMap(drawnTexts)
    }

    /// Where the card's running countdowns are, each from its live element; nil: not all of them were read. The
    /// Dynamic Island (no scope) has none left out.
    private func countdownFrames(_ frame: CGRect) -> [CGRect]? {
        guard scope != nil else { return [] }
        guard let scope = scopeFor(frame) else { return nil }
        // None (the open step of an idle card, which lives 10 s): said by one count, not by a snapshot of the card.
        if scope.staticTexts.matching(NSPredicate(format: "label CONTAINS ':'")).count == 0 { return [] }
        guard let snap = try? scope.snapshot() else { return nil }
        var labels: [String] = []
        func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText, Self.isCountdown(n.label) { labels.append(n.label) }; n.children.forEach(walk) }
        walk(snap)
        var out: [CGRect] = []
        for shape in Set(labels.map(Self.livePattern)) {
            let q = scope.staticTexts.matching(NSPredicate(format: "label MATCHES %@", shape))
            let count = q.count
            guard count == labels.filter({ Self.livePattern($0) == shape }).count else { return nil }
            for i in 0..<count {
                let el = q.element(boundBy: i)
                guard let now = try? el.snapshot(), Self.isCountdown(now.label), let f = liveRead(el, hittability: false)?.0,
                      frame.contains(CGPoint(x: f.midX, y: f.midY)) else { return nil }
                // One element exposed twice at one place is one (as labels(in:)).
                if !out.contains(where: { abs($0.midX - f.midX) < 1 && abs($0.midY - f.midY) < 1 }) { out.append(f) }
            }
        }
        return out
    }

    /// A step open while its text is tapped: its words, how many keys and texts the card held just before and after
    /// the tap, the picture after it, and how long the step had been drawn by then.
    struct OpenStep {
        let words: [String], opened: Date
        var before: [String: Int]?, after: [String: Int]?
        var picture: CardPicture?, seconds: TimeInterval = 0
        /// How long after the tap the last read that still held the step began, and when the tap was (after the step was drawn).
        var watched: TimeInterval = 0, tappedAt: TimeInterval = 0
    }

    /// A tap that closes a step can take ~2 s to show: how long after it the step must still be read open.
    static let stepWatch: TimeInterval = 3

    /// Reads an open step again and again until a read that BEGAN at least `stepWatch` s after the tap (`now`: seconds
    /// since it), or until it isn't as it was (pure but for its closures, self-tested). `watched`: when the last
    /// read that still held the step began.
    static func watchOpenStep(before: [String: Int]?, now: () -> TimeInterval, read: () -> [String: Int]?,
                              pause: () -> Void) -> (after: [String: Int]?, watched: TimeInterval) {
        var watched: TimeInterval = 0
        while true {
            let at = now(), counts = read()
            guard counts != nil, counts == before else { return (counts, watched) }
            watched = at
            if at >= stepWatch { return (counts, watched) }
            pause()
        }
    }
    private var openStep: OpenStep?

    /// The keys the card drew at the mark, for a busy case (expect "keysSame"); nil: not read.
    private var busyKeys: Int?

    /// The open step after its tap, watched until a read that began `stepWatch` s after it.
    private func readOpenStep(_ frame: CGRect) {
        guard var open = openStep else { return }
        // A redraw shows ~2 s late (review of a03c60a3): the step is read again and again until 3 s after the tap,
        // before it closes by itself 10 s after it opened.
        let tapped = Date()
        let watch = Self.watchOpenStep(before: open.before, now: { Date().timeIntervalSince(tapped) },
                                       read: { self.openCounts(open.words, in: frame) }, pause: { Thread.sleep(forTimeInterval: 0.2) })
        open.after = watch.after; open.watched = watch.watched; open.picture = cardPicture(frame)
        open.tappedAt = tapped.timeIntervalSince(open.opened); open.seconds = Date().timeIntervalSince(open.opened)
        openStep = open
    }

    /// The live key or text at `p`; "an unread card" when any of them can't be read; nil: none there.
    private func liveElement(at p: CGPoint, in frame: CGRect) -> String? {
        guard let scope = scopeFor(frame) else { return "an unread card" }
        var all: [Placed] = []
        for query in [scope.buttons, scope.staticTexts] {
            let n = query.count
            guard n <= Self.readCap else { return "an unread card: \(n) elements" }
            for i in 0..<n {
                let el = query.element(boundBy: i)
                guard let snap = try? el.snapshot() else { return "an unread card: an element vanished" }
                guard !snap.label.isEmpty else { continue }
                all.append(Placed(name: snap.label, own: snap.frame, live: liveRead(el, hittability: false)?.0))
            }
        }
        return Self.under(p, all, card: frame)
    }

    /// A key or text of a card: `own` is its frame in a snapshot, which counts from the card's corner; `live` is where it is on the screen.
    struct Placed { let name: String; let own: CGRect; let live: CGRect? }

    /// What lies at the screen point `p` (pure, self-tested): by the live frames alone, never by a snapshot's (12-23: lights were looked for at
    /// the wrong place). Only a card read whole, each part of it on the card, can say that a point is empty.
    static func under(_ p: CGPoint, _ all: [Placed], card: CGRect) -> String? {
        guard !all.isEmpty else { return "an unread card: nothing on it" }
        for e in all {
            guard let live = e.live else { return "an unread card: '\(e.name)' has no place" }
            guard card.insetBy(dx: -4, dy: -4).contains(CGPoint(x: live.midX, y: live.midY)) else { return "an unread card: '\(e.name)' is outside it" }
        }
        return all.last { $0.live?.contains(p) == true }?.name
    }

    /// Each word's count on the card, as a key and as a text, and how many keys and texts it holds; nil: not found.
    private func openCounts(_ words: [String], in frame: CGRect) -> [String: Int]? {
        guard let scope = scopeFor(frame) else { return nil }
        var out = ["keys": scope.buttons.count, "texts": scope.staticTexts.count]
        for w in words {
            let named = NSPredicate(format: "label == %@", w)
            out["b:" + w] = scope.buttons.matching(named).count; out["t:" + w] = scope.staticTexts.matching(named).count
        }
        return out
    }

    /// Why a text's tap on an open step proves nothing, or changed it (pure, self-tested); nil: the step was open before
    /// and after it, in the tree and in both pictures, and nothing on the card changed.
    static func openStepFault(words: [String], before: [String: Int]?, after: [String: Int]?, seenBefore: Bool, seenAfter: Bool,
                              watched: TimeInterval, picture: String?) -> String? {
        guard !words.isEmpty, let before, let after else { return "the step wasn't read before and after the tap" }
        func open(_ c: [String: Int]) -> Bool { words.allSatisfy { (c["b:" + $0] ?? 0) + (c["t:" + $0] ?? 0) > 0 } }
        guard open(before), seenBefore else { return "the step wasn't open and drawn before the tap" }
        guard open(after), seenAfter else { return "the step wasn't open and drawn after the tap" }
        guard watched >= stepWatch else { return String(format: "the step was read only until %.1f s after the tap, not %.0f s", watched, stepWatch) }
        guard before == after else { return "the card's keys or texts changed: \(describeCounts(before)) -> \(describeCounts(after))" }
        return picture.map { "whole card: \($0)" }
    }

    /// The picture before a text's tap, and whether the case tapped one (then it is judged as a covered point).
    private var pictureBefore: CardPicture?
    private var textTapped = false
    /// A case on a working word: what moves by itself there (nil: another case), the word tapped, and why a part wasn't found.
    private var moving: Moving?
    private var workingText: String?, workingFault: String?

    /// Whether a target is still what was read, just before its tap (pure, self-tested): nil, or why not. `live`: the
    /// card's elements of its kind now. A key must be there under its exact label and take a tap; a text may tick.
    static func tapFault(label: String, isButton: Bool, at frame: CGRect, live: [Item]) -> String? {
        let same = live.filter { $0.isButton == isButton && (isButton ? $0.label == label : liveKey($0.label) == liveKey(label)) }
        let slack: CGFloat = !isButton && isCountdown(label) ? 6 : 2
        guard let hit = same.first(where: { abs($0.frame.midX - frame.midX) < slack && abs($0.frame.midY - frame.midY) < slack }) else {
            guard let moved = same.first else { return "GONE: '\(label)' before the tap" }
            return "MOVED: '\(label)' was read at \(Int(frame.midX)),\(Int(frame.midY)), now at \(Int(moved.frame.midX)),\(Int(moved.frame.midY))"
        }
        return isButton && !hit.hittable ? "COVERED: '\(label)' takes no tap at its point" : nil
    }

    /// The live elements `tapFault` judges: the label's own, by a fresh query. nil: the card isn't where it was.
    private func liveTwins(_ label: String, isButton: Bool, in card: CGRect) -> [Item]? {
        if scope == nil { return labels(in: card) }
        guard let scope = scopeFor(card) else { return nil }
        let q = (isButton ? scope.buttons : scope.staticTexts)
            .matching(isButton ? NSPredicate(format: "label == %@", label) : Self.livePredicate(label))
        return (0..<min(q.count, 12)).compactMap { i in
            let el = q.element(boundBy: i)
            guard let snap = try? el.snapshot(), let read = liveRead(el, hittability: isButton) else { return nil }
            return Item(label: snap.label, isButton: isButton, frame: read.0, hittable: read.1)
        }
    }

    /// A widget step (pure, self-tested), by the card's live elements, never by pixels: quiet, every
    /// word drawn after the tap, and at least one of them new (a word the stage doesn't draw as a key),
    /// each new word absent before the tap, so the step is the tap's doing.
    static func stepPass(quiet: Bool, all: [String], baseKeys: [String], before: Set<String>, after: Set<String>) -> Bool {
        let new = all.filter { !baseKeys.contains($0) }
        return quiet && !all.isEmpty && all.allSatisfy(after.contains) && !new.isEmpty && new.allSatisfy { !before.contains($0) }
    }

    /// A widget close (pure, self-tested), by live counts: each base key back exactly once as a key,
    /// and none of the step's words left.
    static func liveCloses(keyCounts: [String: Int], absentDrawn: [String]) -> Bool {
        !keyCounts.isEmpty && keyCounts.values.allSatisfy { $0 == 1 } && absentDrawn.isEmpty
    }

    /// How the last card read was made ("snapshot", "fallback", "springboard-snapshot"), for the record.
    var lastReadPath = ""
    /// Every read's fault and time since the judge (or discovery) began (quick check of 5e1d4b75).
    var readFaults: [String] = []
    var readTimes: [Int] = []
    /// What went wrong in the last card read (an element vanished, the cap was hit, too few read).
    var lastReadFault: String?
    static let readCap = 60

    /// Whether the live element with this label and frame takes a tap at its point.
    private func liveHittable(_ n: Node, type: XCUIElement.ElementType) -> Bool {
        let query = springboard.descendants(matching: type).matching(NSPredicate(format: "label == %@", n.label))
        for i in 0..<min(query.count, 6) {
            let el = query.element(boundBy: i)
            guard let (f, hittable) = liveRead(el) else { continue }
            if abs(f.midX - n.frame.midX) < 2, abs(f.midY - n.frame.midY) < 2 { return hittable }
        }
        return false
    }

    /// How a locator resolved: exactly one element, none, or several (review: a locator that matches
    /// more than one element is an ERROR, never "the first match").
    enum Resolution: Equatable { case one(CGRect), none, ambiguous(Int), covered }

    /// Resolves `label` among `items` (one scope: one card, one island): exactly one element of that
    /// kind, else none or ambiguous. Pure, so it is tested (`resolverSelfTest`).
    static func resolve(_ label: String, button: Bool, in items: [Item], nth: Int? = nil) -> Resolution {
        // In reading order, so a named index is stable (top to bottom, then left to right).
        let hits = items.filter { $0.label == label && $0.isButton == button }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        let pick: Item
        switch (hits.count, nth) {
        case (0, _): return .none
        case (1, nil), (1, 0?): pick = hits[0]
        case (_, let i?) where i >= 0 && i < hits.count: pick = hits[i]   // the case names which one
        case (let n, nil): return .ambiguous(n)
        default: return .none
        }
        // A covered element (under a sheet, an alert, a step drawn over it) never counts as tappable.
        return pick.hittable ? .one(pick.frame) : .covered
    }

    /// The resolver's own test: run at the start of every method (a harness fault if it fails).
    static func resolverSelfTest() -> String? {
        let a = Item(label: "Leave", isButton: true, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = Item(label: "Leave", isButton: true, frame: CGRect(x: 20, y: 0, width: 10, height: 10))
        let t = Item(label: "Leave", isButton: false, frame: CGRect(x: 40, y: 0, width: 10, height: 10))
        var under = a; under.hittable = false
        guard resolve("Leave", button: true, in: [a, b]) == .ambiguous(2) else { return "two matches in one scope did not refuse" }
        guard resolve("Leave", button: true, in: [b, a], nth: 1) == .one(b.frame) else { return "a named index did not pick in reading order" }
        guard resolve("Leave", button: true, in: [a, t]) == .one(a.frame) else { return "a button and a text with one label are not one button" }
        guard resolve("Stop", button: true, in: [a]) == .none else { return "a missing label resolved" }
        guard resolve("Leave", button: true, in: [under]) == .covered else { return "a covered element counted as tappable" }
        return nil
    }

    /// A system overlay up (an alert, the keyboard, a notification banner): no tap is judged under it.
    func systemOverlay() -> String? {
        if springboard.alerts.firstMatch.exists { return "an alert is up" }
        if springboard.keyboards.firstMatch.exists { return "the keyboard is up" }
        // Only a running Hearth is queried: a query on a terminated app waited 3 × 30 s and failed (debug run 2).
        if hearth.state == .runningForeground, hearth.keyboards.firstMatch.exists { return "the keyboard is up" }
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier CONTAINS[c] 'ShortLook' OR identifier CONTAINS[c] 'NotificationBanner'")).firstMatch
        if banner.exists { return "a notification banner is up" }
        return nil
    }

    /// A drawn control or text, tapped at its centre: read again just before (its label, its place, and that a key
    /// takes a tap there). What moved, changed or went is not tapped (false, with why in `lastAmbiguity`).
    @MainActor struct Target {
        let engine: TapMatrix, card: CGRect, label: String, isButton: Bool, frame: CGRect
        func tap() -> Bool {
            guard let live = engine.liveTwins(label, isButton: isButton, in: card) else {
                engine.lastAmbiguity = "MOVED: the card isn't where '\(label)' was read"; return false
            }
            if let fault = TapMatrix.tapFault(label: label, isButton: isButton, at: frame, live: live) { engine.lastAmbiguity = fault; return false }
            if engine.onIsland { engine.noteIslandHittable(label) }
            engine.tap(CGPoint(x: frame.midX, y: frame.midY))
            if let fault = engine.islandFault { engine.lastAmbiguity = fault; return false }
            return true
        }
    }

    /// The last locator that matched several elements (recorded by the case that used it).
    private var lastAmbiguity: String?

    private func button(_ label: String, in frame: CGRect, nth: Int? = nil) -> Target? {
        switch Self.resolve(label, button: true, in: labels(in: frame), nth: nth) {
        case .one(let f): return Target(engine: self, card: frame, label: label, isButton: true, frame: f)
        case .ambiguous(let n): lastAmbiguity = "AMBIGUOUS: \(n) buttons '\(label)' in one card (name an index)"; return nil
        case .covered: lastAmbiguity = "COVERED: '\(label)' is under a higher layer"; return nil
        case .none: return nil
        }
    }

    /// The one live key `label` in the card's scope, by fresh query: exactly one on the card, and it takes a tap
    /// there. Several: ambiguous (nil); covered: nil.
    private func liveTarget(_ label: String, in frame: CGRect) -> Target? {
        guard scope != nil, let hits = liveHits(label, isButton: true, in: frame) else { return nil }
        guard let hit = hits.first else { return nil }
        guard hit.hittable else { lastAmbiguity = "COVERED: '\(label)' is under a higher layer"; return nil }
        return Target(engine: self, card: frame, label: label, isButton: true, frame: hit.frame)
    }

    /// The one live text `label` on the card. Whether it takes a tap is never asked.
    private func liveText(_ label: String, in frame: CGRect) -> Target? {
        liveHits(label, isButton: false, in: frame)?.first.map { Target(engine: self, card: frame, label: label, isButton: false, frame: $0.frame) }
    }

    /// The label's live elements on the card: none or one; nil when the card isn't found or draws several.
    private func liveHits(_ label: String, isButton: Bool, in frame: CGRect) -> [Item]? {
        if let scope = scopeFor(frame) { settleTree(scope) }
        guard let live = liveTwins(label, isButton: isButton, in: frame) else { return nil }
        var hits: [Item] = []
        for item in live where item.isButton == isButton && item.label == label {
            let p = CGPoint(x: item.frame.midX, y: item.frame.midY)
            // One element exposed twice at the same place is one element (as labels(in:) dedupes).
            if frame.insetBy(dx: -4, dy: -4).contains(p),
               !hits.contains(where: { abs($0.frame.midX - p.x) < 1 && abs($0.frame.midY - p.y) < 1 }) { hits.append(item) }
        }
        if hits.count > 1 {
            lastAmbiguity = "AMBIGUOUS: \(hits.count) \(isButton ? "keys" : "texts") '\(label)' in one card: \(hits.map { "\(Int($0.frame.midX)),\(Int($0.frame.midY))" })"
            return nil
        }
        return hits
    }

    /// The surfaces whose keys ask first ("Tap again"): only there does the same label a second time answer a question.
    static func asks(_ surface: String) -> Bool { surface.hasPrefix("cp-") }

    /// Why a case can't run (pure, self-tested), told before its first tap: a label tapped again waits for a question ("Not yet"), which a card
    /// that asks nothing never draws. 345's green run of 2026-12-25: three cases red after 90 s each. There the second tap is marked `again`.
    static func secondTapFault(_ steps: [[String: Any]], asks: Bool) -> String? {
        var made: [String] = []
        for step in steps {
            guard let label = (step["tap"] ?? step["tapTwice"]) as? String else { continue }
            let repeated = step["tap"] != nil && made.contains(label) && !stepButtonWords.contains(label), marked = step["again"] as? Bool == true
            if marked, asks || !repeated { return "NOT TAPPED: this case can't run: '\(label)' is marked `again` " + (asks ? "on a card that asks first" : "and isn't tapped before") }
            if repeated, !asks, !marked { return "NOT TAPPED: this case can't run: '\(label)' is tapped again without `again`, and this card asks nothing" }
            made.append(label)
        }
        return nil
    }

    /// Why the marked second tap isn't made (pure, self-tested). `questions`: how many "Not yet" and "Cancel" keys the card has; -1: not read.
    /// That the key itself is there exactly once is `liveTarget`'s to say.
    static func againFault(_ label: String, questions: Int) -> String? {
        if questions < 0 { return "NOT TAPPED: whether the card asks something before '\(label)' again isn't known" }
        return questions == 0 ? nil : "NOT TAPPED: the card asks something (Not yet / Cancel) where '\(label)' is meant to be tapped again"
    }

    /// By one query: each costs ~0.2 s, and the tap is to come soon after its key was seen.
    private func questionKeys(in frame: CGRect) -> Int {
        if scope == nil { return labels(in: frame).filter { $0.isButton && Self.stepButtonWords.contains($0.label) }.count }
        return scopeFor(frame)?.buttons.matching(NSPredicate(format: "label IN %@", Array(Self.stepButtonWords))).count ?? -1
    }

    /// The card right before a marked second tap: the key is found in iOS's list, and what is drawn can be older than the list (QA-496).
    private var againPicture: (label: String, words: [String], card: CGImage?, frame: CGRect, waited: Double?)?

    private func keepBeforeAgain(_ label: String, words: [String], in frame: CGRect) {
        let at = Date().timeIntervalSince1970, shot = XCUIScreen.main.screenshot().image, s = shot.scale
        keepImage(shot.cgImage, "before-the-second-tap-\(currentCase ?? "case")")
        let card = shot.cgImage?.cropping(to: CGRect(x: frame.minX * s, y: frame.minY * s, width: frame.width * s, height: frame.height * s).integral)
        againPicture = (label, words, card, frame, seenDrawnAt.map { at - $0 })
    }

    /// What that picture draws, read only now so that nothing after the tap waits for it. Said with the case's result; it neither passes nor fails it.
    private func againNote() -> String {
        guard let p = againPicture else { return "" }
        againPicture = nil
        let read = p.card.map { ScreenText.stacked(ScreenText.recognize($0, region: p.frame)) } ?? []
        return Self.againWords(p.label, missing: p.words.filter { !ScreenText.drawsAll([$0], in: read) }, read: read.map(\.text), waited: p.waited)
    }

    /// (pure, self-tested)
    static func againWords(_ label: String, missing: [String], read: [String], waited: Double?) -> String {
        let when = "right before '\(label)' again" + (waited.map { String(format: ", %.1f s after iOS's list had it", $0) } ?? "")
        if read.isEmpty { return " PICTURE NOT READ \(when)" }
        return (missing.isEmpty ? " PICTURE AS THE LIST " : " PICTURE DIFFERS FROM iOS's LIST, not drawn: \(missing), ") + "\(when): \(read.joined(separator: " | "))"
    }

    /// The card draws a step (its "Not yet" or "Cancel" key, by live query), waiting up to 8 s.
    private func waitStepOpen(in frame: CGRect) -> Bool {
        let deadline = Date().addingTimeInterval(8)
        repeat {
            if Self.stepButtonWords.contains(where: { liveCount($0, button: true, in: frame) == 1 }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return false
    }

    /// A flow's key: live, waiting while the card redraws (a step opening). Exact label only.
    private func waitLiveButton(_ label: String, in frame: CGRect, timeout: TimeInterval) -> Target? {
        if scope == nil { return waitButton(label, in: frame, timeout: timeout) }   // the island: its snapshot read
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            lastAmbiguity = nil
            if let b = liveTarget(label, in: frame) { return b }
            if lastAmbiguity != nil, Date() >= deadline { return nil }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return nil
    }

    private func waitButton(_ label: String, in frame: CGRect, timeout: TimeInterval) -> Target? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let b = button(label, in: frame) { return b }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return nil
    }

    func frontmost() -> String {
        if hearth.state == .runningForeground { return "hearth" }
        for (name, app) in others where app.state == .runningForeground { return name }
        for (id, app) in installed where app.state == .runningForeground { return id }
        return "springboard"
    }

    /// Every other app on the Simulator (sim_session.sh lists them): one in front is named, never "springboard".
    private func loadApps() -> String? {
        guard let url = config.apps else { return "TAPMATRIX_APPS isn't set" }
        do {
            guard let list = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], !list.isEmpty else {
                return "the app list is empty"
            }
            installed = Self.otherApps(Array(list.keys)).map { ($0, XCUIApplication(bundleIdentifier: $0)) }
        } catch { return "the app list can't be read: \(error.localizedDescription)" }
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.5)
        let started = Date(), front = frontmost()
        NSLog("TAPMATRIX %d other apps watched, one look takes %.0f ms", installed.count, Date().timeIntervalSince(started) * 1000)
        return front == "springboard" ? nil : "\(front) is in front on the Home Screen"
    }

    /// The listed apps `frontmost` asks by id: not SpringBoard, not this test's own runner, not those with a name.
    static func otherApps(_ ids: [String]) -> [String] {
        ids.filter { !["com.apple.springboard", "com.rohit.hearth", "com.apple.mobilesafari", "com.apple.AppStore"].contains($0)
            && !$0.hasSuffix(".xctrunner") }.sorted()
    }

    private func coordinate(_ p: CGPoint) -> XCUICoordinate {
        springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    func tap(_ p: CGPoint) {
        if onIsland, !islandAllows(p) { return }
        tapEpoch += 1; homeSeenAt = Date(); lastTap = homeSeenAt
        if let currentCase { tapsMade.append((currentCase, homeSeenAt)) }
        NSLog("TAPMATRIX-TAP %@", "{\"at\":\(Date().timeIntervalSince1970),\"x\":\(p.x),\"y\":\(p.y),\"case\":\"\(currentCase ?? "-")\"}")
        coordinate(p).tap()
    }

    func home() { tapEpoch += 1; XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.5) }

    private func lockAndWake() {
        tapEpoch += 1
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")); Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")); Thread.sleep(forTimeInterval: 1.5)
    }

    private func unlock() {
        tapEpoch += 1
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.2)
        springboard.swipeUp(); Thread.sleep(forTimeInterval: 1.2)
    }

    // MARK: - The stub

    struct StubLog {
        let entries: [[String: Any]]
        /// False when the stub didn't answer: then "nothing was sent" is not known, and no verdict may rest on it.
        var readable = true
        /// Why the stub may have missed something, though it answered (`unproven`): what was sent then still counts, "nothing" doesn't.
        var unproven: String?
        /// The log's length at this read: the next case starts exactly here (review of 7f18434f, C).
        var end = -1
        /// The brain's plug re-check: it changes nothing at ChargePoint, but it is NOT traffic-free (it
        /// makes a ChargePoint stations call, spends the brain's 8/h budget and pulls the run's next read
        /// forward; round-4 review). So it is a send everywhere, allowed only where a row expects a read
        /// (the ↻ keys: `reads`), and never counted as the read itself.
        static let readOnlyCommands: Set<String> = ["checkPlugs"]
        private var allCommands: [(String, Int?)] {
            entries.compactMap { e in
                guard e["method"] as? String == "POST", (e["path"] as? String)?.hasSuffix("/phone/command") == true,
                      let body = e["body"] as? [String: Any], let c = body["command"] as? String else { return nil }
                return (c, body["minutes"] as? Int)
            }
        }
        /// When the last command or service call came in, on this Mac's clock; nil: none.
        var lastCommandTime: Double? {
            entries.last { e in
                let path = e["path"] as? String ?? ""
                return e["method"] as? String == "POST" && (path.hasSuffix("/phone/command") || path.hasPrefix("/api/services/"))
            }?["t"] as? Double
        }
        /// Every command sent, the plug re-check included.
        var commands: [(String, Int?)] { allCommands }
        /// Each plug re-check: whether the app itself sent it on coming forward (the widget's ↻ says `via: widget`, and
        /// the widget extension has another sender), and whether that was after `home`.
        func rechecks(after home: TimeInterval) -> [[String: Bool]] {
            entries.compactMap { e in
                guard (e["body"] as? [String: Any])?["command"] as? String == "checkPlugs" else { return nil }
                return ["byApp": Self.isAppRecheck(e), "afterHome": (e["t"] as? Double ?? 0) > home]
            }
        }
        static func isAppRecheck(_ e: [String: Any]) -> Bool {
            guard let body = e["body"] as? [String: Any], body["command"] as? String == "checkPlugs", body["via"] as? String == "card" else { return false }
            return ((e["headers"] as? [String: Any])?["User-Agent"] as? String ?? "").hasPrefix("Hearth/")
        }
        static func isWidgetRecheck(_ e: [String: Any]) -> Bool {
            guard let body = e["body"] as? [String: Any] else { return false }
            return body["command"] as? String == "checkPlugs" && body["via"] as? String == "widget"
        }
        /// The plug re-checks excused as no send, by count, sender and time (review of 7f18434f, B): Hearth's own on
        /// coming forward, after the Home Screen was last seen (`after`), and a widget's from its ↻.
        struct Rechecks { var app = 0, widget = 0, after: TimeInterval = 0 }
        /// Everything sent (commands, then services) but the re-checks excused.
        func sends(excusing: Rechecks) -> [String] {
            var app = excusing.app, widget = excusing.widget
            let counted = entries.filter { e in
                if app > 0, Self.isAppRecheck(e), e["t"] as? Double ?? 0 > excusing.after { app -= 1; return false }
                if widget > 0, Self.isWidgetRecheck(e) { widget -= 1; return false }
                return true
            }
            return StubLog(entries: counted).commands.map { $0.0 } + services
        }
        /// What a `reads` row may send beside its read: nothing but the plug re-check.
        var commandsBesidesRecheck: [(String, Int?)] { allCommands.filter { !Self.readOnlyCommands.contains($0.0) } }
        var services: [String] {
            entries.compactMap { e in
                guard e["method"] as? String == "POST", let p = e["path"] as? String, p.hasPrefix("/api/services/") else { return nil }
                return p.dropFirst("/api/services/".count).replacingOccurrences(of: "/", with: ".")
            }
        }
        /// What a sheet saves in the brain: its settings (Accept offers' Save) or the ChargePoint sign-in. No command, so counted by themselves.
        var settingsSent: Int {
            entries.filter { e in
                guard let method = e["method"] as? String, method != "GET", let path = e["path"] as? String else { return false }
                return path.hasSuffix("/phone/settings") || path.hasSuffix("/phone/credentials")
            }.count
        }
        /// What each PUT of the brain's settings carried.
        var settingBodies: [[String: Any]] {
            entries.filter { $0["method"] as? String == "PUT" && ($0["path"] as? String)?.hasSuffix("/phone/settings") == true }.map { $0["body"] as? [String: Any] ?? [:] }
        }
        /// When each service call reached the stub (its own clock, which is this Mac's).
        var serviceTimes: [Double] {
            entries.filter { $0["method"] as? String == "POST" && ($0["path"] as? String)?.hasPrefix("/api/services/") == true }.compactMap { $0["t"] as? Double }
        }
        /// Whether the second of exactly two calls came as long after the first as the case says ([at least, at most], in seconds, by the
        /// stub's clock): the fault, or nil (pure, self-tested).
        static func spacingFault(_ expect: [String: Any], times: [Double]) -> String? {
            guard let window = expect["secondAfter"] as? [Double] else { return nil }
            guard window.count == 2, times.count == 2 else { return "SECOND SEND: \(times.count) calls, not two" }
            let gap = times[1] - times[0]
            return gap >= window[0] && gap <= window[1] ? nil : String(format: "SECOND SEND: %.1f s after the first, not %.0f to %.0f s", gap, window[0], window[1])
        }
        /// What each service call carried, in the order of `services`.
        var bodies: [[String: Any]] {
            entries.filter { $0["method"] as? String == "POST" && ($0["path"] as? String)?.hasPrefix("/api/services/") == true }
                .map { $0["body"] as? [String: Any] ?? [:] }
        }
        /// The one device a call names: a string, or the app's list of one.
        static func entity(_ body: [String: Any]) -> String? {
            if let list = body["entity_id"] as? [String] { return list.count == 1 ? list[0] : nil }
            return body["entity_id"] as? String
        }
        /// A call to the device (with the temperature or mode) the case names; a case that names no device takes none.
        static func isFor(_ expect: [String: Any], body: [String: Any]) -> Bool {
            guard let entity = Self.entity(body), entity == expect["entity"] as? String || (expect["entities"] as? [String] ?? []).contains(entity) else { return false }
            if body["hvac_mode"] as? String != expect["mode"] as? String { return false }   // a mode the case doesn't name is no part of it
            if let degrees = expect["temperature"] as? Double, (body["temperature"] as? NSNumber)?.doubleValue != degrees { return false }
            return true
        }
        var opens: [String] {
            entries.compactMap { e in
                guard e["kind"] as? String == "event", let ev = e["event"] as? [String: Any] else { return nil }
                return ev["url"] as? String
            }
        }
        /// Each opened link with how Hearth was given it ("onOpenURL") or opened it ("openFirst").
        var openings: [(url: String, via: String)] {
            entries.compactMap { e in
                guard e["kind"] as? String == "event", let ev = e["event"] as? [String: Any], let url = ev["url"] as? String else { return nil }
                return (url, ev["via"] as? String ?? "?")
            }
        }
        /// When each of them reached the home.
        var openingTimes: [Double?] {
            entries.filter { ($0["event"] as? [String: Any])?["url"] is String && $0["kind"] as? String == "event" }.map { $0["t"] as? Double }
        }
        var reads: Int {
            entries.filter { e in
                e["method"] as? String == "GET" && ((e["path"] as? String)?.contains("/phone/snapshot") == true
                    || (e["path"] as? String)?.hasPrefix("/api/states") == true)
            }.count + entries.filter { $0["method"] as? String == "POST" && $0["path"] as? String == "/api/template" }.count
        }
        /// Each read of ChargePoint, when it came and whether the app's process asked.
        var readTimes: [Read] {
            entries.compactMap { e in
                guard e["method"] as? String == "GET", (e["path"] as? String)?.contains("/phone/snapshot") == true, let at = e["t"] as? Double else { return nil }
                return (at, ((e["headers"] as? [String: Any])?["User-Agent"] as? String ?? "").hasPrefix("Hearth/"))
            }
        }
        /// Any read by the widgets' extension: ChargePoint's snapshot, or Home Assistant's states.
        var cardReads: Int {
            StubLog(entries: entries.filter { ((($0["headers"] as? [String: Any])?["User-Agent"] as? String) ?? "").contains("HearthWidgets") },
                    readable: readable).reads
        }
        var widgetReads: Int {
            entries.filter { e in
                guard e["method"] as? String == "GET", (e["path"] as? String)?.contains("/phone/snapshot") == true else { return false }
                let ua = ((e["headers"] as? [String: Any])?["User-Agent"] as? String) ?? ""
                return ua.contains("HearthWidgets")
            }.count
        }

        /// The commands that name the charger or session on the card; the others name none.
        static let targeted: Set<String> = ["accept", "snooze", "rejoin", "still", "done", "stop"]
        /// For each command, whether it named what the brain was showing: "right", "wrong" or "none" (stub_server.py `charger`).
        var chargers: [String] {
            entries.compactMap { e in
                guard e["method"] as? String == "POST", (e["path"] as? String)?.hasSuffix("/phone/command") == true,
                      (e["body"] as? [String: Any])?["command"] is String else { return nil }
                return e["charger"] as? String ?? "unknown"
            }
        }
        static func rightCharger(_ command: String, _ chargers: [String]) -> Bool {
            chargers.allSatisfy { $0 == (targeted.contains(command) ? "right" : "none") }
        }
        /// Each service call as a fact: what symptoms.py judges again.
        var calls: [[String: Any]] {
            zip(services, bodies).map { service, body in
                var out: [String: Any] = ["service": service, "entity": Self.entity(body) ?? NSNull()]
                if let degrees = body["temperature"] as? NSNumber { out["temperature"] = degrees.doubleValue }
                if let mode = body["hvac_mode"] as? String { out["mode"] = mode }
                return out
            }
        }

        /// Exactly the expected sends and nothing else (review I6): `count` of the named command (with
        /// its minutes) or service, no other command and no service call beside it. (Opens are checked
        /// by each judge.) An empty `service` matches nothing.
        func matches(_ expect: [String: Any]) -> Bool {
            guard readable else { return false }
            let want = expect["count"] as? Int ?? 1
            if let command = expect["command"] as? String {
                let hits = commands.filter { $0.0 == command && (expect["minutes"] as? Int == nil || $0.1 == expect["minutes"] as? Int) }
                return hits.count == want && commands.count == want && services.isEmpty && Self.rightCharger(command, chargers)
            }
            if let service = expect["service"] as? String {
                let hits = services.filter { !service.isEmpty && $0.contains(service) }.count
                if let each = expect["entities"] as? [String], Set(bodies.compactMap(Self.entity)) != Set(each) || want != each.count { return false }   // one for each
                return hits == want && services.count == want && commands.isEmpty && bodies.allSatisfy { Self.isFor(expect, body: $0) }
            }
            return false
        }
    }

    /// The log's place now; -1 when it can't be read (three tries), and a log since -1 is unreadable too.
    func stubSeq() -> Int {
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.5) }
            if let seq = stubGet("/_stub/log?since=999999999")?["seq"] as? Int { return seq }
        }
        return -1
    }

    func stubLog(since seq: Int) -> StubLog { Self.readLog(seq < 0 ? nil : stubGet("/_stub/log?since=\(seq)"), since: seq) }

    /// The log a verdict rests on: read after the case's wait together with a probe posted just before, so an empty one says
    /// "nothing was sent" and not "nothing got through" (2026-12-22: one silent connection could keep the app's requests out).
    /// A connection still without a request gets 8 s to say what it wants.
    func provenLog(since seq: Int) -> StubLog {
        let until = Date().addingTimeInterval(8)
        while true {
            let probe = UUID().uuidString
            stubPost("/_stub/probe", ["id": probe])   // that it arrived is read from the log itself
            let answer = seq < 0 ? nil : stubGet("/_stub/log?since=\(seq)")
            var log = Self.readLog(answer, since: seq)
            log.unproven = Self.unproven(answer, probe: probe)
            if log.unproven == nil || answer?["waiting"] as? Int ?? 0 == 0 || Date() > until { return log }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Why "nothing was sent" can't be said from this answer, or nil (pure, self-tested): the probe isn't in it, or a
    /// connection since then brought no request.
    static func unproven(_ answer: [String: Any]?, probe: String) -> String? {
        guard let entries = answer?["entries"] as? [[String: Any]], let waiting = answer?["waiting"] as? Int,
              entries.contains(where: { $0["kind"] as? String == "probe" && $0["id"] as? String == probe })
        else { return "not judged: the stub's log doesn't hold the probe sent after the wait" }
        let silent = entries.filter { $0["kind"] as? String == "noRequest" }.count + waiting
        return silent == 0 ? nil : "not judged: \(silent) connection(s) to the stub brought no request"
    }

    /// The reason in the row's own words, where the verdict's fault doesn't hold it already.
    static func silentNote(_ sealed: String?, _ last: StubLog) -> String {
        last.unproven.map { sealed?.contains($0) == true ? "" : " LOG FAULT: \($0)" } ?? ""
    }

    /// The log since a verdict, once no connection is open that hasn't said what it wants, and how many still are after `silentLimit`:
    /// only an ended one says when it was opened.
    private func settledLog(since seq: Int) -> (log: StubLog, open: Int) {
        let began = Date(), until = began.addingTimeInterval(Self.silentLimit)
        while true {
            let answer = seq < 0 ? nil : stubGet("/_stub/log?since=\(seq)"), log = Self.readLog(answer, since: seq)
            let open = answer?["waiting"] as? Int ?? 1   // not said: never taken for none
            if !log.readable || open == 0 || Date() > until {
                let waited = Date().timeIntervalSince(began)
                if waited > 1 { NSLog("TAPMATRIX-SETTLED after %.1f s: %d connection(s) still without a request", waited, open) }
                return (log, open)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }
    static let silentLimit: TimeInterval = 22   // stub_server.py's SILENT_S (20), then it logs the connection itself

    static func logFault(_ log: StubLog) -> String? { log.readable ? log.unproven : "the stub's log couldn't be read" }

    /// An answer that isn't the whole log since `seq` (none, no entries, a log shorter than `seq`) is unreadable, never empty.
    static func readLog(_ answer: [String: Any]?, since seq: Int) -> StubLog {
        guard let entries = answer?["entries"] as? [[String: Any]], let end = answer?["seq"] as? Int, seq >= 0,
              end >= seq, entries.count == end - seq else { return StubLog(entries: [], readable: false) }
        return StubLog(entries: entries, end: end)
    }

    /// The log read once more just before a verdict is written, so a late send counts against its own tap:
    /// what makes the verdict void, or nil.
    static func sealFault(judged: StubLog, last: StubLog, was: StubLog.Rechecks = .init(), now: StubLog.Rechecks? = nil) -> String? {
        if !judged.readable || !last.readable { return "LOG FAULT: the stub's log couldn't be read" }
        let before = judged.sends(excusing: was) + judged.opens, after = last.sends(excusing: now ?? was) + last.opens
        return before.sorted() == after.sorted() ? nil : "LATE: sent or opened after the verdict's read: \(after) (was \(before))"
    }

    /// Hearth's own page, and no other app opened on the way.
    static func opensAppPass(front: String, screen: String?, log: StubLog, expect: [String: Any]) -> Bool {
        front == "hearth" && screen != nil && screen == expect["screen"] as? String && !log.opens.contains { !$0.hasPrefix("hearth://") }
    }

    /// The links that open a page from outside Hearth (HearthApp.handleOpenURL). A page not named here is opened by a key's own
    /// intent (a widget's "Sign in", "Connect"), which reports no link: never waited for.
    static let pageLinks = [
        "thermostat": ["thermostat-readings"], "car": ["car-readings"], "allLights": ["lights"], "chargePointDetails": ["chargepoint-details"],
        "chargePointPage": ["chargepoint-excluded", "home"], "sign-in": ["home"],
    ]

    /// Whether `url` is the link an expected page opens with, or the Hearth link a hand-off starts with; nil: none is waited for.
    /// Another app's or a website's link is noted as Hearth hands it on, so a late note would be a late hand-off.
    static func isItsLink(_ url: String, outcome: String, expect: [String: Any]) -> Bool? {
        switch outcome {
        case "opensApp", "exception":
            guard let hosts = pageLinks[expect["screen"] as? String ?? ""] else { return nil }
            return url.hasPrefix("hearth://") && hosts.contains(URL(string: url)?.host ?? "")
        case "opensUrl":
            guard let want = expect["url"] as? String, want.hasPrefix("hearth://") else { return nil }
            return url.hasPrefix(want)
        default: return nil
        }
    }

    /// What a tap led to: the log its verdict is made from, and the page in front. `missed`: the page is there, its link never came.
    struct Landing {
        var log: StubLog, screen: String?
        var note = "", missed = false
    }

    /// Reads the page in front, and waits for its link's report where only that is missing. Hearth reports the link it was opened
    /// with on its own time, so a busy Mac can show the page first (22 December, "°" on the small Thermostat, load 27). So: the page
    /// is read first, and only when it is already the expected one its link is waited for, up to `limit`; then the page is read
    /// again. A page that comes late, another page's link, or a command is judged as if nothing had been waited for: `first`
    /// stays the log, and the seal calls it LATE. A no-op waits for nothing. Pure, self-tested.
    static func landing(first: StubLog, front: String, byLink: Bool, outcome: String, expect: [String: Any], limit: TimeInterval = sendWait,
                        screen: () -> String?, now: () -> TimeInterval, read: () -> StubLog, pause: () -> Void) -> Landing {
        func has(_ log: StubLog) -> Bool { log.opens.contains { isItsLink($0, outcome: outcome, expect: expect) == true } }
        var out = Landing(log: first, screen: front == "hearth" ? screen() : nil)
        let page = outcome != "opensUrl"
        guard byLink, front != "springboard", first.readable, isItsLink("", outcome: outcome, expect: expect) != nil, !has(first),
              !page || out.screen == expect["screen"] as? String else { return out }
        let start = now()
        out.missed = true
        while out.missed, now() - start < limit {
            pause()
            let log = read()
            if log.readable, has(log) { out.log = log; out.missed = false }
        }
        out.note = String(format: out.missed ? " LINK: its link never came in %.1f s" : " its link was reported %.1f s after the page was seen", now() - start)
        if page { out.screen = screen() }
        return out
    }

    private func landing(_ first: StubLog, front: String, byLink: Bool, outcome: String, expect: [String: Any], seq: Int) -> Landing {
        Self.landing(first: first, front: front, byLink: byLink, outcome: outcome, expect: expect,
                     screen: { self.frontmost() == "hearth" ? self.currentScreen() : nil }, now: { Date().timeIntervalSinceReferenceDate },
                     read: { self.stubLog(since: seq) }, pause: { Thread.sleep(forTimeInterval: 0.3) })
    }

    /// The links a tap opens, all of them and in their order (a case's `links`: [link, how Hearth was given or opened it]); nil: it names none.
    static func links(_ expect: [String: Any]) -> [(url: String, via: String)]? {
        (expect["links"] as? [[String]])?.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
    }

    /// Whether `url` is the link `want` names; "stub:/path" is that page of the test home (`stub`; nil: any port of this Mac's own address).
    static func isLink(_ url: String, _ want: String, stub: String?) -> Bool {
        guard want.hasPrefix("stub:") else { return url == want }
        let path = String(want.dropFirst(5))
        if let stub { return url == stub + path }
        return url.range(of: "^https://127\\.0\\.0\\.1:[0-9]+" + NSRegularExpression.escapedPattern(for: path) + "$", options: .regularExpression) != nil
    }

    /// The links opened are exactly those named, in their order.
    static func areLinks(_ opened: [String], _ want: [(url: String, via: String)], stub: String? = nil) -> Bool {
        opened.count == want.count && zip(opened, want).allSatisfy { isLink($0, $1.url, stub: stub) }
    }

    /// Why a case's links aren't proven, or nil (pure, self-tested): each came once, in order, and the way it had to. `openAppTap`, for "Open app"
    /// alone: when its tap began. Hearth reports each link by a request of its own, so the first two may arrive swapped (2026-12-24, after-core:
    /// openFirst before onOpenURL); none of them may be older than the tap.
    static func linksFault(_ want: [(url: String, via: String)], _ log: StubLog, stub: String, openAppTap: Double? = nil) -> String? {
        let came = log.openings
        let swapped = openAppTap != nil && came.count > 1 ? [[came[1], came[0]] + came.dropFirst(2)] : []
        guard ([came] + swapped).contains(where: { order in areLinks(order.map(\.url), want, stub: stub) && zip(order, want).allSatisfy { $0.via == $1.via } }) else {
            return "LINKS: opened \(came.map { "\($0.url) (\($0.via))" }), not exactly \(want.map { "\($0.url) (\($0.via))" })"
        }
        if let openAppTap, log.openingTimes.contains(where: { ($0 ?? 0) < openAppTap }) { return "LINKS: opened before this tap, or at no known time" }
        return nil
    }

    /// "Open app" was handed on once, and another app than Hearth is in front (pure, self-tested).
    static func isHandedOver(front: String, fault: String?) -> Bool { fault == nil && front != "hearth" && front != "springboard" }

    /// A case with `links`: waits for all of them (up to the usual limit), for "Open app" also until Hearth has left the front, then 2 s
    /// more, in which one too many is seen. Other cases: as they are.
    private func awaitLinks(_ first: StubLog, front: String, outcome: String, expect: [String: Any], seq: Int) -> (log: StubLog, front: String, fault: String?) {
        guard let want = Self.links(expect) else { return (first, front, outcome == "openAppKey" ? "HARNESS FAULT: no links are named" : nil) }
        let stub = config.stub.absoluteString, tap = outcome == "openAppKey" ? lastTap.timeIntervalSince1970 : nil
        var log = first, now = front, fault = Self.linksFault(want, log, stub: stub, openAppTap: tap)
        let until = Date().addingTimeInterval(Self.sendWait)
        while Date() < until, !(outcome == "openAppKey" ? Self.isHandedOver(front: now, fault: fault) : fault == nil) {
            Thread.sleep(forTimeInterval: 0.3)
            log = stubLog(since: seq); now = frontmost(); fault = Self.linksFault(want, log, stub: stub, openAppTap: tap)
        }
        Thread.sleep(forTimeInterval: 2)
        log = stubLog(since: seq); now = frontmost()
        linksCame = " links: " + log.openings.map { "\($0.url) (\($0.via))" }.joined(separator: ", ") + "; in front then: \(now)"
        return (log, now, Self.linksFault(want, log, stub: stub, openAppTap: tap))
    }

    /// The re-checks an outcome excuses: one of Hearth's own where it comes forward (or is in front), one of the
    /// widget's where the tap is a ↻, none anywhere else.
    static func rechecks(_ outcome: String, after: TimeInterval) -> StubLog.Rechecks {
        switch outcome {
        case "reads": .init(widget: 1, after: after)
        case "opensApp", "exception", "opensUrl", "appShows", "appAbsent", "systemAlert", "appReads": .init(app: 1, after: after)
        default: .init(after: after)
        }
    }

    /// What a tap sent or opened that its case doesn't declare, or nil: the one rule of every verdict (reviews of
    /// 7f18434f), and symptoms.py's `send_problem`, tested on the same examples. An outcome not named here may send
    /// and open nothing.
    static func undeclared(outcome: String, expect: [String: Any], log: StubLog, after: TimeInterval) -> String? {
        guard log.readable else { return "LOG FAULT: the stub's log couldn't be read" }
        var sent = log.sends(excusing: rechecks(outcome, after: after)), opened = log.opens
        let declares = expect["command"] != nil || expect["service"] != nil
        if ["sends", "appSends"].contains(outcome) || outcome == "inPlace" && declares {
            sent = log.matches(expect) ? [] : sent + ["(not exactly what the case declares)"]
        }
        switch outcome {
        case _ where links(expect) != nil: opened = areLinks(opened, links(expect) ?? []) ? [] : opened + ["(not exactly the links the case declares)"]
        case "opensApp", "exception": opened.firstIndex { $0.hasPrefix("hearth://") }.map { _ = opened.remove(at: $0) }   // its one link
        case "opensUrl":
            let want = expect["url"] as? String ?? ""
            opened.removeAll { url in
                !want.isEmpty && url.hasPrefix(want)
                    || want.hasPrefix("https:") && url == "hearth://brain-page"   // the link the page was reached by
                    || !want.hasPrefix("https:") && !want.hasPrefix("hearth:") && url.hasPrefix("https://apps.apple.com/")   // the app isn't installed
            }
        default: break
        }
        return sent.isEmpty && opened.isEmpty ? nil : "UNDECLARED: sent \(sent), opened \(opened)"
    }

    /// What reached the home beyond all that a case declares, its steps' marks included: the first words of a result, before any that say
    /// the tap was not made or proved nothing (coordinator, 2026-12-23). Nil: nothing did. An unread or unproven log can't say so. The app's
    /// own plug check is a read. `tiles`: how often a tile's own key was tapped, one command each.
    static func wrongCommand(expect: [String: Any], steps: [[String: Any]], tiles: Int?, log: StubLog) -> String? {
        guard log.readable else { return "LOG FAULT: the stub's log couldn't be read" }
        var left = steps.flatMap { $0["sent"] as? [String] ?? [] }, own = tiles ?? expect["count"] as? Int ?? 1
        func declared(_ sent: String, body: [String: Any]?) -> Bool {
            if let at = left.firstIndex(of: sent) { left.remove(at: at); return true }
            let named = (body == nil ? expect["command"] : expect["service"]) as? String ?? ""
            guard own > 0, !named.isEmpty, body == nil ? sent == named : sent.contains(named), body.map({ StubLog.isFor(expect, body: $0) }) ?? true else { return false }
            own -= 1; return true
        }
        let wrong = log.commandsBesidesRecheck.map(\.0).filter { !declared($0, body: nil) } + zip(log.services, log.bodies).filter { !declared($0, body: $1) }.map(\.0)
        let links = ["opensApp", "exception", "opensUrl"].contains(expect["outcome"] as? String ?? "") || steps.contains { $0["mark"] != nil || $0["confirmLink"] != nil }
        // Links a case names one by one: each of them once is no wrong command (their order and number are the verdict's), any other is.
        let opened = Self.links(expect).map { want in log.opens.reduce(into: (rest: want, wrong: [String]())) { r, url in
            if let at = r.rest.firstIndex(where: { isLink(url, $0.url, stub: nil) }) { r.rest.remove(at: at) } else { r.wrong.append(url) }
        }.wrong } ?? (links ? [] : log.opens)
        guard wrong.isEmpty, opened.isEmpty else { return "WRONG COMMAND: " + (wrong + opened.map { "opened \($0)" }).joined(separator: ", ") }
        return log.unproven.map { "LOG FAULT: \($0)" }
    }

    /// `words` with what comes before them.
    static func led(by first: String?, _ words: String?) -> String? {
        guard let first else { return words }
        return words.map { "\(first); \($0)" } ?? first
    }

    /// What the steps before a case's mark sent beyond what its mark declares (`sent`), each at most as often.
    static func setupSend(_ log: StubLog, declared: [String]) -> String? {
        guard log.readable else { return "SETUP: the stub's log couldn't be read" }
        var left = declared
        let extra = log.sends(excusing: .init(app: 1)).filter { s in left.firstIndex(of: s).map { left.remove(at: $0) } == nil }
        guard log.settingsSent == 0 else { return "SETUP: before the judged tap: \(log.settingsSent) settings saved in the brain" }
        return extra.isEmpty && log.opens.allSatisfy { $0.hasPrefix("hearth://") } ? log.unproven.map { "SETUP: \($0)" } : "SETUP: before the judged tap: sent \(extra), opened \(log.opens)"
    }

    /// What a notice's case declares and the steps before its tap never sent (`setupSend` finds only what is too much), or nil.
    static func setupMissing(_ log: StubLog, declared: [String]) -> String? {
        var sent = log.commands.map { $0.0 } + log.services
        let missing = declared.filter { want in sent.firstIndex(of: want).map { sent.remove(at: $0) } == nil }
        return missing.isEmpty ? nil : "SETUP: before the judged tap: never sent \(missing)"
    }

    /// Hearth gone after it came forward: a crash, or it left the front where the case needs it there.
    static func crashFault(outcome: String, front: String, state: XCUIApplication.State) -> String? {
        guard front == "hearth" else { return nil }
        let mayLeave = ["openAppKey", "opensUrl", "systemAlert", "appLeaves"].contains(outcome)   // another app or alert, or Home again
        guard state != .notRunning else { return "CRASH: Hearth came forward, then its process ended" }
        return mayLeave || state == .runningForeground ? nil : "LEFT: Hearth came forward, then another app or the Home Screen did (state \(state.rawValue)): no crash"
    }

    /// The last step of every judge (widget, island, Lock Screen, app): its set-up, Hearth still there, the log as it
    /// was judged, and nothing sent or opened that the case doesn't declare. Not nil: no pass. Kept for `caseStart`.
    private func verdictFault(gid: String, row: String, target: String, outcome: String, expect: [String: Any], front: String,
                              judged: StubLog, last: StubLog, seq: Int) -> String? {
        let after = homeSeenAt.timeIntervalSince1970
        judgedTap = JudgedTap(gid: gid, row: row, target: target, seq: seq, log: last, launches: launches,
                              rechecks: front == "hearth" ? .init(app: 1, after: after) : Self.rechecks(outcome, after: after),
                              noReads: expect["noReads"] as? Bool == true)
        defer { setupFault = nil }
        return setupFault ?? Self.crashFault(outcome: outcome, front: front, state: hearth.state)
            ?? Self.sealFault(judged: judged, last: last, was: judgedTap?.rechecks ?? .init())
            ?? Self.undeclared(outcome: outcome, expect: expect, log: last, after: after)
            ?? last.unproven.map { "LOG FAULT: \($0)" }   // last: a send that is wrong stays a failure, whatever else is missing
    }

    /// The last tap judged, and the log as its verdict saw it.
    private struct JudgedTap {
        let gid: String, row: String, target: String, seq: Int, log: StubLog, launches: Int, rechecks: StubLog.Rechecks, noReads: Bool
        let at = Date()   // when it was judged: from here only the next case's start hears what it still sends
    }
    private var judgedTap: JudgedTap?
    /// The group whose cases run, and the longest a tap of this method was listened to after its verdict, until the next
    /// case of its group started.
    private var runningGroup = "", runningSurface = "", longestListen: TimeInterval = 0

    /// A method's last tap has no next case to hear what it sends late (review of 1a2c2f15): the log stays open for it as long
    /// as for any tap before it, and never shorter than a send is waited for. `caseStart` then fails it for what came.
    private func listenAfterTheLast() {
        guard let tap = judgedTap else { return }
        let whole = Self.lastListen(longest: longestListen), rest = max(0, whole - Date().timeIntervalSince(tap.at))
        NSLog("TAPMATRIX listening %.1f s more after the last case (%.1f s from its verdict)", rest, whole)
        Thread.sleep(forTimeInterval: rest)
    }

    static let sendWait: TimeInterval = 12   // `judge`'s own wait for a send
    static func lastListen(longest: TimeInterval) -> TimeInterval { max(sendWait, longest) }

    /// A widget's read between two taps, after a tap that may cause none, that the widget hadn't planned: it was late, not absent. Every such
    /// read is written down. Not asked where a launch of Hearth made the widgets read, nor of ChargePoint's card, which reads by its own rule.
    private func unplannedRead(after tap: JudgedTap, in now: StubLog) -> String? {
        guard tap.noReads, catcher == "widget", tap.gid == runningGroup, launches == tap.launches, now.readable, tap.log.readable else { return nil }
        let late = now.entries.dropFirst(tap.log.entries.count).compactMap(PlannedReads.read)
        guard let first = late.first else { return nil }
        guard takeReads(), let from = planned.reads.lastIndex(of: first) else { return "LATE: a widget read after the verdict, and the log before it couldn't be read" }
        let said = PlannedReads.between(planned.reads, from: from, tapped: lastTap.timeIntervalSince1970, launched: launchedAt)
        for line in said.lines { NSLog("TAPMATRIX-READ between taps: %@", line) }
        return said.unplanned.map { "LATE: a widget read that no plan explains: \($0)" }
    }

    /// Where the next case starts in the log: read together with everything since the last tap, so nothing falls
    /// between two cases (review of 7f18434f, C). What was sent after a verdict fails that tap's row. Each launch the
    /// harness made since may re-check the plugs once.
    @discardableResult
    private func caseStart() -> Int {
        guard let tap = judgedTap else { return setUpStart() }
        judgedTap = nil
        if tap.gid == runningGroup { longestListen = max(longestListen, Date().timeIntervalSince(tap.at)) }   // a new group's set-up is no measure
        let (now, open) = settledLog(since: tap.seq)
        var allowed = tap.rechecks
        allowed.app += launches - tap.launches
        let silent = SilentConnections(entries: now.entries, judged: tap.log.entries.count, open: open)
        if let fault = Self.sealFault(judged: tap.log, last: now, was: tap.rechecks, now: allowed) ?? silent.tapFault ?? unplannedRead(after: tap, in: now) {
            let next = currentCase
            currentCase = nil   // charged to the last tap, not to the case about to start
            record(gid: tap.gid, row: tap.row, target: "\(tap.target) (after its verdict)", pass: false, detail: fault)
            currentCase = next
        }
        say(silent, fault: silent.stepFault, target: "set-up after \(tap.target)")   // after the tap's row: it isn't the tap's
        heardTo = now.readable ? now.end : stubSeq()
        return heardTo
    }

    /// Where a case starts with no tap judged before it, a method's first above all: its set-up's connections without a request are nobody's
    /// tap, and are said or red like any other's.
    private func setUpStart() -> Int {
        let (now, open) = settledLog(since: heardTo)
        guard now.readable else {
            setUpRow("LOG FAULT: the stub's log couldn't be read", target: "set-up")
            heardTo = stubSeq(); return heardTo
        }
        let silent = SilentConnections(entries: now.entries, judged: 0, open: open)
        say(silent, fault: silent.setupFault ?? silent.stepFault, target: "set-up")
        heardTo = now.end
        return heardTo
    }

    private func say(_ silent: SilentConnections, fault: String?, target: String) {
        if let note = silent.note { NSLog("TAPMATRIX-SETUP %@", note); silentSetup.append(note) }
        if let fault { setUpRow(fault, target: target) }
    }

    /// A failed row of its own: neither the last tap's nor a verdict on the next.
    private func setUpRow(_ fault: String, target: String) {
        let next = currentCase
        currentCase = nil
        record(gid: runningGroup, row: "*", target: target, pass: false, detail: fault)
        currentCase = next
    }

    /// Up to where in the log every connection without a request has been charged.
    private var heardTo = -1

    /// A mark: where the judged part starts, and what the set-up steps sent until exactly there.
    private func mark(since: Int, step: [String: Any]) -> Int {
        let log = provenLog(since: since)
        setupFault = Self.setupSend(log, declared: step["sent"] as? [String] ?? [])
        return log.readable ? log.end : stubSeq()
    }

    /// Where the case's own steps began in the log, and what they sent before its mark that they shouldn't have.
    private var caseSeq = -1, setupFault: String?

    private func stubGet(_ path: String) -> [String: Any]? {
        guard let url = URL(string: config.stub.absoluteString + path) else { return nil }
        return send(URLRequest(url: url))
    }

    @discardableResult
    func stubPost(_ path: String, _ body: [String: Any]) -> Bool { stubAnswer(path, body) != nil }

    private func stubAnswer(_ path: String, _ body: [String: Any]) -> [String: Any]? {
        guard let url = URL(string: config.stub.absoluteString + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)   // a literal dictionary: always encodes
        return send(request)
    }

    private func send(_ request: URLRequest) -> [String: Any]? {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [String: Any]?
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error { NSLog("TAPMATRIX stub error %@", error.localizedDescription) }
            if let data { result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
            done.signal()
        }.resume()
        if done.wait(timeout: .now() + 8) == .timedOut { NSLog("TAPMATRIX stub timeout %@", request.url?.path ?? "") }
        return result
    }

    // MARK: - Results

    /// The case being run (its cases.json id), carried on its one result; nil for discovery and faults.
    private var currentCase: String?

    private func record(gid: String, row: String, target: String, pass: Bool, detail: String, outcome: String = "",
                        facts: [String: Any]? = nil) {
        var detail = detail + earlyGap + linksCame + listSeen + againNote()
        earlyGap = ""; linksCame = ""; listSeen = ""
        detail = onClosedIsland ? detail + " LIMIT: the closed Island's place wasn't checked in a picture before the tap" : detail
        guard onIsland, !islandShots.isEmpty || islandFault != nil else {
            return write(gid: gid, row: row, target: target, result: pass ? "passed" : "failed", detail: detail, outcome: outcome, facts: facts)
        }
        let made = islandFault == nil, tap = islandEvidence(currentCase ?? "\(gid) \(row) \(target)")
        var said = facts
        if !made { said?["tapped"] = false }
        write(gid: gid, row: row, target: target, result: pass && tap.fault == nil ? "passed" : "failed",
              detail: (tap.fault.map { $0 + "; " } ?? "") + detail + tap.words, outcome: outcome, facts: said)
    }

    private func write(gid: String, row: String, target: String, result: String, detail: String, outcome: String = "",
                       facts: [String: Any]? = nil) {
        var entry: [String: Any] = ["group": gid, "row": row, "target": target, "result": result,
                                    "outcome": outcome, "detail": detail, "at": Date().timeIntervalSince1970]
        if let id = currentCase, row != "*", row != "RESET" {
            entry["case"] = id; currentCase = nil
            let gaps = Self.tapGaps(tapsMade, of: id); tapsMade = []
            if !gaps.isEmpty { entry["tapGaps"] = gaps }
        }
        if let facts { entry["facts"] = facts }
        if !silentSetup.isEmpty { entry["setup"] = silentSetup; silentSetup = [] }
        if config.onlyCases != nil { entry["practice"] = "named cases only, no sweep" }   // record.py refuses it
        else if !config.trial.isEmpty { entry["practice"] = "trial: " + config.trial.sorted().joined(separator: ",") }
        written += 1
        entry["n"] = written
        if result == "failed" { failed += 1 }
        if Self.failsMethod(row: row, result: result, gid: gid, target: target, facts: facts, symptoms: symptoms) {
            failures.append("\(gid) \(row) \(target)")
        }
        // The log line is short (NSLog cuts a line at ~1,000 characters, rerun L) and only a witness: the
        // whole result goes to the file, and method_results.py compares the two.
        let brief: [String: Any] = ["n": written, "group": gid, "row": row, "result": result]
        if let data = try? JSONSerialization.data(withJSONObject: brief, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) {
            NSLog("TAPMATRIX-RESULT %@", line)
        }
        guard let url = config.results else { return XCTFail("TAPMATRIX_RESULTS isn't set: result \(written) isn't stored") }
        do {
            let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) + Data("\n".utf8)
            if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch { XCTFail("result \(written) (\(gid) \(row)) isn't stored: \(error.localizedDescription)") }
    }

    private func describe(_ target: [String: Any]) -> String {
        switch target["kind"] as? String {
        case "key": "key \(target["label"] as? String ?? "")"
        case "flow": "flow " + (target["steps"] as? [[String: Any]] ?? []).map { s in
            s.map { "\($0.key)=\($0.value)" }.joined() }.joined(separator: " → ")
        case "url": "url \(target["url"] as? String ?? "")"
        case "point": "point \(target["x"] ?? 0),\(target["y"] ?? 0)"
        case "overdue": "an empty part, twice, of an overdue card"
        case "moved": "tile \(target["tile"] as? String ?? "") while it takes no tap, its middle and edges, between live ones"
        default: target["kind"] as? String ?? "?"
        }
    }

    static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
    }
}

/// Widget placement from Hearth's page of the gallery (as `HomeWidgetPlacement`, for any title).
// MARK: - The update: a card drawn by TestFlight 101, tapped after the new version is installed over it

/// Started by old-drawing.sh alone, never by a run: it is in no list of cases. The Mac installs one of exactly two apps when asked
/// (TAPMATRIX_INSTALL) and answers with what is installed then, by the files' own hash: both apps carry the same version number.
/// Between that installation and the tap nothing opens Hearth and nothing asks the card for anything.
extension TapMatrix {
    struct OldDrawing {
        let name: String, house: [String: String], key: String
        /// What the old key says, once; nil: it only reads the house again.
        let service: String?
        /// What that command makes of the house, and the key the card then has in this one's place. Refused, the card keeps `key`.
        let after: [String: String], then: String
    }

    static let oldDrawings = [
        OldDrawing(name: "Arm home", house: ["alarm_control_panel": "disarmed"], key: "Arm home", service: "alarm_control_panel.alarm_arm_home", after: ["alarm_control_panel": "armed_home"], then: "Disarm"),
        OldDrawing(name: "Disarm", house: ["alarm_control_panel": "armed_home"], key: "Disarm", service: "alarm_control_panel.alarm_disarm", after: ["alarm_control_panel": "disarmed"], then: "Arm home"),
        OldDrawing(name: "Close", house: ["cover": "open"], key: "Close Garage", service: "cover.close_cover", after: ["cover": "closed"], then: "Open Garage"),
        OldDrawing(name: "Check again", house: ["alarm_control_panel": "armed_home"], key: "Check again", service: nil, after: [:], then: "Disarm"),
    ]

    /// What one round saw. `redrawn`: the card's drawings begun from the installation to the tap; nil: that log couldn't be read.
    struct OldTap {
        var redrawn: [Double]?, sent: [String]?, opens: [String] = [], front = "springboard", reads = 0, turns: Int?, showsNow = false
    }

    /// The written expectation (pure, self-tested). Pass: exactly the old key's own command, once; or refused, nothing sent, and the card then
    /// shows the house as it is. Anything else that went out is WRONG, also where the drawing wasn't proven old.
    static func oldDrawingFault(_ want: OldDrawing, _ got: OldTap) -> String? {
        guard let sent = got.sent else { return "NOT PROVEN: the home's log couldn't be read" }
        let mine = want.service.map { [$0] } ?? []
        if !sent.isEmpty, sent != mine { return "WRONG COMMAND: the old key '\(want.key)' sent \(sent), at most \(mine) was right" }
        if got.front != "springboard" || !got.opens.isEmpty { return "WRONG: the old key '\(want.key)' opened \(got.opens), in front: \(got.front)" }
        guard let redrawn = got.redrawn else { return "NOT PROVEN: whether the card was drawn again before the tap couldn't be read" }
        guard redrawn.isEmpty else { return "NOT PROVEN: iOS drew the card again before the tap (\(redrawn.count) times)" }
        if want.service == nil {
            guard let turns = got.turns else { return "NOT PROVEN: Hearth's count of taps on 'Check again' couldn't be read" }
            guard turns == 1 else { return turns == 0 ? "FAILED: 'Check again' did nothing: Hearth counted no tap" : "FAILED: Hearth counted \(turns) taps on 'Check again' for one" }
            guard got.reads > 0 else { return "FAILED: 'Check again' didn't read the house" }
        }
        return got.showsNow ? nil : "FAILED: \(sent.isEmpty ? "nothing was sent and" : "\(sent) went out, but") the card doesn't show the house as it is now"
    }

    static func oldDrawingSelfTest() -> String? {
        let arm = oldDrawings[0], check = oldDrawings[3], armed = "alarm_control_panel.alarm_arm_home"
        func said(_ w: OldDrawing, _ change: (inout OldTap) -> Void) -> String {
            var t = OldTap(redrawn: [], sent: w.service.map { [$0] } ?? [], reads: 1, turns: 1, showsNow: true); change(&t)
            return oldDrawingFault(w, t).map { String($0.prefix { $0 != ":" }) } ?? "passed"
        }
        let cases: [(String, String)] = [
            (said(arm) { _ in }, "passed"), (said(arm) { $0.sent = [] }, "passed"), (said(check) { _ in }, "passed"),
            (said(arm) { $0.sent = [armed, armed] }, "WRONG COMMAND"), (said(arm) { $0.sent = ["alarm_control_panel.alarm_disarm"] }, "WRONG COMMAND"),
            (said(check) { $0.sent = ["alarm_control_panel.alarm_disarm"] }, "WRONG COMMAND"), (said(arm) { $0.sent = [armed, armed]; $0.redrawn = [1] }, "WRONG COMMAND"),
            (said(arm) { $0.redrawn = [1] }, "NOT PROVEN"), (said(arm) { $0.redrawn = nil }, "NOT PROVEN"), (said(arm) { $0.sent = nil }, "NOT PROVEN"),
            (said(arm) { $0.sent = []; $0.showsNow = false }, "FAILED"), (said(arm) { $0.showsNow = false }, "FAILED"), (said(arm) { $0.front = "hearth" }, "WRONG"), (said(arm) { $0.opens = ["hearth://alarm"] }, "WRONG"),
            (said(check) { $0.turns = 0 }, "FAILED"), (said(check) { $0.turns = 2 }, "FAILED"), (said(check) { $0.turns = nil }, "NOT PROVEN"), (said(check) { $0.reads = 0 }, "FAILED"),
        ]
        return cases.firstIndex { $0.0 != $0.1 }.map { "old drawing, example \($0): \(cases[$0].0), not \(cases[$0].1)" }
    }

    private static let alarmKind = "com.rohit.hearth.alarm", oldEntities = ["alarm_control_panel": "alarm_control_panel.home_alarm", "cover": "cover.garage_door"]

    func runOldDrawings() {
        let method = "testOldDrawing"
        defer { finish(method: method) }
        methodMark = UUID().uuidString; runningGroup = "update:old-drawing"
        if let fault = Self.oldDrawingSelfTest() ?? loadApps() { return record(gid: runningGroup, row: "*", target: "set-up", pass: false, detail: "HARNESS FAULT: \(fault)") }
        guard let desk = ProcessInfo.processInfo.environment["TAPMATRIX_INSTALL"].map(URL.init(fileURLWithPath:)) else {
            return record(gid: runningGroup, row: "*", target: "set-up", pass: false, detail: "HARNESS FAULT: TAPMATRIX_INSTALL isn't set")
        }
        for want in Self.oldDrawings {
            currentCase = "update:\(want.name)"
            NSLog("TAPMATRIX-EXPECTED %@: %@, nothing else, nothing opened; the card then has %@; or refused, nothing sent, and the card is drawn again as the house is", want.name, want.service.map { $0 + " exactly once" } ?? "no command, one read of the house, one tap counted", want.then)
            let said = oldRound(want, desk: desk)
            record(gid: runningGroup, row: "W-UPDATE-OLDKEY", target: want.name, pass: said.fault == nil, detail: said.fault ?? said.detail)
            if said.fault?.hasPrefix("WRONG") == true { return NSLog("TAPMATRIX-STOP a wrong command or an opened app: no further round") }
        }
    }

    /// One of the two apps, by its name on the desk; nil: it is installed, proven by its hash.
    private func install(_ which: String, desk: URL) -> String? {
        let id = UUID().uuidString, answer = desk.appendingPathComponent("done-\(id).json")
        do { try Data("\(id) \(which)".utf8).write(to: desk.appendingPathComponent("ask"), options: .atomic) } catch { return "the Mac couldn't be asked: \(error.localizedDescription)" }
        let until = Date().addingTimeInterval(180)
        while Date() < until {
            if let data = try? Data(contentsOf: answer), let said = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {   // unreadable: not there yet
                return said["installed"] as? String == which ? nil : "the \(which) app isn't what is installed: \(said)"
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return "the Mac didn't install the \(which) app in 180 s"
    }

    private func oldRound(_ want: OldDrawing, desk: URL) -> (fault: String?, detail: String) {
        let begun = oldRoundEnd ?? caseStart(); oldRoundEnd = nil   // where the round before stopped reading: what came since then is seen here
        func open(_ why: String) -> (String?, String) { ("NOT PROVEN, not tapped: \(why)", "") }
        func states(_ s: [String: String]) -> [String: [String: String]] { Dictionary(uniqueKeysWithValues: s.compactMap { kind, state in Self.oldEntities[kind].map { ($0, ["state": state]) } }) }
        let house = states(want.house), after = want.service.map { [$0: states(want.after)] } ?? [:]
        guard house.count == want.house.count, postStage(["stage": "B-idle", "haPatch": house, "afterService": after]) else { return open("the home didn't take the round's state") }
        if let why = install("old", desk: desk) { return open(why) }
        let app = launch(["-oldStub", config.stub.absoluteString], appearance: .dark, demoHouse: false)
        Thread.sleep(forTimeInterval: 4); answerHearthPermissions(wait: 1); app.terminate(); home()
        widgetFamily = "medium"; widgetFault = nil; widgetAt = nil; widgetIdentity = []; tellApart = []
        var frame = findWidget(marker: "Front door")
        if frame == nil, widgetFault == nil {
            var placedAt: CGRect?
            if let sent = sentWhile({ placedAt = Self.placed(add: { TapMatrixPlacement.add(galleryTitle: "Home Alarm", page: $0) }, find: { self.home(); return self.findWidget(marker: "Front door") }) }) { return ("WRONG COMMAND: \(sent)", "") }
            frame = placedAt
        }
        guard let card = frame, notHearths(card) == nil else { return open("the old version's Alarm card isn't on the Home Screen") }
        let first = want.service == nil ? "Disarm" : want.key
        guard drawn(first, in: card, for: 40) else { return open("the old version doesn't draw '\(first)': \(liveLabels(in: card))") }
        if want.service == nil {   // the home out of reach: the old panel says "Check again"
            guard postStage(["stage": "B-idle", "ha": 500, "haPatch": house]), let arrow = button("Check again", in: card, nth: 0) else { return open("the home couldn't be put out of reach") }
            tap(CGPoint(x: arrow.frame.midX, y: arrow.frame.midY))
            guard drawn("Check again", in: card, for: 40, count: 2) else { return open("the old panel doesn't say 'Check again': \(liveLabels(in: card))") }
        }
        // At rest: no drawing of the old version may still be on its way.
        let quiet = Date().timeIntervalSince1970; Thread.sleep(forTimeInterval: 8)
        guard let late = appSaid(category: "StepTiming", words: "STEP provider.start", since: quiet), late.isEmpty else { return open("the old version still draws, or its log can't be read") }
        if want.service == nil, !postStage(["stage": "B-idle", "haPatch": house]) { return open("the home couldn't be brought back") }
        let before = provenLog(since: begun), early = before.commands.map { $0.0 } + before.services
        guard early.isEmpty, before.opens.isEmpty else { return ("WRONG COMMAND before the tap: sent \(early), opened \(before.opens)", "") }
        guard before.readable, before.unproven == nil else { return open("what was sent before the tap isn't known: \(before.unproven ?? "the log can't be read")") }
        let countBefore = want.service == nil ? turnsCounted() : 0, seq = before.end, from = Date().timeIntervalSince1970
        if let why = install("new", desk: desk) { return open(why) }
        let there = Date()
        readCache = nil
        guard frontmost() == "springboard", let key = button(want.key, in: card, nth: want.service == nil ? 1 : nil) else { return open("the old key isn't drawn any more: \(liveLabels(in: card))") }
        let at = CGPoint(x: key.frame.midX, y: key.frame.midY)
        Render.shot("tapmatrix__update__\(want.name.replacingOccurrences(of: " ", with: "-"))__before", group: "tap-matrix", reached: want.name, shows: "drawn by the old version, the new one installed", source: "SpringBoard")
        let tapped = Date().timeIntervalSince1970
        tap(at)
        var got = OldTap()
        let until = Date().addingTimeInterval(25)
        // Drawn by the new version, from what the home says now: a drawing begun after the tap has ended, and the card shows the house's state.
        repeat {
            Thread.sleep(forTimeInterval: 1)
            let went = want.service == nil || !stubLog(since: seq).services.isEmpty   // refused: the same key again, from the house as it still is
            got.showsNow = drawn(went ? want.then : want.key, in: card, for: 0) && !(appSaid(category: "StepTiming", words: "STEP provider.done", since: tapped) ?? []).isEmpty
        } while !got.showsNow && Date() < until
        Thread.sleep(forTimeInterval: 5)   // a second command would come by now
        let log = provenLog(since: seq); oldRoundEnd = log.readable ? log.end : nil
        got.sent = log.readable && log.unproven == nil ? log.commands.map { $0.0 } + log.services : (log.commands.isEmpty && log.services.isEmpty ? nil : log.commands.map { $0.0 } + log.services)
        got.opens = log.opens; got.front = frontmost()
        got.reads = log.entries.filter { ($0["path"] as? String ?? "").hasPrefix("/api/states") && ($0["t"] as? Double ?? 0) > tapped }.count
        got.redrawn = appSaid(category: "StepTiming", words: "STEP provider.start", since: from)?.filter { $0 < tapped }
        if want.service == nil, let countBefore, let now = turnsCounted() { got.turns = now - countBefore }
        Render.shot("tapmatrix__update__\(want.name.replacingOccurrences(of: " ", with: "-"))__after", group: "tap-matrix", reached: want.name, shows: "after the tap", source: "SpringBoard")
        let detail = String(format: "installed %.1f s before the tap at %.1f,%.1f; sent %@, %d reads, card now: %@", tapped - there.timeIntervalSince1970, at.x, at.y, "\(got.sent ?? ["not read"])", got.reads, "\(liveLabels(in: card).prefix(12))")
        return (Self.oldDrawingFault(want, got).map { "\($0) (\(detail))" }, "\(got.sent?.isEmpty == false ? "sent once" : want.service == nil ? "read again" : "refused, nothing sent"); \(detail)")
    }

    private func drawn(_ key: String, in card: CGRect, for seconds: Double, count: Int = 1) -> Bool {
        let until = Date().addingTimeInterval(seconds)
        repeat {
            readCache = nil
            if labels(in: card).filter({ $0.isButton && $0.label == key }).count == count { return true }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < until
        return false
    }

    /// How often Hearth counted a tap on one of the Alarm card's "Check again" keys; nil: not read.
    private func turnsCounted() -> Int? { stubGet("/_stub/turns?kind=" + Self.alarmKind)?["turns"] as? Int }
}

@MainActor enum TapMatrixPlacement {
    /// On a full page the long press lands on a widget and opens its menu (run O, testWidget08: "Remove Widget",
    /// "Edit Home Screen"). Its "Edit Home Screen", by that exact label and only beside "Remove Widget", starts the
    /// same editing. False, nothing tapped, for any other menu: the group then fails as "not on the Home Screen".
    private static func editFromWidgetMenu(_ springboard: XCUIApplication, _ title: String) -> Bool {
        let counts = ["Remove Widget", "Edit Home Screen"].map { label in
            springboard.buttons.matching(NSPredicate(format: "label == %@", label)).count
        }
        guard isWidgetMenu(remove: counts[0], edit: counts[1]) else { return false }
        NSLog("TAPMATRIX placement: the page is full, editing from a widget's menu (%@)", title)
        springboard.buttons["Edit Home Screen"].tap(); Thread.sleep(forTimeInterval: 1.0)
        return true
    }

    /// A widget's own menu: one "Remove Widget" and one "Edit Home Screen" (pure, self-tested).
    static func isWidgetMenu(remove: Int, edit: Int) -> Bool { remove == 1 && edit == 1 }

    /// `page`: which of the gallery's pages showing the title (one per size). False when there is no such page:
    /// nothing is added then, never another widget.
    @discardableResult
    static func add(galleryTitle: String, app: String = "Hearth", page: Int = 0) -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        TapMatrix.answerHearthPermissions(springboard, wait: 2)   // Hearth's own asks only (review I7)
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.5)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 1.6)
        Thread.sleep(forTimeInterval: 1.0)
        let edit = springboard.buttons["Edit"].firstMatch
        var editing = edit.waitForExistence(timeout: 3)
        if !editing, editFromWidgetMenu(springboard, galleryTitle) { editing = edit.waitForExistence(timeout: 3) }
        if editing { edit.tap(); Thread.sleep(forTimeInterval: 0.8) }
        for name in ["Add Widget", "Add Widgets", "Add widget"] where springboard.buttons[name].exists {
            springboard.buttons[name].firstMatch.tap(); break
        }
        Thread.sleep(forTimeInterval: 1.5)
        let search = springboard.searchFields.firstMatch
        if search.waitForExistence(timeout: 4) { search.tap(); search.typeText(app); Thread.sleep(forTimeInterval: 1.5) }
        let hearth = springboard.cells[app].firstMatch
        // A placement that can't finish is a recorded fault of the group, never an XCTest failure: a
        // failed test makes xcodebuild collect diagnostics for minutes, and the watchdog then stops it
        // (rerun 1, testWidgetSignedOut00). The group records "the widget isn't on the Home Screen".
        guard hearth.waitForExistence(timeout: 3) else {
            NSLog("TAPMATRIX placement: %@ not in the widget gallery (%@)", app, galleryTitle)
            XCUIDevice.shared.press(.home); return false
        }
        var left = page, found = false
        hearth.tap(); Thread.sleep(forTimeInterval: 1.5)
        for _ in 0..<16 {
            var visible: [String] = []
            if let root = try? springboard.snapshot() {
                func walk(_ n: XCUIElementSnapshot) { if n.elementType == .staticText { visible.append(n.label) }; n.children.forEach(walk) }
                walk(root)
            }
            if visible.contains(where: { $0.localizedCaseInsensitiveContains(galleryTitle) }) {
                if left == 0 { found = true; break }
                left -= 1
            }
            springboard.swipeLeft(); Thread.sleep(forTimeInterval: 0.7)
        }
        guard found else {
            NSLog("TAPMATRIX placement: no gallery page %d for %@", page, galleryTitle)
            XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1); XCUIDevice.shared.press(.home); return false
        }
        let add = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Add Widget'")).firstMatch
        let tapped = add.exists   // read before the tap: the button goes with the gallery
        XCTAssertTrue(tapped, "No Add Widget button in the gallery for \(galleryTitle)")
        if tapped { add.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        let done = springboard.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        Render.shot("tapmatrix__placed__\(TapMatrix.slug(galleryTitle))", group: "tap-matrix", reached: "placed \(galleryTitle)",
                    shows: "the Home Screen after adding the widget", source: "SpringBoard")
        return tapped
    }
}
