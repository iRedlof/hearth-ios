import SwiftUI
import WidgetKit
import HearthKit

/// Separate injectable stores permit native fixture tests without changing the signed-in account.
struct CarReadingsRuntime: Sendable {
    let tickets: CarReadingsTicketStore?
    let state: HaStateStore?
    var request: (@Sendable () async throws -> String)?
    var reloadWidget: @MainActor @Sendable () -> String = {
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.car")
        return "Refresh requested. Return to your Home Screen and open the new widget reading."
    }
    #if DEBUG
    var probeReceipts: CarRouteProbeReceiptWriter? = nil
    #endif
    static var live: Self { Self(tickets: CarReadingsStore.store, state: HaConfigStore.store) }
    func context() -> HaStoreSnapshot? { try? state?.snapshot() }
}

@MainActor final class CarReadingsScreenModel: ObservableObject {
    @Published private(set) var session: CarReadingsRouteSession?
    @Published private(set) var openingTicket: CarReadingsTicket?
    @Published private(set) var unavailable: CarReadingsRouteStatus = .unavailable
    @Published private(set) var corruptedTicket = false
    @Published private(set) var feedback: String?
    @Published var showingTeslaFailure = false
    static let teslaFailureMessage = "Tesla couldn't be opened. Install the Tesla app, or open it from your Home Screen."
    private let request: CarReadingsRequest
    private let runtime: CarReadingsRuntime
    private var task: Task<Void, Never>?
    private var active = true

    init(request: CarReadingsRequest, runtime: CarReadingsRuntime) {
        self.request = request
        self.runtime = runtime
        if request.destination == .storageUnavailable { unavailable = .storageUnavailable }
    }

    var status: CarReadingsRouteStatus { session?.status ?? unavailable }
    var refreshing: Bool { session?.refreshing == true }
    var detail: CarDetailedReadings? { session.map { Self.detail($0.shownTicket) } }
    var unsavedWidgetReading: Bool { request.destination == .storageUnavailable }

    static func detail(_ ticket: CarReadingsTicket) -> CarDetailedReadings {
        CarDetailedReadings(origin: ticket.origin, cache: ticket.cache,
            error: ticket.error, setup: ticket.setup)
    }

    func load() {
        guard active else { return }
        if unsavedWidgetReading {
            unavailable = .storageUnavailable
            recordProbeLoad(outcome: "notRequested")
            return
        }
        guard session == nil else { return }
        guard let id = request.ticketID else { recordProbeLoad(outcome: "noTicket"); return }
        guard let tickets = runtime.tickets else {
            unavailable = .storageUnavailable
            recordProbeLoad(outcome: "storageUnavailable")
            return
        }
        do {
            switch try tickets.lookup(id) {
            case .available(let ticket):
                openingTicket = ticket
                session = CarReadingsRouteSession(ticket: ticket, context: runtime.context())
                recordProbeLoad(outcome: "available")
            case .expired:
                unavailable = .expired
                recordProbeLoad(outcome: "expired")
            case .missing:
                unavailable = .unavailable
                recordProbeLoad(outcome: "missing")
            }
        } catch {
            corruptedTicket = error is DecodingError
                || error is CarReadingsTicketError
                || (error as? CocoaError)?.code == .fileReadCorruptFile
            unavailable = .storageUnavailable
            recordProbeLoad(outcome: corruptedTicket ? "damaged" : "storageUnavailable")
        }
    }

    func revalidate() {
        guard active, session != nil else { return }
        session?.revalidate(context: runtime.context())
        #if DEBUG
        runtime.probeReceipts?.record(phase: "sceneActive", fields: [
            "requestID": request.id.uuidString, "routeStatus": status.rawValue,
            "openingTicketID": openingTicket?.id.uuidString ?? "none"])
        #endif
    }

