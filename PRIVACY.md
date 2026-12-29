# Privacy

Fly Fun Boarding issues joke boarding passes for private flights. To do that, the server
stores the airline, aircraft, flights, passengers and tickets that a pilot creates in the app.
This page says what is stored, what a ticket link shows and how to delete it. The same text,
for the App Store, is in `app/appstore/privacy.md`.

## What the server stores

For each airline (one per pilot's Sign in with Apple account):

- **The airline**: the name the pilot gave it, and the identifier that Sign in with Apple
  gives the app. Apple gives no email address or name to the app for this, and we ask for none.
- **Sign-in tokens**: a one-way hash of each device's access token, never the token itself.
- **Aircraft**: registration and type.
- **Flights**: departure and arrival airports, scheduled departure time, flight number, gate.
- **Passengers**: the name the pilot typed or picked from their contacts. Nothing else about a
  passenger: no email, phone number, date of birth or travel document.
- **Tickets**: which passenger on which flight, the seat and the boarding group (or the
  airline's own label), and a signature that the QR code carries.
- **A signing key pair** for each airline, used to sign its tickets' QR codes.

The server stores no FlyFun account and no data of the other FlyFun apps. It sets no cookies
and uses no analytics or advertising.

The server's log records, for each request, the IP address, the time and the address asked
for, with identifiers (tickets, airlines, passengers, flights) taken out. It never records
names, tokens or what was sent. To limit automated sign-ups, the number of new airlines from
each IP address is counted in the server's memory for a day.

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
  flights, passengers, tickets, sign-in tokens and signing keys from the server. It cannot be
  undone.
- **A single passenger**: the app cannot delete one passenger from the server yet; their name
  is removed when the airline is deleted.

A passenger who wants their name removed can ask the pilot who issued the ticket, or the
developer through the support link on the app's App Store page.

## Where the data is

On a server at DigitalOcean, behind HTTPS. Data is not shared with or sold to anyone.

The app and the server are open source: you can check what they do in this repository, and
report a problem privately as `SECURITY.md` explains.
