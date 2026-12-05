import 'models.dart';

/// Everything the UI needs. [NativeEngine] implements it with the Rust engine and
/// the Android platform layer; tests use a fake.
abstract interface class TransferEngine {
  /// This device. Call once before anything else.
  Future<DeviceProfile> start();

  /// Asks Android for what `purpose` uses, such as the permissions for Wi-Fi Direct,
  /// then returns what's still missing. USB asks for nothing.
  Future<List<Need>> prepare(Purpose purpose);

  /// What `purpose` is missing right now.
  Future<List<Need>> needs(Purpose purpose);

  /// This phone is on a Wi-Fi network, which can slow a direct transfer down.
  Future<bool> onWifiNetwork();

  /// Shows Android's prompt or settings page for `need`; then call [needs].
  Future<void> fix(Need need);

  /// Tickets from phones tapped against this one, while listened to.
  Stream<String> taps();

  /// The phone at the other end of a USB cable, or null, while listened to.
  Stream<Peer?> usbPeer();

  /// The phone at the other end of a USB cable right now, if any.
  Peer? get cable;

  /// The name of a phone that is on the USB cable, before any link and before anything was
  /// asked (null when there is none), while listened to.
  Stream<String?> cableSeen();

  /// Allows (or stops) asking about a phone on the cable: Android's permission and the switch.
  /// Only the USB screen turns it on, so the questions never come up on the home screen.
  Future<void> useCable(bool on);

  /// The receiver a ticket describes.
  Peer deviceFor(String ticket);

  /// Scans a receiver's QR code. Returns its ticket, or null if cancelled.
  Future<String?> scanCode();

  Future<Selection?> pickFiles();

  Future<Selection?> pickFolder();

  /// Lets the user pick one PDF and checks whether it has a password. Null when they back
  /// out. Throws [PdfException] when the file isn't a PDF that can be read.
  Future<PdfPick?> pickPdf();

  /// Saves a locked ([lock]) or unlocked copy of [pdf] in the Nearvolt folder of Downloads
  /// and returns its path. The original is untouched. Throws [PdfException].
  Future<String> protectPdf(PdfPick pdf, String password, {required bool lock});

  /// The user is done with a picked PDF.
  void releasePdf(PdfPick pdf);

  /// Connects to `to` and keeps the connection, reconnecting the same way
  /// whenever the link drops, until [disconnect]. Each event is the whole
  /// connection as it is now.
  Stream<Connection> connect(Peer to);

  /// Cancels a batch, sent or waiting, from this phone. The other phone is told, what
  /// moved of it is thrown away and other batches go on.
  bool cancelBatch(int batch);

  /// Skips one file of a batch (its position in [Batch.rows]) and leaves the rest.
  /// False when the other phone's Nearvolt is too old to do this.
  bool skipFile(int batch, int file);

  /// Adds files to the open connection; they go after anything queued before.
  void queue(Selection what);

  /// Whether what was handed to a connection already. Once it was (sent, cancelled or
  /// failed) its files are released and the pick is used up: it must not be offered again.
  bool taken(Selection what);

  /// Opens Receive until the stream is cancelled: shows a code, then serves one
  /// phone's connection until either side disconnects.
  Stream<Connection> receive({bool cable = false});

  /// Answers a phone asking to connect.
  /// Returns false when that question is gone, for example because the phone
  /// asking has already left.
  bool answer(int requestId, {required bool accept});

  /// Ends the open connection; the other phone is told.
  void disconnect();

  /// Opens the system share sheet with this app's own APK file.
  Future<void> shareApk();

  /// The version of an available update, if any. Throws when GitHub can't be
  /// reached.
  Future<String?> checkForUpdate();

  /// Downloads and installs the update; reports download progress from 0 to 1.
  Stream<double> installUpdate();
}
