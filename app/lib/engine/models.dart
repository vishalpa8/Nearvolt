enum DeviceKind {
  phone,
  tablet,
  laptop;

  static DeviceKind parse(String? value) => values.firstWhere((k) => k.name == value, orElse: () => phone);
}

/// What a page uses, so it asks Android for that and nothing more.
enum Purpose {
  /// Tapping phones together: NFC only.
  tap,

  /// Scanning the receiver's QR code.
  scan,

  /// A USB cable that is already connected: nothing else is needed.
  cable,

  /// Receiving.
  receive;

  /// Joins or makes a Wi-Fi Direct link: needs the Nearby devices permission and, on
  /// Android 11 and 12, Location.
  bool get usesWifiDirect => this == tap || this == scan || this == receive;
}

/// Something off that a page needs, most important first.
enum Need { permission, permissionInSettings, nfc, wifi, location }

class DeviceProfile {
  const DeviceProfile({required this.name, required this.kind, required this.hasNfc, required this.version});

  final String name;
  final DeviceKind kind;
  final bool hasNfc;

  /// The installed Nearvolt version.
  final String version;
}

/// The phone at the other end: a receiver from a code, or a phone on a USB cable.
class Peer {
  const Peer({required this.id, required this.name, required this.kind, required this.link, this.ticket});

  final String id;
  final String name;
  final DeviceKind kind;

  /// How the two devices connect, for example "Same Wi-Fi".
  final String link;

  /// From the QR code or NFC tap. None for a USB cable.
  final String? ticket;
}

/// A PDF picked for locking or unlocking, and whether it has a password already.
class PdfPick {
  const PdfPick({required this.token, required this.name, required this.size, required this.locked});

  final int token;
  final String name;
  final int size;
  final bool locked;
}

/// Why a PDF couldn't be locked or unlocked.
enum PdfFailure { notPdf, tooBig, wrongPassword, alreadyLocked, notLocked, unreadable }

class PdfException implements Exception {
  const PdfException(this.failure);

  final PdfFailure failure;

  @override
  String toString() => 'PdfException(${failure.name})';
}

class SelectedFile {
  const SelectedFile({required this.path, required this.size, this.modifiedMs});

  /// Relative, with `/` separators; files in a picked folder start with its name.
  final String path;
  final int size;
  final int? modifiedMs;
}

/// What the user picked. The platform keeps access to the files under `token`.
class Selection {
  const Selection({required this.token, required this.files, this.skipped = 0});

  final int token;
  final List<SelectedFile> files;

  /// Files in the pick that couldn't be read and were left out.
  final int skipped;

  int get bytes => files.fold(0, (sum, f) => sum + f.size);

  /// Files grouped by their top-level folder, for display.
  List<PickedItem> get items {
    final groups = <String, PickedItem>{};
    for (final file in files) {
      final name = file.path.split('/').first;
      final item = groups[name];
      groups[name] = PickedItem(
        name: name,
        bytes: (item?.bytes ?? 0) + file.size,
        files: (item?.files ?? 0) + 1,
        isFolder: file.path.contains('/'),
      );
    }
    return groups.values.toList();
  }
}

class PickedItem {
  const PickedItem({required this.name, required this.bytes, this.files = 1, this.isFolder = false});

  final String name;
  final int bytes;
  final int files;
  final bool isFolder;
}

/// `cancelled`: the connection ended before this batch finished, so it was not sent
/// (or not received) in full.
enum BatchState { queued, moving, done, failed, cancelled }

/// Where one file of a batch is. A skipped file is one the user left out.
enum FileState { queued, moving, done, skipped }

/// One file of a batch: its name and size, and how much has moved.
class BatchFile {
  const BatchFile({required this.name, required this.size, this.state = FileState.queued, this.bytes = 0});

  /// Path inside the batch, with / separators.
  final String name;
  final int size;
  final FileState state;
  final int bytes;

  double get fraction => size == 0 ? (state == FileState.done ? 1 : 0) : (bytes / size).clamp(0, 1);

  BatchFile copyWith({FileState? state, int? bytes}) =>
      BatchFile(name: name, size: size, state: state ?? this.state, bytes: bytes ?? this.bytes);
}

