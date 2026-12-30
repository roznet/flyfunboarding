Our guiding principles are to never do anything with your data that we wouldn't want done with our own, to collect only the minimum necessary information, and to never share your data with any third parties. This Privacy Policy explains what the server stores, what a ticket link shows and how to delete your data. The same text is in PRIVACY.md in the app's source code.

Open Source and Transparency
FlyFun Boarding is an open-source app. We encourage users and developers to review our source code and notify us if they discover any mistakes, flaws, or potential privacy issues. We are committed to addressing these concerns and will do our best to fix any identified issues promptly.

Signing In
From version 4.0 you sign in with your FlyFun account, the same one as FlyFun Weather and FlyFun Forms (Sign in with Apple, Google or an email code). That sign-in happens on the FlyFun Weather server, under its own privacy policy (https://weather.flyfun.aero/privacy.html): your email address and name stay there. The boarding server never sees them, nor your FlyFun login.
To sign in to the boarding server, the app asks FlyFun for a ticket that is valid for 60 seconds and can be used once, and sends only that ticket. The boarding server checks it with FlyFun, gets your FlyFun user id and a handle (a random code FlyFun gives the boarding server for you), and keeps both with your airline.
Every hour the boarding server sends FlyFun the handles of its users, and FlyFun answers only whether each account is active, suspended or deleted (or that it doesn't know the handle), and when it last logged out everywhere. The server keeps the last answer and when it asked. The boarding server has no access to FlyFun's database. If FlyFun merges two of your accounts into one, your airline follows.
Airlines created before 4.0 signed in with Sign in with Apple directly, and keep working that way. Connecting one to your FlyFun account takes a new Sign in with Apple on it, and so does disconnecting it: that removes your FlyFun user id and handle from the airline, ends its sign-in tokens, and the airline goes on with Sign in with Apple.

What the Server Stores
For your airline: the name you gave it, an identifier (for an airline created with Sign in with Apple, the one that Sign in with Apple gives the app; otherwise a random one), and the FlyFun account it belongs to (user id, FlyFun's handle, and FlyFun's last answer about it). Apple gives the app no email address or name for this, and we ask for none. For each of your devices, a one-way hash of its access token, never the token itself.
Your aircraft (registration and type), your flights (airports, departure time, flight number, gate) and your tickets (passenger, flight, seat, boarding group or your own label, and the signature the QR code carries), and a signing key pair for your airline's tickets.
For your passengers: only the name you typed, picked from your contacts or imported from a FlyFun Forms file, and for a contact its identifier on your device, an opaque code with no contact details in it. No email, phone number, date of birth or travel document. From a FlyFun Forms file the app reads only first and last names; the rest of the file never leaves your device.
A flight imported from FlyFun Weather is read from your FlyFun Weather account on your device; only what you save as a boarding flight is sent to the boarding server.
The server stores no data of the other FlyFun apps. It sets no cookies and uses no analytics or advertising.
The server's log records, for each request, the IP address, the time, the browser or app used and the address asked for, with identifiers taken out. It is kept for up to 90 days. It never records names, tokens, tickets or what was sent. To limit abuse, the server counts in its memory, for at most a day, the requests, new airlines and FlyFun sign-in attempts of each IP address and the requests of each airline.

What a Ticket Link Shows
Anyone with a ticket's link can open its boarding pass page and add the pass to Apple Wallet. Both show the passenger's name, the airline's name, the airports, departure time, flight number or aircraft registration, gate, seat and boarding group, and the QR code. The link has no expiry; it stops working when the ticket is deleted. A pass already added to Wallet stays on the passenger's device until they remove it.

Data Deletion
Deleting a ticket, a flight or an aircraft in the app removes it from our servers, with a flight's or aircraft's tickets. Deleting your airline (Account and Settings, Delete Airline) permanently removes all your boarding data from our servers: your airline, aircraft, flights, passengers, tickets, access tokens, signing keys and the link to your FlyFun account. Once deleted, it cannot be retrieved or restored. It does not delete your FlyFun account, which FlyFun Weather and FlyFun Forms use too.
Deleting your FlyFun account is a separate choice: Account and Settings, Delete FlyFun account in this app, or in FlyFun Weather's settings (https://weather.flyfun.aero/settings.html). It deletes the account for all the FlyFun apps, with its data on FlyFun Weather and on FlyFun Forms' server. People, documents and flights in the FlyFun Forms app are on your own devices and stay there. An airline connected to a deleted FlyFun account normally stops working within an hour. It is deleted with all its data once FlyFun has said the account is deleted twice, at least 20 hours apart: normally within two days. A suspended account's airline stops working too, and is kept.
The app cannot yet delete a single passenger from the server: their name is removed when the airline is deleted. A passenger who wants their name removed can ask the pilot who issued the ticket, or contact us.

Data Storage
Your data is stored on Digital Ocean servers, reached over HTTPS.

Data Sharing
FlyFun does not share or sell any personal information, including the names of your passengers, with any third parties. Your information is used exclusively for the purpose of providing you with the best possible experience within our app.