    func refresh() {
        guard active, session != nil else { return }
        let current = runtime.context()
        session?.revalidate(context: current)
        guard let state = runtime.state, let context = current,
              let claim = session?.beginRefresh(context: context),
              let prefix = session?.shownTicket.origin.vehiclePrefix else { return }
        #if DEBUG
        runtime.probeReceipts?.record(phase: "refreshStarted", fields: [
            "requestID": request.id.uuidString, "openingTicketID": openingTicket?.id.uuidString ?? "none",
            "prefix": prefix])
        #endif
        feedback = nil
        task = Task {
            let envelope = await fetchOwnedCarRouteEnvelope(store: state, context: context,
                expectedVehiclePrefix: prefix, request: runtime.request)
            #if DEBUG
            runtime.probeReceipts?.record(phase: "transportCompleted", fields: [
                "requestID": request.id.uuidString, "action": "envelopeReturned",
                "controlledResult": active ? "screenActive" : "screenClosed",
                "cancelled": String(Task.isCancelled)])
            #endif
            guard active, !Task.isCancelled else { return }
            var candidate: CarReadingsTicket?
            var failure = envelope.result.error
            if envelope.origin.status != .obsolete && envelope.origin.status != .storageUnavailable {
                do {
                    let ticket = try CarReadingsTicket(envelope: envelope)
                    guard let tickets = runtime.tickets else { throw CarReadingsTicketError.invalid }
                    try tickets.save(ticket)
                    candidate = ticket
                } catch { failure = "The refreshed reading couldn't be saved. Try again." }
            }
            let accepted = session?.finishRefresh(claim: claim, ticket: candidate,
                context: runtime.context()) == true
            if accepted { feedback = nil }
            else if status == .current { feedback = failure ?? "Refresh did not replace this reading. Try again." }
            #if DEBUG
            var fields = ["requestID": request.id.uuidString, "accepted": String(accepted),
                          "action": "refreshSettled",
                          "ticketID": session?.shownTicket.id.uuidString ?? "none",
                          "openingTicketID": openingTicket?.id.uuidString ?? "none"]
            if let shown = session?.shownTicket {
                fields["ticketDigest"] = try? CarRouteProbeReceiptWriter.ticketDigest(shown)
            }
            runtime.probeReceipts?.record(phase: "transportCompleted", fields: fields)
            #endif
            task = nil
        }
    }

    func close() {
        #if DEBUG
        if active {
            runtime.probeReceipts?.record(phase: "screenClosed", fields: [
                "requestID": request.id.uuidString, "openingTicketID": openingTicket?.id.uuidString ?? "none"])
        }
        #endif
        active = false
        session?.close()
        task?.cancel()
        task = nil
    }

    func requestedWidgetRefresh() {
        guard active else { return }
        feedback = runtime.reloadWidget()
    }

    func externalResult(_ opened: Bool) {
        guard active else { return }
        #if DEBUG
        runtime.probeReceipts?.record(phase: "sceneActive", fields: [
            "requestID": request.id.uuidString, "action": "externalResult", "accepted": String(opened)])
        #endif
        revalidate()
        if !opened {
            feedback = Self.teslaFailureMessage
            showingTeslaFailure = true
        }
    }

    /// DEBUG observations never resolve a replacement ticket or read configuration.
    private func recordProbeLoad(outcome: String) {
        #if DEBUG
        guard let writer = runtime.probeReceipts else { return }
        var fields = ["requestID": request.id.uuidString, "lookupOutcome": outcome,
                      "ticketID": request.ticketID?.uuidString ?? "none",
                      "routeStatus": status.rawValue]
        if let ticket = openingTicket {
            fields["openingTicketID"] = ticket.id.uuidString
            fields["openingEntryID"] = ticket.entryID.uuidString
            fields["ticketDigest"] = try? CarRouteProbeReceiptWriter.ticketDigest(ticket)
            fields["prefix"] = ticket.origin.vehiclePrefix ?? "none"
            fields["scope"] = ticket.origin.requestScope ?? "none"
            fields["rawBattery"] = detail?.cohorts.first?.sections
                .flatMap(\.rows).first(where: { $0.id == "sensor.battery_level" })?.rawState ?? "none"
            fields["rawName"] = detail?.title ?? "none"
        }
        writer.record(phase: "screenLoaded", fields: fields)
        #endif
    }
}

struct CarReadingsScreen: View {
    @StateObject private var model: CarReadingsScreenModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    let onClose: () -> Void
    let onSettings: () -> Void
    let onReconnect: () -> Void