/// Files added together, sent one batch after another over a connection.
class Batch {
  const Batch({
    required this.id,
    required this.files,
    required this.bytes,
    this.state = BatchState.queued,
    this.error,
    this.rows = const [],
  });

  /// Counts batches on the connection, from 0.
  final int id;
  final int files;
  final int bytes;
  final BatchState state;
  final String? error;

  /// The batch's files, in order. The receiving phone lists at most the first few
  /// thousand of a very big batch, so this can be shorter than [files].
  final List<BatchFile> rows;

  Batch copyWith({int? files, int? bytes, BatchState? state, String? error, List<BatchFile>? rows}) => Batch(
    id: id,
    files: files ?? this.files,
    bytes: bytes ?? this.bytes,
    state: state ?? this.state,
    error: error ?? this.error,
    rows: rows ?? this.rows,
  );
}

/// Progress of the batch being sent or received.
class Progress {
  const Progress({
    this.doneBytes = 0,
    this.totalBytes = 0,
    this.doneFiles = 0,
    this.totalFiles = 0,
    this.bytesPerSecond = 0,
  });

  final int doneBytes;
  final int totalBytes;
  final int doneFiles;
  final int totalFiles;
  final double bytesPerSecond;

  double get fraction => totalBytes == 0 ? 0 : (doneBytes / totalBytes).clamp(0, 1);

  Duration? get timeLeft {
    if (bytesPerSecond <= 0) return null;
    return Duration(seconds: ((totalBytes - doneBytes) / bytesPerSecond).ceil());
  }
}

enum LinkPhase {
  connecting,

  /// The receiver is deciding whether to accept.
  waiting,
  connected,
  reconnecting,

  /// Either phone disconnected.
  ended,
  failed,
}

/// Something that stops this phone being found while Receive is open. The page
/// says so, and says what still works.
enum SetupProblem {
  /// No Wi-Fi Direct network could be made, so phones on other Wi-Fi networks can't connect.
  otherNetworks,
}

/// A phone asking to connect, on the receiving side.
class Request {
  const Request({required this.id, required this.from});

  /// Tells requests apart, so an answer reaches the question the user was shown.
  final int id;

  final String from;
}

/// One connection, as the UI shows it. Every change arrives as a new snapshot.
class Connection {
  const Connection({
    this.phase = LinkPhase.connecting,
    this.peer = '',
    this.link = '',
    this.request,
    this.ticket,
    this.batches = const [],
    this.progress,
    this.error,
    this.endedByPeer = false,
    this.problems = const [],
  });

  final LinkPhase phase;

  /// Receiver: what stops other phones finding this one.
  final List<SetupProblem> problems;

  /// The other phone's name.
  final String peer;

  /// How the phones are linked, for example "Same Wi-Fi".
  final String link;

  /// Receiver: a phone asking to connect.
  final Request? request;

  /// Receiver: what the QR code shows while waiting.
  final String? ticket;

  /// Oldest first.
  final List<Batch> batches;

  /// The batch being sent or received.
  final Progress? progress;
  final String? error;
  final bool endedByPeer;

  bool get open => phase != LinkPhase.ended && phase != LinkPhase.failed;

  Batch? get moving => batches.where((b) => b.state == BatchState.moving).firstOrNull;

  Connection copyWith({
    LinkPhase? phase,
    String? peer,
    String? link,
    String? ticket,
    List<Batch>? batches,
    Progress? progress,
    String? error,
    bool? endedByPeer,
    List<SetupProblem>? problems,
    bool keepRequest = true,
    Request? request,
    bool keepProgress = true,
  }) => Connection(
    phase: phase ?? this.phase,
    peer: peer ?? this.peer,
    link: link ?? this.link,
    request: request ?? (keepRequest ? this.request : null),
    ticket: ticket ?? this.ticket,
    batches: batches ?? this.batches,
    progress: progress ?? (keepProgress ? this.progress : null),
    error: error ?? this.error,
    endedByPeer: endedByPeer ?? this.endedByPeer,
    problems: problems ?? this.problems,
  );
}
