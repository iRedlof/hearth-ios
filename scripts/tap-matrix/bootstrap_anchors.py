#!/usr/bin/env python3
"""Writes docs/tap-matrix/anchors.json from explicit rules (review the diff; never auto-accept a
new anchor). A rule is (substring of the anchor, [row ids]); the first matching rule wins. An anchor
no rule matches is left out, so coverage.py fails on it: a human maps it. Run: python3 -I …"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); REPO = os.path.join(HERE, "..", "..")
sys.path.insert(0, HERE)
import coverage

CPW_STEP = ["CPW-02A-NOTYET", "CPW-02A-LEAVE", "CPW-11-NOTYET", "CPW-11-ACCEPT", "CPW-12-ACCEPT", "CPW-12-NOTYET",
            "CPW-14-RETRY", "CPW-14-NOTYET", "CPW-15-RETRY", "CPW-15-NOTYET", "CPW-16-NOTYET", "CPW-16-10",
            "CPW-16-30", "CPW-16-60", "CPW-17-NOTYET", "CPW-17-LEAVE"]
LA_STEP = ["LA-02A-NOTYET", "LA-02A-LEAVE", "LA-11-NOTYET", "LA-11-ACCEPT", "LA-11-EARLY", "LA-12-ACCEPT",
           "LA-12-NOTYET", "LA-14-RETRY", "LA-14-NOTYET", "LA-15-RETRY", "LA-15-NOTYET", "LA-16-NOTYET", "LA-16-10",
           "LA-16-30", "LA-16-60", "LA-17-NOTYET", "LA-17-LEAVE"]
CPW_ASK = ["CPW-01-LEAVE", "CPW-02-LEAVE", "CPW-03-LEAVE", "CPW-04-ACCEPT", "CPW-04-SNOOZE", "CPW-05-ACCEPT",
           "CPW-05-SNOOZE", "CPW-07-ACCEPT", "CPW-07-LEAVE", "CPW-08-ACCEPT", "CPW-08-SECOND", "CPW-10-SNOOZE",
           "CPW-18-LEAVE", "CPW-19-REJOIN", "CPW-19-LEAVE", "CPW-20-SNOOZE", "CPW-23-STOP"]
CPW_OPEN = ["CPW-18-OPEN", "CPW-20-OPEN", "CPW-27-OPEN", "CPW-28-OPEN", "CPW-X-LAPSED-OPEN", "CPW-X-CANSTOPFALSE"]
LA_ASK = ["LA-01-LEAVE", "LA-04-ACCEPT", "LA-04-SNOOZE", "LA-07-LEAVE", "LA-10-SNOOZE", "LA-18-LEAVE",
          "LA-19-LEAVE", "LA-20-SNOOZE", "LA-08-SECOND"]
LA_OPEN = ["LA-18-OPEN", "LA-20-OPEN", "LA-27-OPEN", "LA-X-LAPSED-OPEN", "LA-X-CANSTOPFALSE", "LA-X-PROMPTUP", "LA-23-OPEN"]
RULES = [
    # --- the one card (widget + Live Activity) ---
    ("CpLiveIslandViews.swift::CpLiveIslandKey.body::hit-shape", ["DI-X-EDGE"]),
    ("CpCard/CpCardParts.swift::CpLiveAutoPill.body::hit-shape", ["CPW-ALL-RAIL", "CPW-ALL-EDGE", "LA-ALL-EDGE"]),
    ("WidgetGalleryView.swift::", ["APP-GALLERY", "W-ALL-EDGE"]),
    ("::hit-shape::", ["W-ALL-EDGE"]),
    ("CpCardView.swift::CpCardView.refresh::invalidatable-label", ["CPW-ALL-REFRESH"]),
    ("BeaconFreshness.swift::BeaconFreshness.refreshLabel::invalidatable-label", ["W-ALL-REFRESH", "CPB-ALL-REFRESH"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.question::invalidatable-label", ["CPB-STEP-TEXT", "CPB-STEP-LOADING", "CPB-JOINSTEP-JOIN", "CPB-JOINSTEP-AUTORUN"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.eyebrow::invalidatable-label", ["CPB-STEP-TEXT", "CPB-STEP-LOADING", "CPB-JOINSTEP-JOIN", "CPB-JOINSTEP-AUTORUN"]),
    ("Panels/LightsTile.swift::LightsTile.body::invalidatable-label", ["W-LIGHTS-TILE-PENDING"]),
    ("CpCardView.swift::CpCardView.refresh::", ["CPW-ALL-REFRESH", "CPW-ALL-DOT"]),
    ("CpCardView.swift::CpCardView.keyRow::key-face", ["CPW-ALL-WORKING", "CPW-13-WORKING", "LA-ALL-WORKING"]),
    ("CpCardKeyButton.body::button-intent::CpLiveConfirmOpenIntent", LA_ASK),
    ("CpCardKeyButton.body::button-intent::CpConfirmAnswerIntent#2", CPW_STEP),
    ("CpCardKeyButton.body::button-intent::CpConfirmAnswerIntent", LA_STEP),
    ("CpCardKeyButton.body::button-intent::CpLiveConfirmCancelIntent", ["LA-02A-NOTYET", "LA-11-NOTYET", "LA-14-NOTYET", "LA-16-NOTYET", "LA-17-NOTYET"]),
    ("CpCardKeyButton.body::link::cpExcludedChargersLink", ["CPB-ZERO-STEP"]),
    ("CpCardKeyButton.body::button-intent::CpConfirmWidgetAnswerIntent", CPW_STEP),
    ("CpCardKeyButton.body::button-intent::CpConfirmCancelIntent", ["CPW-02A-NOTYET", "CPW-11-NOTYET", "CPW-14-NOTYET", "CPW-16-NOTYET", "CPW-17-NOTYET"]),
    ("CpCardKeyButton.body::link::URL(string: \"chargepoint://\")!", LA_OPEN + ["DL-CPOPEN"]),
    ("CpCardKeyButton.body::link::cpDetailsLink", ["LA-19-REJOIN", "LA-21-KEEP", "LA-21-DONE", "LA-23-STOP", "LA-X-LAPSED-SIGNIN", "DI-X-KEYS"]),
    ("CpCardKeyButton.body::button-intent::CpWidgetRefreshIntent", ["LA-X-OFFERNODEADLINE"]),
    ("CpCardKeyButton.body::bare-label", ["LA-ALL-INERT"]),
    ("CpCardKeyButton.routed::button-intent::CpConfirmOpenIntent", CPW_ASK),
    ("CpCardKeyButton.routed::button-intent::CpCommandIntent", ["CPW-21-KEEP", "CPW-22-KEEP", "CPW-21-DONE", "CPW-22-DONE"]),
    ("CpCardKeyButton.routed::link::URL(string: \"chargepoint://\")!", CPW_OPEN + ["DL-CPOPEN"]),
    ("CpCardKeyButton.routed::button-intent::CpWidgetRefreshIntent", ["CPW-X-OFFERNODEADLINE-CHECK"]),
    ("CpCardKeyButton.routed::button-intent::CpSetupIntent", ["CPB-SIGNEDOUT-PHONE", "CPB-SETUP", "DL-CPSETUP"]),
    ("CpCardKeyButton.routed::link::cpBrainPageLink", ["CPW-X-LAPSED-SIGNIN", "DL-BRAIN"]),
    ("CpCardKeyButton.routed::link::cpHearthHomeLink", ["CPB-HASIGNIN", "DL-HOME"]),
    ("CpCardKeyButton.routed::link::cpExcludedChargersLink", ["CPB-ZERO", "DL-EXCLUDED"]),
    ("CpCardKeyButton.routed::bare-label", ["CPW-ALL-OFFKEY"]),
    # --- the Beacon card and its steps ---
    ("CpBeaconView.swift::CpBeaconView.routed::button-intent::CpConfirmOpenIntent", ["CPB-IDLE-JOIN", "CPB-IDLE-JOINAUTO", "CPB-IDLE-PILL", "CPB-SOON-JOIN", "CPB-PAUSED-PILL", "CPB-RUN-PILL"]),
    ("CpBeaconView.swift::CpBeaconView.routed::button-intent::CpCommandIntent", ["CPW-21-KEEP", "CPW-21-DONE"]),
    ("CpBeaconView.swift::CpBeaconView.routed::link::URL", ["CPB-UNREACH", "CPB-NOTALLOWED", "CPB-UPDATE", "CPB-WAITING", "CPB-CHECKING", "DL-CPOPEN"]),
    ("CpBeaconView.swift::CpBeaconView.routed::button-intent::CpWidgetRefreshIntent", ["CPB-ALL-REFRESH"]),
    ("CpBeaconView.swift::CpBeaconView.routed::button-intent::CpSetupIntent", ["CPB-SIGNEDOUT-PHONE", "CPB-SIGNEDOUT-PILL", "CPB-SETUP"]),
    ("CpBeaconView.swift::CpBeaconView.routed::link::cpBrainPageLink", ["CPB-SIGNEDOUT", "CPB-SIGNEDOUT-PILL", "CPB-SETUP", "DL-BRAIN"]),
    ("CpBeaconView.swift::CpBeaconView.routed::link::cpHearthHomeLink", ["CPB-HASIGNIN", "CPB-NOTLINKED", "DL-HOME"]),
    ("CpBeaconView.swift::CpBeaconView.routed::link::cpExcludedChargersLink", ["CPB-ZERO", "DL-EXCLUDED"]),
    ("CpBeaconView.swift::CpBeaconView.routed::bare-label", ["CPB-ALL-TEXT", "CPW-ALL-OFFKEY"]),
    ("CpBeaconView.swift::CpBeaconView.openKey", ["CPB-IDLE-OPEN", "DL-CPOPEN"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::button-intent::CpConfirmWidgetAnswerIntent#2", ["CPB-STEP-FAILED"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::button-intent::CpConfirmWidgetAnswerIntent#3", ["CPB-JOINSTEP-AUTORUN", "CPB-JOINSTEP-JOIN", "CPB-AUTOSTEP-GO"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::button-intent::CpConfirmWidgetAnswerIntent", ["CPB-STEP-LOADING"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::link::cpExcludedChargersLink", ["CPB-ZERO-STEP"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::button-intent::CpConfirmAnswerIntent", ["CPB-JOINSTEP-AUTORUN", "CPB-JOINSTEP-JOIN", "CPB-AUTOSTEP-GO"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::button-intent::CpConfirmCancelIntent", ["CPB-JOINSTEP-CANCEL", "CPB-AUTOSTEP-CANCEL", "CPB-STEP-FAILED"]),
    ("CpConfirmStepView.swift::CpConfirmStepView.key::key-face", ["CPB-STEP-LOADING"]),
    ("CpConfirmStepView.swift::CpConfirmStepKey.body::key-face", ["CPB-JOINSTEP-AUTORUN", "CPB-STEP-LOADING"]),
    # --- the island ---
    ("CpLiveIslandViews.swift::CpLiveIslandCardKeys.body::key-face::CpLiveIslandKey#2", ["DI-X-KEYS"]),
    ("CpLiveIslandViews.swift::CpLiveIslandCardKeys.body::key-face", ["DI-X-WORKING"]),
    # --- the legacy Live Activity key row (unused: no caller constructs CpLiveKeyRow) ---
    ("CpLiveLockScreenView.swift::CpLiveKeyRow.", ["LA-ALL-INERT"]),
    # --- whole-card URLs ---
    ("HearthWidgets/HearthWidgetBundle.swift::ChargePointWidget.body::widget-url", ["CPW-ALL-SITE", "CPW-ALL-STAMP", "CPW-ALL-TRACKER", "CPW-ALL-RAIL", "CPW-ALL-BODY", "CPW-ALL-CAPTION", "CPW-ALL-BLANK", "CPB-ALL-TEXT", "CPB-ALL-BLANK", "CPB-PLACEHOLDER", "CPB-STEP-TEXT", "DL-DETAILS"]),
    ("HearthWidgets/CpLiveActivityWidget.swift::CpLiveActivityWidget.body::widget-url::cpDetailsLink#2", ["DI-X-ALL-TEXT", "DI-X-ALL-BLANK", "DI-X-INLINE", "DI-X-CHARGING", "DI-C-TAP", "DL-DETAILS"]),
    ("HearthWidgets/CpLiveActivityWidget.swift::CpLiveActivityWidget.body::widget-url::cpDetailsLink", ["LA-ALL-TEXT", "LA-ALL-BLANK", "DL-DETAILS"]),
    ("HearthWidgets/HearthWidgetBundle.swift::ThermostatBeaconEntryView.body::widget-url", ["W-THERMO-BLANK", "W-THERMO-REFRESH-NOORIGIN", "DL-THERMO"]),
    ("HearthWidgets/HearthWidgetBundle.swift::CompactThermostatEntryView.body::widget-url", ["W-THERMO-BLANK", "W-THERMO-LITKEY", "W-THERMO-LOCKRECT", "W-THERMO-LOCKCIRC", "DL-THERMO"]),
    # --- shared widget parts ---
    ("BeaconFreshness.swift::BeaconFreshness.body::button-intent::CpWidgetRefreshIntent", ["CPB-ALL-REFRESH"]),
    ("BeaconFreshness.swift::BeaconFreshness.body::button-intent::WidgetRefreshIntent", ["W-ALL-REFRESH"]),
    ("Panels/BeaconPanelMore.swift", ["W-ALL-MORE"]),
    ("Panels/BeaconPanelPrompt.swift::BeaconPanelPrompt.body", ["W-ALL-SETUP"]),
    ("Panels/BeaconPanelPrompt.swift::BeaconPanelPrompt.key::key-face", ["W-ALL-SETUP", "W-ALL-TAPTO"]),
    ("Panels/BeaconTilePanelView.swift", ["W-FAV-TILE", "W-QUICK-TILE", "W-TILE-MOVED", "W-TILE-UNAVAIL"]),
    ("Panels/LightsHeader.swift", ["W-LIGHTS-TITLE", "DL-LIGHTS"]),
    ("Panels/LightsPagedPanelView.swift", ["W-LIGHTS-TILE", "W-LIGHTS-TILE-PENDING"]),
    ("Panels/LightsPager.swift", ["W-LIGHTS-PAGE", "W-ALL-DISABLED"]),
    # --- Car ---
    ("CarBeaconView.swift::CarBeaconView.openTesla::button-intent::HaSetupIntent", ["W-ALL-SETUP", "W-CAR-SETTINGS"]),
    ("CarBeaconView.swift::CarBeaconView.openTesla::link", ["W-CAR-TESLA", "DL-TESLA"]),
    ("CarBeaconView.swift::CarBeaconView.actionLabel::key-face", ["W-CAR-TESLA", "W-ALL-SETUP"]),
    ("CarBeaconView.swift::CarWidgetPresentation.body::widget-url", ["W-CAR-BLANK", "DL-CAR"]),
    ("CarBeaconView.swift::CarReadableSummary.navigation::link", ["W-CAR-XXXL", "W-CAR-XXXL-REFRESH", "DL-CAR"]),
    # --- Alarm, doors, garage ---
    ("AlarmBeaconView.swift::AlarmBeaconView.recoveryKey", ["W-ALL-SETUP"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.checkAgainKey", ["W-ALARM-CHECK"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.doorRow", ["W-ALARM-NODOOR"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.doorControl", ["W-ALL-SETUP"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.heldDoorKey::button-intent::LockCheckAgainIntent", ["W-LOCK-CHECK"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.heldDoorKey", ["W-LOCK-RETRY"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.doorButton::button-intent::AlarmGatedIntent", ["W-LOCK-UNLOCK"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.doorButton::button-intent::AlarmControlIntent", ["W-LOCK-LOCK"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.actionsRow::button-intent::WidgetRefreshIntent", ["W-ALARM-CHECK"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.actionsRow::button-intent::AlarmGatedIntent", ["W-ALARM-DISARM", "W-ALARM-RETRY"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.actionsRow::button-intent::AlarmControlIntent", ["W-ALARM-ARM", "W-ALARM-RETRY"]),
    ("AlarmBeaconView.swift::AlarmBeaconView.actionLabel::key-face", ["W-ALL-WORKING"]),
    ("AlarmGarageRowView.swift::AlarmGarageRowView.control::button-intent::DoorCheckAgainIntent", ["W-GARAGE-CHECK"]),
    ("AlarmGarageRowView.swift::AlarmGarageRowView.control::button-intent::DoorCloseIntent", ["W-GARAGE-CLOSE"]),
    ("AlarmGarageRowView.swift::AlarmGarageRowView.control::button-intent::DoorActionIntent", ["W-GARAGE-OPEN", "W-GARAGE-STOP"]),
    ("AlarmGarageRowView.swift::AlarmGarageRowView.control::button-intent::HaSetupIntent", ["W-ALL-SETUP"]),
    # --- Thermostat ---
    ("ThermostatBeaconView.swift::ThermostatBeaconView.ordinaryControlRow", ["W-THERMO-RESUME"]),
    ("ThermostatBeaconView.swift::ThermostatBeaconView.pickerButton::button-intent::ClimateInlinePickerIntent", ["W-THERMO-PICK"]),
    ("ThermostatBeaconView.swift::ThermostatBeaconView.pickerButton::button-intent::ClimatePickerIntent", ["APP-THERMO"]),
    ("ThermostatBeaconView.swift::ThermostatBeaconView.choiceRow", ["W-THERMO-CHOICE"]),
    ("ThermostatBeaconView.swift::ThermostatBeaconView.recoveryKey", ["W-ALL-SETUP"]),
    ("ThermostatBeaconView.swift::ThermostatBeaconView.setpointRow", ["W-THERMO-STEP", "W-ALL-DISABLED"]),
    ("ThermostatBeaconView.swift::ThermostatFocusedCard.", ["W-THERMO-XXXL", "DL-THERMO"]),
    ("CompactThermostat/CompactThermostatParts.swift::CtKey.body", ["W-THERMO-STEP", "W-THERMO-MODEKEY", "W-THERMO-LITKEY"]),
]
WIDGETS = {
    "CarWidget": {"families": ["systemMedium"], "rows": ["W-CAR-BLANK", "W-ALL-REFRESH", "W-ALL-PLACEHOLDER"]},
    "AlarmWidget": {"families": ["systemMedium"], "rows": ["W-ALL-BLANK", "W-ALL-REFRESH", "W-ALL-PLACEHOLDER"]},
    "ThermostatWidget": {"families": ["systemMedium", "systemSmall", "accessoryRectangular", "accessoryCircular"],
                         "rows": ["W-THERMO-BLANK", "W-THERMO-LOCKRECT", "W-THERMO-LOCKCIRC", "W-ALL-PLACEHOLDER"]},
    "ChargePointWidget": {"families": ["systemMedium"], "rows": ["CPW-ALL-BLANK", "CPB-ALL-BLANK", "CPB-PLACEHOLDER"]},
    "BatteryWidget": {"families": ["systemMedium"], "rows": ["W-ALL-BLANK", "W-BATTERY-ROWS", "W-ALL-PLACEHOLDER"]},
    "ActivityWidget": {"families": ["systemMedium", "systemLarge"], "rows": ["W-ALL-BLANK", "W-ACTIVITY-ROWS", "W-ALL-PLACEHOLDER"]},
    "LightsWidget": {"families": ["systemMedium", "systemLarge"], "rows": ["W-ALL-BLANK", "W-LIGHTS-TILE", "W-ALL-PLACEHOLDER"]},
    "QuickWidget": {"families": ["systemMedium"], "rows": ["W-ALL-BLANK", "W-QUICK-TILE", "W-ALL-PLACEHOLDER"]},
    "FavouritesWidget": {"families": ["systemMedium", "systemLarge"], "rows": ["W-ALL-BLANK", "W-FAV-TILE", "W-ALL-PLACEHOLDER"]},
    "CpLiveActivityWidget": {"families": ["activity"], "rows": ["LA-ALL-BLANK", "DI-X-ALL-BLANK", "DI-C-TAP"]},
    "ReadableConceptWidget": {"families": ["systemMedium"], "rows": ["W-DBG-READABLE"], "debugOnly": True},
    "CarReadingsRouteProbeWidget": {"families": ["systemMedium"], "rows": ["W-DBG-CARPROBE"], "debugOnly": True},
}


def main():
    found = coverage.scan(REPO)
    anchors, unmatched = {}, []
    for a in found:
        for needle, rows in RULES:
            if needle in a["anchor"]:
                anchors[a["anchor"]] = rows
                break
        else:
            unmatched.append(a["anchor"])
    out = {"note": "Every tappable element -> its intent-table rows. Written by bootstrap_anchors.py "
                   "from reviewed rules; coverage.py fails on any element missing here.",
           "anchors": dict(sorted(anchors.items())),
           "stages": sorted(coverage.stage_ids(REPO)),
           "widgets": WIDGETS}
    path = os.path.join(REPO, "docs", "tap-matrix", "anchors.json")
    with open(path, "w") as f:
        json.dump(out, f, indent=1, sort_keys=False); f.write("\n")
    print(f"wrote {len(anchors)} anchors; unmatched: {len(unmatched)}")
    for u in unmatched:
        print("  UNMATCHED", u)


if __name__ == "__main__":
    main()