    init(request: CarReadingsRequest, runtime: CarReadingsRuntime = .live,
         onClose: @escaping () -> Void, onSettings: @escaping () -> Void,
         onReconnect: @escaping () -> Void) {
        _model = StateObject(wrappedValue: CarReadingsScreenModel(request: request, runtime: runtime))
        self.onClose = onClose
        self.onSettings = onSettings
        self.onReconnect = onReconnect
    }

    var body: some View {
        NavigationStack {
            HearthPage("Car readings") {
                if let detail = model.detail {
                    summary(detail)
                }
                if model.status != .current {
                    textGroup("Reading availability", availabilityMessage)
                }
                if let detail = model.detail, let error = detail.error {
                    textGroup("Read error", error)
                }
                if case .failure(let message, _) = model.session?.shownTicket.reply,
                   message != model.detail?.error {
                    textGroup("Home Assistant response", message)
                }
                actions
                if let feedback = model.feedback {
                    textGroup("Result", feedback)
                }
                if let detail = model.detail {
                    Image("CarPremium")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: Layout.carImageHeight)
                        .padding(.vertical, HearthMetrics.mediumPadding)
                        .background(HearthColor.card(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
                        .padding(.horizontal, HearthMetrics.groupInset)
                        .accessibilityHidden(true)
                    readingSources(detail)
                    readingSections(detail)
                }
                if let original = model.openingTicket, original.id != model.session?.shownTicket.id {
                    HearthGroup("Original widget record", dividerInset: HearthMetrics.rowSidePadding) {
                        HearthTextRow("Refresh shows a newer reading above. The widget's opening record is retained below.")
                        DisclosureGroup("Show original readings") {
                            originalRows(original)
                        }
                        .font(HearthFont.rowTitle.font)
                        .tint(HearthColor.ink(scheme))
                        .padding(.horizontal, HearthMetrics.rowSidePadding)
                        .padding(.vertical, HearthMetrics.mediumPadding)
                    }
                }
                HearthGroup("Connection") {
                    control("Home Assistant settings", symbol: "gearshape", hue: .blue, opens: true, action: leaveForSettings)
                }
            }
            .hearthCloseButton { model.close(); onClose() }
        }
        .presentationDetents([.large])
        .task { model.load() }
        .onChange(of: scenePhase) { if scenePhase == .active { model.revalidate() } }
        .onDisappear { model.close() }
        .alert("Couldn't open Tesla", isPresented: $model.showingTeslaFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Install Tesla or open it from your Home Screen.")
        }
    }

    private enum Layout {
        static let carImageHeight: CGFloat = 160
    }

    /// The car, what needs attention, and which reading this is.
    private func summary(_ detail: CarDetailedReadings) -> some View {
        VStack(spacing: HearthMetrics.labelSpacing) {
            HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                HearthValueRow(detail.title, value: detail.attention.title,
                               note: detail.attention.message.flatMap { $0 != detail.error ? $0 : nil })
            }
            HearthFootnote(model.openingTicket?.id == model.session?.shownTicket.id
                ? "The reading this widget opened." : "Refreshed reading. The original widget record is retained below.")
        }
    }

    private func textGroup(_ label: String, _ text: String) -> some View {
        HearthGroup(label) { HearthTextRow(text, tone: .ink) }
    }

    private var actions: some View {
        VStack(spacing: HearthMetrics.labelSpacing) {
            HearthGroup("Actions") {
                if model.status == .current {
                    control(model.refreshing ? "Refreshing…" : "Refresh", symbol: "arrow.clockwise", hue: .green) {
                        model.refresh()
                    }
                    .disabled(model.refreshing)
                    control("Open Tesla", symbol: "arrow.up.forward.app", hue: .red, opens: true) {
                        model.revalidate()
                        guard model.status == .current else { return }
                        openURL(URL(string: "tesla://")!) { model.externalResult($0) }
                    }
                } else {
                    control("Refresh widget", symbol: "arrow.clockwise", hue: .green) { model.requestedWidgetRefresh() }
                }
                if model.detail?.originStatus == .authenticationFailure {
                    control("Sign in again", symbol: "person.crop.circle", hue: .amber, opens: true) {
                        model.close(); onReconnect()
                    }
                } else if model.detail?.setup == true {
                    control("Connect Home Assistant", symbol: "house", hue: .blue, opens: true, action: leaveForSettings)
                }
            }
            HearthFootnote(model.status == .current
                ? "Opens the Tesla app. Check the selected vehicle there."
                : "Open the new reading from your Home Screen after the widget updates.")
        }
    }

