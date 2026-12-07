import Testing
@testable import HearthKit

/// The single front-door row gives way without "…": the third line first, then the key, then the name's size.
@Suite("Alarm single door row fallback")
struct AlarmDoorRowFitTests {
    private typealias Metrics = AlarmDoorRowFitMetrics

    @Test("Short of room: since goes smaller, then is dropped, then the key narrows, then the name steps down")
    func sinceThenKeyThenName() {
        let fits = alarmDoorRowFits(detail: .since)
        #expect(fits[0] == AlarmDoorRowFit(showsDetail: true, narrowKey: false, nameScale: 1))
        #expect(fits[1] == AlarmDoorRowFit(showsDetail: true, detailScale: Metrics.detailShrink, narrowKey: false, nameScale: 1))
        #expect(fits[2] == AlarmDoorRowFit(showsDetail: false, narrowKey: false, nameScale: 1))
        #expect(fits[3] == AlarmDoorRowFit(showsDetail: false, narrowKey: true, nameScale: 1))
        // Every later layout keeps "since" dropped and the key narrow, and only shrinks the name.
        let later = fits.dropFirst(3)
        #expect(later.allSatisfy { !$0.showsDetail && $0.narrowKey })
        #expect(later.map(\.nameScale) == Metrics.nameScales)
        // "since" never wraps.
        #expect(!fits.contains { $0.detailWrapped })
    }

    @Test("A missing door's fix: one line, smaller, two lines, and only then dropped")
    func fixLineWrapsBeforeDropping() {
        let fits = alarmDoorRowFits(detail: .fix)
        #expect(fits[0] == AlarmDoorRowFit(showsDetail: true, narrowKey: false, nameScale: 1))
        #expect(fits[1] == AlarmDoorRowFit(showsDetail: true, detailScale: Metrics.detailShrink, narrowKey: false, nameScale: 1))
        #expect(fits[2] == AlarmDoorRowFit(showsDetail: true, detailWrapped: true, narrowKey: false, nameScale: 1))
        #expect(fits[3] == AlarmDoorRowFit(showsDetail: false, narrowKey: false, nameScale: 1))
        #expect(fits.dropFirst(4).allSatisfy { !$0.showsDetail && $0.narrowKey })
    }

    @Test("The fix line's kind follows the snapshot: missing door, since time, or none")
    func detailKind() {
        var snapshot = AlarmSnapshot.sample
        snapshot.doorSince = nil
        #expect(snapshot.doorDetailKind == .none)
        snapshot.doorSince = "since 8:36 AM"
        #expect(snapshot.doorDetailKind == .since)
        snapshot.doorError = "Not found: check the entity"
        #expect(snapshot.doorDetailKind == .fix)
    }

    @Test("Wrapping splits at the word that balances the two lines")
    func wrapsAtWord() {
        #expect(alarmDoorDetailWrapped("Pick another in Settings")! == ("Pick another", "in Settings"))
        #expect(alarmDoorDetailWrapped("Settings") == nil)
    }

    @Test("The name only ever steps down in size, and never below the caption's size")
    func nameShrinksMonotonically() {
        let scales = alarmDoorRowFits(detail: .since).map(\.nameScale)
        #expect(zip(scales, scales.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(scales.min()! * 13 >= 11 - 1e-9)
    }

    @Test("Without a third line only the key and the name give way")
    func noThirdLine() {
        let fits = alarmDoorRowFits(detail: .none)
        #expect(fits.first?.narrowKey == false)
        #expect(fits.dropFirst().allSatisfy { $0.narrowKey })
        #expect(Set(fits).count == fits.count)
    }

    @Test("The narrow key's label is one size down: footnote for group label")
    func narrowKeyLabel() {
        #expect(abs(Metrics.narrowKeyLabelScale * HearthFont.groupLabel.pointSize() - HearthFont.footnote.pointSize()) < 1e-9)
        #expect(Metrics.narrowKeyPadding < AlarmDoorRowsMetrics.buttonHorizontalPadding)
    }
}
