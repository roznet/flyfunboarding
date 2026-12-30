# Notes for App Review, from 4.0

The text for "Notes" in App Review Information, and how sign-in works for the reviewer.

## Sign-in for the reviewer

The app signs in with a FlyFun account. **Sign in with Apple works with any Apple ID**,
including the reviewer's own: it creates a FlyFun account and an empty airline, so no demo
account is needed. Leave "Sign-in required" ticked and the user name and password empty, and
put the text below in the notes.

An email-code account doesn't work for App Review (the code goes to an inbox the reviewer
can't read), and the app has no way to sign in with a prepared token, as FlyFun Weather's
reviewer link does. If App Review insists on a demo account, that needs code on the app and
the server: a new issue, not this release.

## Notes (paste into App Store Connect)

FlyFun Boarding issues joke boarding passes for private flights, for fun only.

To sign in: on the first screen, give the airline any name and choose Sign in with Apple. Any
Apple ID works and creates an empty airline. Google and email code are also offered; they use
the same FlyFun account as our apps FlyFun Weather and FlyFun Forms.

To try it: add an aircraft (any registration, for example G-TEST), add a passenger by hand or
from Contacts, and create a flight between two airports (for example EGLL and LFPG). Then, in
the Tickets tab, tap Add, choose the flight and the passenger, and issue the boarding pass. It
can be shared as a link, added to Apple Wallet, and scanned with the app's scanner.

In a new flight, "Start from", "FlyFun Weather" lists flights the account planned in FlyFun
Weather; for a new account the list is empty, which is expected.

Account deletion: Account and Settings, Delete Airline deletes all the airline's data on our
server. Deleting the FlyFun account itself is a separate choice, because FlyFun Weather and
FlyFun Forms use that account too.

<!-- Before pasting: check each step against the 4.0 build's screens. Once the Mac adds the
separate "Delete FlyFun account" button (#25), name where it is in the last paragraph, and
add it to the Deleting data part of privacy.md and PRIVACY.md. -->
