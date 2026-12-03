# Critical Alerts

The iOS app target includes the Apple-approved Critical Alerts entitlement for
`it.letscode.touge-dash`. After the user grants Critical Alerts permission,
confirmed critical engine alerts use the system critical sound. With that
permission disabled, they use Time Sensitive notifications. The companion
Watch uses its existing notification settings.

Before signing, check `it.letscode.touge-dash` in Apple Developer under
**Certificates, Identifiers & Profiles → Identifiers**. Check **Capability
Requests**, enable **Critical Alerts** on the App ID, and refresh the
provisioning profiles. Verify that both the profile and signed app contain
`com.apple.developer.usernotifications.critical-alerts`.

On a physical iPhone or iPad, trigger overboost from the ECU simulator with
the permission enabled and verify sound while muted, in Focus, and on the lock
screen. Repeat with Critical Alerts disabled to check the Time Sensitive
fallback. Open the system permission screen from **Notification settings** in
the app's Alert Center. Low battery voltage remains a warning in both cases.

[Apple Developer: enable an approved capability](https://developer.apple.com/help/account/capabilities/capability-requests/#enable-a-capability)

Android uses its high-importance engine alert channel with alarm sound and
vibration. Delivery follows the app's notification permission, channel
settings, alarm volume and Do Not Disturb settings on that device.

### Entitlement request scope

App: Touge Dash — https://apps.apple.com/app/id6797608558
Bundle ID: `it.letscode.touge-dash`
Team ID: `UCT44QZ8L4`
Requested capability: `com.apple.developer.usernotifications.critical-alerts`
Platforms: iOS and iPadOS (the companion Watch mirrors iPhone notifications).

Touge Dash receives live engine telemetry over Bluetooth Low Energy from a
compatible ECUMaster Data Logger EDL-1 connected to an EMU Black ECU. We request
Critical Alerts for confirmed engine conditions requiring prompt driver
attention: loss of oil or fuel pressure under engine load, excessively lean AFR
under boost, overboost, and excessive coolant or oil temperature. These
conditions can precede engine damage or a sudden loss of propulsion. The driver
may have the phone locked, silenced or in Driving Focus and must not need to
look continuously at the phone to notice such an event.

These notifications are generated locally from live telemetry. Each rule has
configurable thresholds, load/RPM gates and a confirmation duration; transient
outliers do not trigger an alert. Events are latched while the condition remains
active and have a repeat cooldown. Low battery voltage remains a noncritical
warning. We will not use Critical Alerts for marketing, account, synchronization
or routine connection notifications.

After Apple grants the entitlement, the app will explicitly request the user's
Critical Alerts authorization. When the user does not grant or disables that
permission, alerts fall back to Time Sensitive notifications. The notification
identifies the engine condition and asks the driver to pull over safely and
check the engine. Touge Dash is an auxiliary telemetry display and does not
claim to be a certified vehicle safety system or replace the vehicle's own
warning systems.

The app is available without an account, works offline with compatible hardware,
and already has the CarPlay Driving Task entitlement. A hardware demonstration
can be provided if requested.
