import SwiftUI
import HearthKit

/// "☁ 47°  Cloudy": the word only as far as it fits `width`; nothing when even the reading does not.
struct CtOutside: View {
    let outside: CompactOutsideText
    let width: CGFloat
    let k: CtScale
    let look: CtLook
    /// Medium: "Cloudy outside" when it fits.
    var long = false

    /// The glyph and the reading, without the word: what the header keeps for it.
    static func least(_ outside: CompactOutsideText, k: CtScale) -> CGFloat {
        k.pt(14) + k.pt(4) + CtType.width(outside.value, k.type(13), .bold)
    }

    var body: some View {
        let glyph = k.pt(14)
        let valueSize = k.type(13)
        let wordSize = k.type(12)
        let base = Self.least(outside, k: k) + k.pt(4)
        let candidates = long ? ["\(outside.word) outside", outside.word] : [outside.word]
        let word = candidates.first { base + CtType.width($0, wordSize, .regular) <= width }
        if base - k.pt(4) <= width {
            HStack(spacing: k.pt(4)) {
                Image(systemName: outside.glyph).font(.system(size: glyph * 0.86)).foregroundStyle(look.soft)
                CtText(outside.value, valueSize, .bold, look.ink)
                if let word { CtText(word, wordSize, .regular, look.soft) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Outside \(outside.value), \(outside.word)")
        }
    }
}

/// The status: the mode glyph and "Heating" / "Auto · Idle" / the command's progress, in the mode tone.
struct CtStatusLine: View {
    let status: CompactStatus
    let fit: CtFit
    let k: CtScale
    let look: CtLook

    /// The glyph and its gap, before the word.
    static func lead(_ status: CompactStatus, k: CtScale) -> CGFloat {
        status.glyph == nil ? 0 : k.pt(12) + k.pt(3)
    }

    /// The word's size so the whole line is at most `width` wide.
    static func fit(_ status: CompactStatus, k: CtScale, width: CGFloat) -> CtFit {
        CtType.fit(status.word, maximum: k.type(12), width: width - lead(status, k: k), .medium)
    }

    static func width(_ status: CompactStatus, k: CtScale, fit: CtFit) -> CGFloat {
        lead(status, k: k) + CtType.width(status.word, fit.size, .medium)
    }

    var body: some View {
        let ink = look.text(status.tone)
        HStack(spacing: k.pt(3)) {
            if let glyph = status.glyph {
                // The word beside it says it all: VoiceOver reads "Auto · Idle", never the sign's own name.
                Image(systemName: glyph).font(.system(size: k.pt(11.5), weight: .semibold)).foregroundStyle(ink)
                    .accessibilityHidden(true)
            }
            CtText(status.word, fit, .medium, ink)
        }
        .accessibilityElement(children: .combine)
    }
}

/// How the two rooms are labelled in the space they have: each by its label, else that room by its
/// short label, else the short labels shrunk (cut at the type floor). Measured once per layout.
struct CtRoomLayout {
    let names: [String]
    let nameFit: CtFit
    let valueSize: CGFloat
    let width: CGFloat

    static func fitting(_ rooms: [CompactRoom], nameSize: CGFloat, valueSize: CGFloat, gap: CGFloat,
                        maxWidth: CGFloat) -> CtRoomLayout {
        guard !rooms.isEmpty else { return CtRoomLayout(names: [], nameFit: CtFit(size: nameSize, truncates: false),
                                                        valueSize: valueSize, width: 0) }
        let values = rooms.map { CtType.width($0.value, valueSize, .bold) }.max() ?? 0
        func widest(_ names: [String], _ size: CGFloat) -> CGFloat {
            names.map { CtType.width($0, size, .medium) }.max() ?? 0
        }
        // Only a room whose label does not fit takes its short label ("Downstairs Living Room" →
        // "Downstairs"), so "Upstairs" stays whole beside it.
        let room = maxWidth - gap - values
        let names = rooms.map { CtType.width($0.label, nameSize, .medium) <= room ? $0.label : $0.short }
        let width = widest(names, nameSize) + gap + values
        if width <= maxWidth {
            return CtRoomLayout(names: names, nameFit: CtFit(size: nameSize, truncates: false),
                                valueSize: valueSize, width: width)
        }
        let shorts = rooms.map(\.short)
        let size = CtType.scaled(nameSize, measured: widest(shorts, nameSize), width: room)
        let fit = size >= min(CtScale.typeFloor, nameSize) ? CtFit(size: size, truncates: false)
                                                           : CtFit(size: min(CtScale.typeFloor, nameSize), truncates: true)
        return CtRoomLayout(names: shorts, nameFit: fit, valueSize: valueSize,
                            width: fit.truncates ? max(0, maxWidth) : widest(shorts, fit.size) + gap + values)
    }
}

/// The two rooms, one per line: the name, then its reading at the line's end (or right after the
/// name when `trailing` is false).
struct CtRoomLines: View {
    let rooms: [CompactRoom]
    let layout: CtRoomLayout
    let height: CGFloat
    let look: CtLook
    var trailing = true

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(zip(rooms, layout.names).enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 4) {
                    if !trailing { Spacer(minLength: 0) }
                    CtText(pair.1, layout.nameFit, .medium, look.soft).ctName()
                    if trailing { Spacer(minLength: 4) }
                    CtText(pair.0.value, layout.valueSize, .bold, look.ink)
                }
                .frame(width: layout.width, height: height / CGFloat(max(1, rooms.count)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(pair.0.label) \(pair.0.value)")
            }
        }
        .frame(width: layout.width, height: height)
    }
}
