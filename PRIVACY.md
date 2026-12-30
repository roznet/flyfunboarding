# Privacy

Fly Fun Boarding issues joke boarding passes for private flights. To do that, the server
stores the airline, aircraft, flights, passengers and tickets that a pilot creates in the app.
This page says what is stored, what a ticket link shows and how to delete it. The same text,
for the App Store, is in `app/appstore/privacy.md`.

## Signing in

From version 4.0 the app signs in with a **FlyFun account**, the same one as FlyFun Weather
and FlyFun Forms (Sign in with Apple, Google or an email code). That sign-in happens on the
FlyFun Weather server, under its own privacy policy (https://weather.flyfun.aero/privacy.html):
the email address and name of the account stay there. The boarding server never sees them,
nor the FlyFun login itself.

To sign in to the boarding server, the app asks FlyFun for a ticket that is valid for 60
seconds and can be used once, and sends only that ticket. The boarding server checks it with
FlyFun, which answers with the FlyFun user id, how the account signs in (for example
"apple") and a handle: a random code that FlyFun gives the boarding server for that user. The
boarding server keeps the user id and the handle with the airline.

Every hour the boarding server sends FlyFun the handles of its users, and FlyFun answers, for
each, whether the account is active, suspended or deleted (or that it doesn't know the
handle), and when it last logged out everywhere. The server keeps the last answer and when it
asked. Nothing else about the account, and the boarding server has no access to FlyFun's
database. If FlyFun merges two accounts into one, the airline follows the account they became.

Airlines created before 4.0 signed in with Sign in with Apple directly, and keep working that
way. Connecting one to a FlyFun account takes a new Sign in with Apple on it, and so does
disconnecting it: that removes the FlyFun user id and handle from the airline and ends its
sign-in tokens, and the airline goes on with Sign in with Apple.

## What the server stores

For each airline (one per FlyFun account, or per Sign in with Apple account before 4.0):

- **The airline**: the name the pilot gave it, and an identifier: for an airline created with
  Sign in with Apple, the one that Sign in with Apple gives the app; otherwise a random one.
  Apple gives no email address or name to the app for this, and we ask for none.
- **The FlyFun account** the airline belongs to: its user id, FlyFun's handle for it, when it
  was connected, and FlyFun's last answer about it (active, suspended or deleted, when it last
  logged out everywhere, and when the server asked).
- **Sign-in tokens**: a one-way hash of each device's access token, never the token itself.
- **Aircraft**: registration and type.
- **Flights**: departure and arrival airports, scheduled departure time, flight number, gate.
- **Passengers**: the name the pilot typed, picked from their contacts, or imported from a
  FlyFun Forms file. For a passenger picked from contacts, also the contact's identifier on
  the pilot's device, an opaque code that lets the app find the contact again; it holds no
  contact details. Nothing else about a passenger: no email, phone number, date of birth or
  travel document. When a FlyFun Forms file is imported, the app reads only the first and last
  names; the rest of the file never leaves the device.
- **Tickets**: which passenger on which flight, the seat and the boarding group (or the
  airline's own label), and a signature that the QR code carries.
- **A signing key pair** for each airline, used to sign its tickets' QR codes.

A flight imported from FlyFun Weather is read from the pilot's FlyFun Weather account on the
device; only what the pilot saves as a boarding flight is sent to the boarding server.

The server stores no data of the other FlyFun apps. It sets no cookies and uses no analytics
or advertising.

The server's log records, for each request, the IP address, the time, the browser or app used
and the address asked for, with identifiers (tickets, airlines, passengers, flights) taken
out. It is kept for up to 90 days. It never records names, tokens, tickets or what was sent.
To limit abuse, the server counts in its memory, for at most a day, the requests, new airlines
and FlyFun sign-in attempts of each IP address and the requests of each airline.

## What a ticket link shows

Each ticket has a link, which the pilot shares with the passenger. **Anyone with the link**
can open the boarding pass page and add the pass to Apple Wallet. Both show the passenger's
name, the airline's name, the airports, departure time, flight number or aircraft
registration, gate, seat and boarding group, and the QR code. The link has no expiry; it stops
working when the ticket is deleted. The page tells browsers not to keep a copy and not to pass
the link on to other sites.

A pass already added to Wallet stays on the passenger's device until they remove it.

## Deleting data

In the app:

- **A ticket, a flight or an aircraft**: delete it, and it is removed from the server. A
  flight's or aircraft's tickets go with it.
- **Everything**: *Account and Settings → Delete Airline* removes the airline, its aircraft,
  flights, passengers, tickets, sign-in tokens, signing keys and its link to the FlyFun
  account from the server. It cannot be undone. It does **not** delete the FlyFun account,
  which FlyFun Weather and FlyFun Forms use too.
- **The FlyFun account**: deleting it is a separate choice, *Account and Settings → Delete
  FlyFun account* in this app, or in FlyFun Weather's settings
  (https://weather.flyfun.aero/settings.html). It deletes the account for all the FlyFun apps,
  with its data on FlyFun Weather and on FlyFun Forms' server (see their privacy policies).
  People, documents and flights in the FlyFun Forms app are on the user's own devices and stay
  there. An airline connected to a deleted FlyFun account normally stops working within an hour.
  The boarding server deletes it, with all its data, once FlyFun has said the account is deleted
  twice, at least 20 hours apart: normally within two days. A suspended account's airline stops
  working too, and is kept.
- **A single passenger**: the app cannot delete one passenger from the server yet; their name
  is removed when the airline is deleted.

A passenger who wants their name removed can ask the pilot who issued the ticket, or the
developer through the support link on the app's App Store page.

## Where the data is

On a server at DigitalOcean, behind HTTPS. Data is not shared with or sold to anyone.

The app and the server are open source: you can check what they do in this repository, and
report a problem privately as `SECURITY.md` explains.
