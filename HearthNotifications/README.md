# HearthNotifications (not built)

The Notification Service Extension that writes each Hearth Brain alert's `brainState` to the
ChargePoint widget's App Group cache and reloads the widget (`CpBrainPushedState`, brain 0.3.2).

It is excluded from the build (no target in `project.yml`, no check in `ios-release.yml`):
TestFlight signing could not make its provisioning profile.

**Re-enable after `group.com.rohit.hearth` is associated to `com.rohit.hearth.notifications` in the
developer portal** (the App ID exists, with App Groups on): restore the `HearthNotifications` target
and the app's `- target: HearthNotifications` dependency in `project.yml` (as in #147), and the
`HearthNotifications.appex` App Group check in `.github/workflows/ios-release.yml`.

Until then, iOS 26+ gets the widget update from the WidgetKit push handler in `HearthWidgets`; the
brain still sends `brainState` in alerts, which the app ignores without this extension.
