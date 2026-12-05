# Nearvolt security

Nearvolt has no server and no accounts, so every security decision happens on the
two devices.

## Threats

| Threat | Defense |
|---|---|
| Someone nearby intercepts or reads the transfer | TLS 1.3 encryption on every byte, over Wi-Fi and USB alike |
| Someone nearby impersonates the receiver | With a QR code or NFC tap, the sender only accepts the certificate in the ticket. Over USB the cable is the pairing: only someone holding both phones can plug it in, and the receiver's user has to accept the connection |
| Someone nearby pushes files to you | The receiver's user accepts each connection. Only a phone held against yours connects without asking. While one phone is connected, every other is turned away |
| Brute-forcing the pairing secret | 128-bit secret, constant-time comparison, failed handshakes are ignored and limited to 32 at once, so they can't end Receive |
| A malicious sender writes outside the download folder | Every path is cleaned: `..`, absolute paths, drive letters, `\`, reserved names and control characters are rejected or replaced |
| A malicious sender fills the storage | The offer's total size is checked against free space before anything is written |
| A malicious sender sends malformed data | Batch, file index, offset and length are checked against the offer; messages have size limits; a range counts only after its bytes match the sender's hash; the file is saved when every range is in |
| Two offered names map to the same file (`A.txt` and `a.txt`) | Case-insensitive collision detection renames duplicates |
| Received files executing automatically | Files are never opened automatically |
| A fake update | See [Updates](#updates) |
| Memory-safety bugs | Engine in Rust; Kotlin and Dart are memory-safe too |

## Pairing

- Each device creates an Ed25519 identity on first launch and keeps it in the
  app's private storage, which other apps can't read.
- A private ticket carries the receiver's fingerprint and a fresh 128-bit secret.
  The QR code and the NFC tap each get their own secret. The QR secret proves the
    sender saw the screen, and the tap secret is served only over NFC, at a few
    centimetres. Scanning or tapping is the consent, so neither asks the
    receiver's user again. The trade-off: anyone who can photograph the QR code
    while it is on screen can connect, so keep it from view of strangers.
  - A phone on a USB cable has no secret. The receiver's user is asked once to accept,
    and nothing else is shown or compared: a cable needs physical access to both phones.
    (The protocol still has a code handshake for such connections; the app doesn't show it.)
- Nothing advertises the receiver over the network or Bluetooth any more, so a
  stranger can't list it. The Wi-Fi Direct group's name and password are only in
  the QR code and the NFC tap, never broadcast. Tickets leave out mobile-data
  and VPN addresses too.

## Limits on what a stranger can send

- A code read from a tag or a scan can be at most 4 KB, and the other phone's
  name has control and right-to-left characters removed and is cut to 64 bytes,
  so a hostile name can't look like something else on screen.
- The sender has 10 seconds to complete the pairing step after it connects.
- The identity file is written to a temporary file and renamed, so a crash can't
  leave half of it. A damaged one is moved aside (`.damaged`) and replaced.
- The log never holds file names, full IP addresses or phone names.

## Listening

The receiver listens only while the Receive page is open, on a random port, and
the NFC card and Wi-Fi Direct group stop when it closes. Every receive session creates a new secret. Streams arriving
over a USB cable are dropped unless Receive is open.

## Permissions

- Wi-Fi Direct is requested with `neverForLocation`; location is
  only requested on Android 11 and 12, where the system requires it for Wi-Fi Direct.
- Sending uses the system file picker, so the app has no storage permission.
- Received files go to `Download/Nearvolt`, which needs no permission on
  Android 11 and later.
- The QR scanner is Google's code scanner, so the app has no camera permission.

## PDF lock

- A locked PDF uses the standard PDF password handler with AES-256 (PDF 2.0), so any PDF app opens
  it. It is only as strong as the password: Nearvolt can't recover a forgotten one.
- Everything happens on the phone, offline. The password is held in memory only while the PDF is
  processed, is never written to the log, and the original file is never changed.
- Results are written to a temporary file and renamed, so a failure leaves no half-written PDF.

## Updates

- Release APKs are signed with the Nearvolt release key, which never enters the
  repository. GitHub Actions gets it from encrypted repository secrets, and the
  release workflow refuses to publish an APK whose certificate isn't exactly the
  release certificate (SHA-256 `9ffe2712…8fc5ba`).
- The app contacts GitHub only when the user taps Check for updates. It
  downloads `update.json` and the APK for its ABI only from this repository's
  GitHub Releases over HTTPS, and checks the APK's SHA-256 before installing it.
- Android itself refuses to install an update signed with any other key.
- An update is never installed while connected to another phone.

## Before a public launch

- `cargo audit` and `cargo deny` clean.
- Fuzz the ticket, frame and control-message parsers with `cargo fuzz`.
- External security review.
- Set `detailedLogging` to false in `app/lib/debug.dart`. Development builds
  log every tap (by button label, which can include a phone's name), screen and
  call into Android; codes, tickets and file names are never written, but the
  log is far more detailed than a public release should keep.
