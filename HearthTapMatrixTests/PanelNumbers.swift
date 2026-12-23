/// `HearthKit`'s `PanelLayout`, only its numbers: the app's own planners of the touch areas (`KeyTouchArea.swift`,
/// `AlarmDoorRowsLayout.swift`) are compiled into this bundle and count with them, and the file they are in needs the
/// whole of HearthKit. scripts/tap-matrix/test_cases.sh fails when one differs from the app's.
public enum PanelLayout {
    public static let bodyTopPadding = 9.0
    public static let bodyBottomPadding = 6.0
    public static let sectionGap = 5.0
    public static let middlePadding = 8.0
    public static let keyHeight = 34.0
    public static let reloadButtonSize = 26.0
}