    @ViewBuilder private func readingSections(_ detail: CarDetailedReadings) -> some View {
        ForEach(detail.cohorts) { cohort in
            ForEach(cohort.sections) { section in
                rowGroup(cohort.attribution == .historical ? "\(cohort.title) · \(section.title)" : section.title,
                         section.rows)
            }
        }
    }

    @ViewBuilder private func readingSources(_ detail: CarDetailedReadings) -> some View {
        VStack(spacing: HearthMetrics.labelSpacing) {
            rowGroup("Reading source", detail.sourceRows)
            HearthFootnote(detail.sourceNote)
        }
        ForEach(detail.cohorts) { cohort in
            rowGroup(cohort.title, cohort.sourceRows)
        }
    }

    private func rowGroup(_ label: String, _ rows: [CarDetailedReadingRow]) -> some View {
        HearthGroup(label, dividerInset: HearthMetrics.rowSidePadding) {
            ForEach(rows) { readingRow($0) }
        }
    }

    private func originalRows(_ ticket: CarReadingsTicket) -> some View {
        let detail = CarReadingsScreenModel.detail(ticket)
        return VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
            if let error = detail.error { originalNote(error) }
            if case .failure(let message, _) = ticket.reply, message != detail.error {
                originalNote(message)
            }
            ForEach(detail.sourceRows) { originalRow($0) }
            originalNote(detail.sourceNote)
            ForEach(detail.cohorts) { cohort in
                originalHeading("Original record · \(cohort.title)")
                ForEach(cohort.sourceRows) { originalRow($0) }
                ForEach(cohort.sections) { section in
                    originalHeading("Original record · \(cohort.title) · \(section.title)")
                    ForEach(section.rows) { originalRow($0) }
                }
            }
        }
        .padding(.top, HearthMetrics.mediumPadding)
    }

    private func originalHeading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(HearthFont.groupLabel.font)
            .foregroundStyle(HearthColor.sub(scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func originalNote(_ text: String) -> some View {
        Text(text)
            .font(HearthFont.subtitle.font)
            .foregroundStyle(HearthColor.sub(scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A reading inside the disclosure, which has the card's side padding already.
    private func originalRow(_ row: CarDetailedReadingRow) -> some View {
        readingRow(row).padding(.horizontal, -HearthMetrics.rowSidePadding)
    }

    private func readingRow(_ row: CarDetailedReadingRow) -> some View {
        HearthValueRow(row.label, value: row.value, note: row.note)
    }

    /// An action row: the app's icon tile and row title, with a chevron when it leaves this page.
    private func control(_ title: String, symbol: String, hue: TileHue, opens: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HearthRow(icon: symbol, hue: hue, title: title) {
                if opens { HearthChevron() }
            }
        }
        .buttonStyle(.plain)
    }

    private func leaveForSettings() { model.close(); onSettings() }

    private var recordDescription: String {
        model.openingTicket?.id == model.session?.shownTicket.id
            ? "These are the original widget readings." : "These are the readings from your last refresh."
    }

    private var availabilityMessage: String {
        switch model.status {
        case .current: ""
        case .explanationOnly: "This widget had no identified vehicle. Connect or check Home Assistant, then refresh the widget and open its new reading."
        case .configurationChanged: "The Home Assistant connection or widget vehicle changed. \(recordDescription) Refresh and Open Tesla are unavailable for this old route."
        case .targetUnavailable: "The current widget vehicle can't be verified. \(recordDescription) Refresh the widget and open its new reading."
        case .storageUnavailable:
            if model.unsavedWidgetReading {
                "This widget reading couldn't be saved. Refresh the widget, then open its new reading."
            } else if model.corruptedTicket {
                "This saved widget reading is damaged or unsupported. Refresh the widget and open its new reading."
            } else {
                "The shared settings or readings couldn't be read. Reopen Hearth and check Home Assistant settings."
            }
        case .expired: "This widget reading has expired. Refresh the widget and open its new reading."
        case .unavailable: "This widget reading is no longer available. Refresh the widget and open its new reading."
        case .superseded: "This read was superseded. Refresh the widget and open its new reading."
        }
    }
}
