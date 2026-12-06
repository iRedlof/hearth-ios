import Testing
@testable import HearthKit

/// The single front-door row gives way without "…": "since" first, then the key, then the name's size.
@Suite("Alarm single door row fallback")
struct AlarmDoorRowFitTests {
    @Test("Short of width: the since line goes first, then the key narrows, then the name steps down")
    func sinceThenKeyThenName() {
        let fits = alarmDoorRowFits(detailDroppable: true)
        #expect(fits.first == AlarmDoorRowFit(showsDetail: true, narrowKey: false, nameScale: 1))
        // "since" is set smaller where that fits it whole, else dropped, before the key or the name change.
        #expect(fits[1] == AlarmDoorRowFit(showsDetail: true, detailScale: AlarmDoorRowFitMetrics.detailShrink,
                                           narrowKey: false, nameScale: 1))
        #expect(fits[2] == AlarmDoorRowFit(showsDetail: false, narrowKey: false, nameScale: 1))
        #expect(fits[3] == AlarmDoorRowFit(showsDetail: false, narrowKey: true, nameScale: 1))
        // Every later layout keeps "since" dropped and the key narrow, and only shrinks the name.
        let later = fits.dropFirst(3)
        #expect(later.allSatisfy { !$0.showsDetail && $0.narrowKey })
        #expect(later.map(\.nameScale) == AlarmDoorRowFitMetrics.nameScales)
    }

    @Test("The name only ever steps down in size, and never below the caption's size")
    func nameShrinksMonotonically() {
        let scales = alarmDoorRowFits(detailDroppable: true).map(\.nameScale)
        #expect(zip(scales, scales.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(scales.min()! * 13 >= 11 - 1e-9)
    }

    @Test("The way to fix a missing door is kept: only the key and the name give way")
    func fixLineIsKept() {
        let fits = alarmDoorRowFits(detailDroppable: false)
        #expect(fits.allSatisfy { $0.showsDetail && $0.detailScale == 1 })
        #expect(fits.first?.narrowKey == false)
        #expect(fits.dropFirst().allSatisfy { $0.narrowKey })
        #expect(Set(fits).count == fits.count)
    }

    @Test("The narrow key's label is one size down: footnote for group label")
    func narrowKeyLabel() {
        #expect(abs(AlarmDoorRowFitMetrics.narrowKeyLabelScale * HearthFont.groupLabel.pointSize() - HearthFont.footnote.pointSize()) < 1e-9)
        #expect(AlarmDoorRowFitMetrics.narrowKeyPadding < AlarmDoorRowsMetrics.buttonHorizontalPadding)
    }
}
