# Nearvolt design

Clean, light and calm. Anyone should be able to send 1 TB without reading
instructions.

## Principles

1. **One obvious action per screen.**
2. **Nothing that isn't needed.** No ads, feeds, games, sign-up or settings maze.
3. **Show the truth.** Real speed, real time left, and proof of verification at the
   end.
4. **Problems fix themselves quietly.** A dropped link shows "Reconnecting…" for a
   moment, then continues.

## Color

| Token | Value | Use |
|---|---|---|
| background | `#F7F7F5` | Page background, warm off-white |
| surface | `#FFFFFF` | Cards and sheets |
| surfaceMuted | `#EFEFEC` | Pressed states, progress track |
| border | `#E4E4E0` | Hairline dividers |
| textPrimary | `#17181A` | Headings and body |
| textSecondary | `#6B6E73` | Supporting text |
| accent | `#2457F5` | The one action color: buttons, progress, selection |
| accentSoft | `#E8EEFE` | Accent backgrounds |
| success | `#1F9D55` | Verified and complete |
| warning | `#C27C0E` | Reconnecting, low battery |
| danger | `#D93636` | Errors and decline |

Light theme only at launch.

Text on a status colour must reach 4.5:1 (the minimum for small text). The success
green and the warning amber are too light to carry words on their own tinted fill, so
pills and labels darken them with `readableOn` in `lib/theme.dart`; the dot, icon and
ring keep the brand colour. `test/contrast_test.dart` checks this.

Every screen must also fit a small phone, landscape and a tablet at 100%, 150% and 200%
text, with nothing cut off or overflowing: `test/layout_test.dart`.

## Files and what happened to them

There are no batches on screen: every file is one row in one list, in the order they go.
A row says what became of the file: a bar and `x MB of y MB` while it moves, `size · waiting`,
`size · sent` / `size · received`, or `Cancelled · not sent` / `Cancelled · not received`.
A batch that failed adds one red line with the reason. When a connection ends, anything
still waiting or moving becomes cancelled, so no row keeps moving for a transfer that is
over. The line under an ended connection says what was and was not finished.

Files picked on the Send screen are used up as soon as a connection takes them, whether
they are sent, cancelled or fail: the screen goes back to "Choose files", and they are
never offered to the next connection.

## Type

Inter, with system fallbacks.

| Style | Size / line height | Weight |
|---|---|---|
| Display | 34 / 40 | 600 |
| Title | 22 / 28 | 600 |
| Body | 16 / 24 | 400 |
| Label | 14 / 20 | 500 |
| Caption | 12 / 16 | 400 |

Numbers in progress views use tabular figures so they don't jitter.

## Shape and space

- Spacing scale: 4, 8, 12, 16, 24, 32, 48.
- Corner radius: 12 for buttons, 20 for cards, 28 for sheets.
- Elevation: one soft shadow for floating sheets only; everything else is flat with
  hairline borders.
- Touch targets at least 48 × 48.
- Motion: 200–300 ms ease-out, and reduced motion is respected.

## Screens

Golden screenshots of each one are in [app/test/goldens](../app/test/goldens).

1. **Home.** Two large cards, Send and Receive, a wide quieter "PDF lock" row above them, "Check for updates" and, at the far right of the top bar, an arrow button that sends
   this app's own APK file straight to the phone's share sheet, with nothing to choose
   first (at very large text the update button becomes an icon). A new version, found by that button or by the quiet check a few seconds
   after opening (and every 6 hours), is offered first and installed only on Update.
   Nothing looks for other phones until a way to connect is chosen.
1a. **PDF lock.** Choose one PDF; the page says whether it is locked. A PDF without a password
   asks for a password twice and saves `name-locked.pdf`; a locked one asks for its password and
   saves `name-unlocked.pdf`. Both go in Downloads/Nearvolt (never over an existing file) and the
   original is untouched. Wrong password, not a PDF, too large (200 MB) and already or not locked
   each have their own plain message.
2. **Send.** An optional "Choose files" step, then "How do you want to connect?"
   with three choices: Tap phones (only on phones with NFC), Scan code and
   USB cable, each saying how fast it usually is (tap and scan 40 to 60 MB/s over Wi-Fi Direct,
   the cable about 35 MB/s). While the phone is on a Wi-Fi network a tip says that, for the
   fastest transfer, it should disconnect from the network on both phones, with a button to the Wi-Fi
   settings; it goes once the phone has left the network. Only the chosen one runs. Files chosen first are sent
   the moment the connection is set up, so choosing files and then tapping is
   enough; with none chosen, files are added after connecting.
3. **Tap phones.** One picture and one instruction; the connection opens by itself
   when the phones touch.
3a. **USB cable.** One screen for the cable, with no code, NFC, Wi-Fi or permission
   needed. Plugging in only makes the home screen say a phone is on the cable (nothing is
   asked there). Android's questions about the other phone come only on this screen, once per
   phone and plug-in (Android forgets a USB permission when the cable is unplugged, unless the
   person ticks its "always" box). It first says it is looking, then "Connected to <phone>"
   and waits for files, with a Send files button; either phone can send, and the receiver is
   asked once to accept. Unplugging a working cable closes it with a note.
4. **What a method needs.** Anything it uses (a permission, NFC, Wi-Fi, Location)
   must be on first: until it is, the page doesn't open. A "Turn these on to
   continue" screen lists what's off, each with its own button, and nothing
   (the network, NFC) is started behind it. The page opens by itself
   when the last one is on, and closes again if one is turned off later. Receive
   works the same, and Scan code asks before the camera opens.
5. **Receive.** A large QR code, the name others see, and the ways to connect.
6. **Receive prompt.** One sheet, "Rahul's Pixel 9 wants to connect and send you
   files", with Accept and Decline, and nothing to compare or type. Asked once per
   connection, and never after a scan or a tap.
7. **Connection.** Both phones: who they're connected to and how, one small card with
   percent, speed, time left, a bar and "N of M files done · K moving at once", then
   "Files" with a red outlined **Cancel** button and one row per file. Two files move at a
   time and share the link's speed, each with its own bar; the rest wait. A tick marks a finished
   file. A long list shows the files around the ones moving, with how many are done above
   and waiting below. A waiting or moving file has a cross to leave out just that file;
   it goes once the file is through. **Cancel** stops every file that isn't through yet
   (files already sent stay). Both ask first, nothing else is affected, and either phone
   can do either. The notification says the
   same thing on both phones (Sending to / Receiving from, files and bytes, and at the end
   Sent or Received N files). While the receiver decides the
   sender says it is waiting for the other phone to accept; there is no code to check, the
   receiver's Accept is the one consent. "Connected" appears only once the other
   phone has accepted. Until then, and while reconnecting, the screen offers
   Cancel (or Stop reconnecting) and no Add files. Once connected, the sender's
   "Add files" asks Files or Folder and queues them; "Disconnect" on either
   phone ends it for both, after a confirmation. Back does the same.
