# App Store privacy label (App Privacy in App Store Connect), from 4.0

The answers to give in App Store Connect, and why. They must agree with `privacy.md` and with
the privacy manifest (`PrivacyInfo.xcprivacy`, PR #19). Apple counts as collected anything the
app sends off the device that we keep, on any of our servers: the FlyFun account on the
FlyFun Weather server counts too, not only the boarding server.

**Tracking:** No. No data is used to track, and no data broker gets any.

**Data collected:** all **linked to the user**, all used only for **App Functionality**.

| Category | Type | Why |
|---|---|---|
| Contact Info | Name | Passenger names on the boarding server; the FlyFun account's name (Google sign-in) on FlyFun |
| Contact Info | Email Address | **New in 4.0.** The FlyFun account's email (email code or Google sign-in), kept by FlyFun. The boarding server never receives it |
| Identifiers | User ID | The Sign in with Apple identifier (airlines from before 4.0), and the FlyFun user id and FlyFun's handle for it kept with the airline |
| User Content | Other User Content | Airline name and settings, aircraft, flights, tickets |

**Question for Brice: the contact identifier.** The app sends, with a passenger picked from
Contacts, that contact's identifier on the device (an opaque code, no contact details).
Recommended: count it under Other User Content (already ticked, so the label doesn't change)
and keep Contacts unticked, since Apple's Contacts type is the address book. The other
option, ticking Contacts, overstates what is sent.

**Not collected**, so left unticked:
- Contacts: the app sends the name and the opaque identifier of a contact the pilot picks,
  never the address book (Apple's "Contacts" type is the address book).
- Location: the nearest airport is found on the device.
- Usage data, diagnostics, purchases, financial, health, sensitive info, browsing or search
  history: none. The server's request log (IP address, time, browser or app, address with identifiers taken
  out) is not a label category when it is only used to run and protect the service.

**Data not linked to you / used for tracking:** none.

**Privacy policy URL:** unchanged, the page that shows `privacy.md`.

The privacy manifest must declare the same types, as values of `NSPrivacyCollectedDataType`:
`NSPrivacyCollectedDataTypeName`,
`NSPrivacyCollectedDataTypeEmailAddress` (to add to PR #19's list), `NSPrivacyCollectedDataTypeUserID`,
`NSPrivacyCollectedDataTypeOtherUserContent`, each linked, not tracking, App Functionality.
