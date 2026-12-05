import 'dart:async';

import '../debug.dart';
import '../ui/format.dart';
import 'diagnostics.dart';
import 'engine.dart';
import 'messages.dart';
import 'models.dart';
import 'platform.g.dart';
import 'rust/api.dart' as rust;

/// The real engine: transfers run in Rust, radios and system services in Kotlin.
class NativeEngine implements TransferEngine, NearvoltEvents {
  final _platform = NearvoltPlatform();
  final _taps = StreamController<String>.broadcast();
  final _usb = StreamController<Peer?>.broadcast();
  final _seen = StreamController<String?>.broadcast();
  String? _seenName;
  final _updateProgress = StreamController<double>.broadcast();
  late DeviceInfo _device;
  Peer? _usbPeer;
  UpdateInfo? _update;
  _Live? _sending;

  /// Connections share the engine and the radios, so each waits for the
  /// previous one to finish cleaning up; otherwise a closing one could stop the next.
  Future<void> _sendClosed = Future.value();
  Future<void> _receiveClosed = Future.value();

  @override
  Future<DeviceProfile> start() async {
    NearvoltEvents.setUp(this);
    _device = await _platform.deviceInfo();
    // A new screen starts with nothing in flight. Whatever an earlier one left running (a
    // connection still being made, the service notification) is ended: nobody can see it any more,
    // and it would otherwise block updates with "Disconnect first".
    rust.disconnect();
    rust.disconnectReceiving();
    rust.stopReceiving();
    await _platform.stopTransferService();
    rust.startEngine(dataDir: _device.dataDir, deviceName: _device.name);
    return DeviceProfile(
      name: _device.name,
      kind: DeviceKind.parse(_device.kind),
      hasNfc: _device.hasNfc,
      version: _device.versionName,
    );
  }

  @override
  Future<List<Need>> prepare(Purpose purpose) async {
    var readiness = await _platform.readiness();
    if (purpose.usesWifiDirect) readiness = await _platform.fix(Requirement.permissions);
    return _logged(purpose, _needs(readiness, purpose));
  }

  @override
  Future<List<Need>> needs(Purpose purpose) async => _logged(purpose, _needs(await _platform.readiness(), purpose));

  final _lastNeeds = <Purpose, String>{};

  /// Writes what a page is missing to the log, whenever that changes, so a page that
  /// won't open can be explained afterwards.
  List<Need> _logged(Purpose purpose, List<Need> needs) {
    final text = needs.isEmpty ? 'ready' : 'missing ${needs.map((n) => n.name).join(', ')}';
    if (_lastNeeds[purpose] != text) {
      _lastNeeds[purpose] = text;
      _platform.log('setup', '${purpose.name}: $text');
    }
    return needs;
  }

  @override
  Future<bool> onWifiNetwork() => _platform.onWifiNetwork();

  @override
  Future<void> fix(Need need) => _platform.fix(switch (need) {
    Need.permission => Requirement.permissions,
    Need.permissionInSettings => Requirement.appSettings,
    Need.nfc => Requirement.nfc,
    Need.wifi => Requirement.wifi,
    Need.location => Requirement.location,
  });

  List<Need> _needs(Readiness r, Purpose purpose) => [
    if (purpose.usesWifiDirect && !r.permission) r.permissionInSettings ? Need.permissionInSettings : Need.permission,
    // Only tapping needs NFC. A phone with NFC off can still receive by a scanned code or a cable,
    // so Receive says tapping won't work instead of staying closed.
    if (purpose == Purpose.tap && !r.nfc) Need.nfc,
    if (purpose != Purpose.cable && !r.wifi) Need.wifi,
    if (purpose.usesWifiDirect && !r.location) Need.location,
  ];

  @override
  void onEvent(PlatformEvent event) {
    switch (event.kind) {
      case PlatformEventKind.ticketTapped:
        if (event.ticket case final ticket?) {
          _platform.log('nfc', 'read a code by tapping phones');
          _taps.add(ticket);
        }
      case PlatformEventKind.updateProgress:
        _updateProgress.add(event.progress ?? 0);
      case PlatformEventKind.usbConnected:
        try {
          rust.attachUsb(fd: event.fd!, host: event.host ?? false);
        } on Object catch (e) {
          _platform.log('usb', "the engine couldn't use the cable: $e");
          return;
        }
        _usb.add(
          _usbPeer = Peer(id: 'usb', name: event.name ?? 'Phone on USB', kind: DeviceKind.phone, link: 'USB cable'),
        );
      case PlatformEventKind.usbDisconnected:
        _usb.add(_usbPeer = null);
      case PlatformEventKind.usbSeen:
        _seen.add(_seenName = event.name ?? 'a phone');
      case PlatformEventKind.usbGone:
        _seen.add(_seenName = null);
    }
  }

  @override
  Stream<String> taps() =>
      _whileListened(_taps.stream, name: 'tap', start: _platform.startTapReading, stop: _platform.stopTapReading);

  @override
  Peer? get cable => _usbPeer;

  @override
  Stream<String?> cableSeen() => _whileListened(
    _seen.stream,
    name: 'usb-seen',
    start: _platform.watchUsb,
    stop: () async {},
    initial: [_seenName],
  );

  @override
  Future<void> useCable(bool on) => _platform.setUsbPrompting(on);

  @override
  Stream<Peer?> usbPeer() =>
      _whileListened(_usb.stream, name: 'usb', start: _platform.watchUsb, stop: () async {}, initial: [_usbPeer]);

  /// Runs `start` while someone listens, and `stop` once they stop. `initial`
  /// goes to the listener first.
  Stream<T> _whileListened<T>(
    Stream<T> source, {
    required String name,
    required Future<void> Function() start,
    required Future<void> Function() stop,
    List<T> initial = const [],
  }) {
    late final StreamController<T> controller;
    StreamSubscription<T>? forward;
    controller = StreamController(
      onListen: () async {
        forward = source.listen(controller.add);
        initial.forEach(controller.add);
        await _inOrder('$name: start', start);
      },
      onCancel: () async {
        await forward?.cancel();
        await _inOrder('$name: stop', stop);
      },
    );
    return controller.stream;
  }

  /// Turning a radio on and off is done one call at a time, in the order asked. A
  /// page that restarts stops its old listener and starts a new one at once; without
  /// this the old "stop" could land after the new "start" and switch it off. A failure
  /// is written to the log instead of being lost.
  Future<void> _radioQueue = Future.value();

  Future<void> _inOrder(String what, Future<void> Function() operation) {
    final next = _radioQueue.then((_) async {
      try {
        await operation();
      } on Object catch (e) {
        _platform.log('radio', '$what failed: $e');
      }
    });
    return _radioQueue = next;
  }

  @override
  Peer deviceFor(String ticket) {
    final info = rust.readTicket(text: ticket);
    return Peer(id: 'code:${info.name}', name: info.name, kind: DeviceKind.phone, link: 'Wi-Fi', ticket: ticket);
  }

  @override
  Future<Selection?> pickFiles() async => _selection(await _platform.pickFiles());

  @override
  Future<PdfPick?> pickPdf() async {
    final result = await _platform.pickPdf();
    final file = result?.files.firstOrNull;
    if (result == null || file == null) return null;
    final check = await rust.pdfCheck(sourceToken: result.token);
    if (check.issue case final issue?) {
      _platform.releaseSelection(result.token);
      throw PdfException(_failure(issue));
    }
    return PdfPick(token: result.token, name: file.path, size: file.size, locked: check.locked);
  }

  @override
  Future<String> protectPdf(PdfPick pdf, String password, {required bool lock}) async {
    final done = await rust.pdfProtect(
      sourceToken: pdf.token,
      name: pdf.name,
      password: password,
      destDir: _device.downloadDir,
      lock: lock,
    );
    if (done.issue case final issue?) throw PdfException(_failure(issue));
    return done.saved!;
  }

  @override
  void releasePdf(PdfPick pdf) => _platform.releaseSelection(pdf.token);

  PdfFailure _failure(rust.PdfIssue issue) => switch (issue) {
    rust.PdfIssue.notPdf => PdfFailure.notPdf,
    rust.PdfIssue.tooBig => PdfFailure.tooBig,
    rust.PdfIssue.wrongPassword => PdfFailure.wrongPassword,
    rust.PdfIssue.alreadyLocked => PdfFailure.alreadyLocked,
    rust.PdfIssue.notLocked => PdfFailure.notLocked,
    rust.PdfIssue.unreadable => PdfFailure.unreadable,
  };

  @override
  Future<Selection?> pickFolder() async => _selection(await _platform.pickFolder());

  Selection? _selection(PickResult? result) => result == null
      ? null
      : Selection(
          token: result.token,
          files: [for (final f in result.files) SelectedFile(path: f.path, size: f.size, modifiedMs: f.modifiedMs)],
          skipped: result.skipped,
        );

  @override
  Future<String?> scanCode() async {
    _platform.log('scanner', 'opening the camera');
    final ticket = await _platform.scanQr();
    _platform.log('scanner', ticket == null ? 'closed without a code' : 'read a code');
    return ticket;
  }

  @override
  Stream<Connection> connect(Peer to) {
    final out = StreamController<Connection>();
    final live = _sending = _Live(
      Connection(peer: to.name, link: to.link),
      onChange: out.add,
      receiving: false,
      onRelease: _platform.releaseSelection,
    );
    final previous = _sendClosed;
    final closed = Completer<void>();
    _sendClosed = closed.future;

    var cancelled = false;

    Future<void> run() async {
      var joined = false;
      final diagnostics = Diagnostics(_platform, 'send', sending: true);
      try {
        await previous;
        final ticket = to.id == 'usb' ? null : to.ticket;
        final wifi = ticket == null ? null : rust.readTicket(text: ticket).wifi;
        _noteKey = '';
        await _platform.startTransferService('Connected to ${to.name}');
        _platform.log('send', 'connecting to the other phone (${to.link})');
        await diagnostics.network();
        // Phone to phone is the fastest route, so even on a shared Wi-Fi the sender
        // joins the receiver's own Wi-Fi Direct network first (asking for the
        // permission it needs only now) and connects through it alone. If that
        // can't be done, every address in the code is tried, the router's included.
        String? direct;
        if (wifi != null) {
          if (!(await _platform.readiness()).permission) await _platform.fix(Requirement.permissions);
          direct = await _platform.joinWifi(
            WifiGroup(ssid: wifi.ssid, passphrase: wifi.passphrase, frequency: wifi.frequency),
          );
          joined = direct != null;
          if (!joined) _platform.log('send', 'falling back to the shared network');
        }
        if (cancelled) return;
        final events = ticket == null ? rust.connectUsb() : rust.connect(ticket: ticket, directAddress: direct);
        await for (final event in events) {
          diagnostics.record(event);
          live.apply(event);
          _notify(live.state, sending: true);
        }
      } on Object catch (e) {
        _platform.log('send', 'connection failed: $e');
        live.emit(live.state.copyWith(phase: LinkPhase.failed, error: friendlyPlatform(e)));
      } finally {
        diagnostics.close();
        await _platform.stopTransferService();
        if (joined) await _platform.leaveWifi();
        if (_sending == live) _sending = null;
        // Marked closed before the stream is closed: closing the stream waits for a cancel in
        // progress, and that cancel waits for this, so the other order never finished.
        closed.complete();
        unawaited(out.close());
      }
    }

    out
      ..onListen = run
      // Leaving the connection page ends the connection, even while it's still
      // joining Wi-Fi Direct.
      ..onCancel = () {
        cancelled = true;
        rust.disconnect();
      };
    return out.stream;
  }

  /// Picks already handed to a connection; their files are released when it ends.
  final _taken = <int>{};

  @override
  bool taken(Selection what) => _taken.contains(what.token);

  @override
  void queue(Selection what) {
    final live = _sending;
    if (live == null) return;
    // A very large selection is cut into several batches; the engine says how.
    final sizes = rust.queueFiles(
      sourceToken: what.token,
      files: [for (final f in what.files) rust.SourceFile(path: f.path, size: f.size, modifiedMs: f.modifiedMs)],
    );
    _platform.log('send', 'queued ${what.files.length} files, ${what.bytes} bytes in ${sizes.length} batch(es)');
    _taken.add(what.token);
    var start = 0;
    final added = <Batch>[];
    for (final count in sizes) {
      final part = what.files.sublist(start, start + count);
      added.add(
        Batch(
          id: live.queued++,
          files: count,
          bytes: part.fold(0, (sum, f) => sum + f.size),
          rows: [for (final f in part) BatchFile(name: f.path, size: f.size)],
        ),
      );
      start += count;
    }
    // Android's access to these files is given back when their last batch is over.
    live.hold(what.token, [for (final b in added) b.id]);
    live.emit(live.state.copyWith(batches: [...live.state.batches, ...added]));
  }

  /// True while this phone is the one sending, which is how a cancel finds its side.
  bool get _isSending => _sending != null;

  @override
  bool cancelBatch(int batch) {
    _platform.log('send', 'cancelling batch $batch');
    return rust.cancelBatch(batch: batch, sending: _isSending);
  }

  @override
  bool skipFile(int batch, int file) {
    _platform.log('send', 'skipping file $file of batch $batch');
    return rust.skipFile(batch: batch, file: file, sending: _isSending);
  }

  @override
  Stream<Connection> receive({bool cable = false}) {
    final out = StreamController<Connection>();
    final previous = _receiveClosed;
    final closed = Completer<void>();
    _receiveClosed = closed.future;
    var cancelled = false;

    Future<void> run() async {
      final live = _Live(const Connection(), onChange: out.add, receiving: true);
      final diagnostics = Diagnostics(_platform, 'receive', sending: false);
      var serving = false;
      try {
        await previous;
        if (cancelled) return;
        final events = rust.receive(destDir: _device.downloadDir, journalDir: _device.journalDir, cableOnly: cable);
        await for (final event in events) {
          diagnostics.record(event);
          if (event.kind == rust.EventKind.ready && cable) {
            // Over the cable there is no code to show, no NFC and no Wi-Fi Direct group: just wait.
            // The service keeps the phone from being put to sleep while it waits.
            _noteKey = '';
            await _platform.startTransferService('USB cable connected');
            serving = true;
            continue;
          }
          if (event.kind == rust.EventKind.ready) {
            var tickets = rust.receiveTickets();
            live.emit(live.state.copyWith(ticket: tickets.privateTicket));
            final setup = await _platform.startReceiving(tickets.tapTicket, tickets.port);
            final group = setup.group;
            // What won't work is said on the page, with what still does.
            live.emit(live.state.copyWith(problems: [if (group == null) SetupProblem.otherNetworks]));
            if (group != null && !cancelled) {
              final wifi = rust.WifiInfo(ssid: group.ssid, passphrase: group.passphrase, frequency: group.frequency);
              tickets = rust.receiveTickets(wifi: wifi);
              await _platform.updateTickets(tickets.tapTicket, tickets.port);
              live.emit(live.state.copyWith(ticket: tickets.privateTicket));
            }
            unawaited(diagnostics.network());
            continue;
          }
          live.apply(event);
          if (event.kind == rust.EventKind.connected) {
            // Connected: the radios that found this phone have done their job.
            if (!cable) await _platform.stopAdvertising(event.route);
            if (!serving) {
              _noteKey = '';
              await _platform.startTransferService('Connected to ${live.state.peer}');
            }
            serving = true;
          }
          _notify(live.state, sending: false);
        }
      } on Object catch (e) {
        if (!cancelled) {
          _platform.log('receive', 'stopped: $e');
          live.emit(live.state.copyWith(phase: LinkPhase.failed, error: friendlyPlatform(e)));
        }
      } finally {
        diagnostics.close();
        try {
          rust.stopReceiving();
          await _platform.stopReceiving();
          await _platform.stopTransferService();
        } finally {
          // Marked closed before the stream is closed: closing the stream waits for a cancel in
          // progress, and that cancel waits for this, so the other order never finished.
          closed.complete();
          unawaited(out.close());
        }
      }
    }

    out
      ..onListen = run
      // Leaving Receive ends it at once: stopping the engine's receiver ends its
      // events, even while it's idle waiting for a sender.
      ..onCancel = () {
        cancelled = true;
        rust.stopReceiving();
        return closed.future;
      };
    return out.stream;
  }

  @override
  bool answer(int requestId, {required bool accept}) {
    final delivered = rust.answerRequest(requestId: requestId, accept: accept);
    _platform.log('receive', delivered ? (accept ? 'accepted' : 'declined') : 'answer came too late: they had left');
    return delivered;
  }

  @override
  void disconnect() {
    _platform.log('connection', 'disconnecting');
    rust.disconnect();
    rust.disconnectReceiving();
  }

  @override
  Future<void> shareApk() => _platform.shareApk();

  @override
  Future<String?> checkForUpdate() async {
    _update = await _platform.checkForUpdate();
    return _update?.version;
  }

  @override
  Stream<double> installUpdate() {
    final controller = StreamController<double>();
    final forward = _updateProgress.stream.listen(controller.add);
    _platform
        .installUpdate(_update!)
        .then(
          (_) => controller.close(),
          onError: (Object e) {
            controller.addError(e);
            controller.close();
          },
        )
        .whenComplete(forward.cancel);
    return controller.stream;
  }

  DateTime _notified = DateTime(0);
  String _noteKey = '';

  /// Brings the notification in line with the connection. Numbers creeping up while data
  /// moves are sent once a second; anything that changes the wording (a batch finishing,
  /// the link dropping) goes at once, so the last update is always how it really ended.
  void _notify(Connection c, {required bool sending}) {
    final note = transferNote(c, sending: sending, bytes: formatBytes);
    final now = DateTime.now();
    if (note.key == _noteKey && now.difference(_notified) < const Duration(seconds: 1)) return;
    _noteKey = note.key;
    _notified = now;
    _platform.updateTransferService(note.title, note.text, note.percent ?? -2);
  }
}

/// A connection in progress: turns engine events into snapshots for the UI,
/// with a smoothed speed.
class _Live {
  _Live(this.state, {this.onChange, required this.receiving, this.onRelease});

  Connection state;
  final void Function(Connection)? onChange;

  /// Whether this phone is the receiving one: "no space" means a different phone.
  final bool receiving;

  /// Called with a pick's token once none of its batches is left to send.
  final void Function(int token)? onRelease;
  var _everConnected = false;
  int queued = 0;

  /// Batches still to finish, by the pick they came from.
  final _batchToken = <int, int>{};
  final _openBatches = <int, int>{};

  void hold(int token, Iterable<int> batches) {
    for (final id in batches) {
      _batchToken[id] = token;
      _openBatches[token] = (_openBatches[token] ?? 0) + 1;
    }
  }

  void _finished(int batch) {
    final token = _batchToken.remove(batch);
    if (token == null) return;
    final left = (_openBatches[token] ?? 1) - 1;
    if (left > 0) {
      _openBatches[token] = left;
    } else {
      _openBatches.remove(token);
      onRelease?.call(token);
    }
  }

  void _releaseAll() {
    for (final token in _openBatches.keys) {
      onRelease?.call(token);
    }
    _openBatches.clear();
    _batchToken.clear();
  }

  DateTime? _speedAt;
  int _speedBytes = 0;
  double _speed = 0;

  void emit(Connection next) {
    state = next;
    onChange?.call(next);
  }

  void apply(rust.TransferEvent e) {
    final s = state;
    // Progress arrives several times a second; the speed lines in the log cover it.
    if (e.kind != rust.EventKind.progress) {
      final failure = e.failure == null ? '' : ' failure=${e.failure!.name}';
      DebugLog.log(
        'event',
        '${e.kind.name} batch=${e.batch} files=${e.doneFiles}/${e.totalFiles} bytes=${e.doneBytes}/${e.totalBytes}$failure',
      );
    }
    // Files a batch was made from aren't needed once it's over, whichever way it ended.
    switch (e.kind) {
      case rust.EventKind.completed || rust.EventKind.batchFailed:
        _finished(e.batch);
      case rust.EventKind.disconnected || rust.EventKind.failed:
        _releaseAll();
      default:
        break;
    }
    emit(switch (e.kind) {
      rust.EventKind.ready => s,
      rust.EventKind.request => s.copyWith(
        phase: LinkPhase.waiting,
        peer: e.text,
        request: Request(id: e.requestId, from: e.text ?? 'A nearby phone'),
      ),
      // The phone that was asking left; the question no longer applies.
      rust.EventKind.requestWithdrawn =>
        s.request?.id == e.requestId ? s.copyWith(phase: LinkPhase.connecting, peer: '', keepRequest: false) : s,
      rust.EventKind.note => s,
      rust.EventKind.listing => _listed(s, e),
      rust.EventKind.files => _files(s, e),
      // The other phone is deciding; nothing for this person to compare.
      rust.EventKind.code => s.copyWith(phase: LinkPhase.waiting),
      rust.EventKind.waiting => s.copyWith(phase: LinkPhase.waiting),
      rust.EventKind.connected => _connected(s, e),
      rust.EventKind.started => _start(s, e),
      rust.EventKind.progress => s.moving == null ? s : s.copyWith(progress: _progress(e)),
      rust.EventKind.completed => s.copyWith(batches: _finishBatch(s.batches, e.batch), keepProgress: false),
      // A batch the user cancelled isn't a failure: it says so and goes grey.
      rust.EventKind.batchFailed when e.failure == rust.FailureKind.cancelled => s.copyWith(
        batches: _mark(s.batches, e.batch, BatchState.cancelled),
        keepProgress: false,
      ),
      rust.EventKind.batchFailed => s.copyWith(
        batches: _mark(
          s.batches,
          e.batch,
          BatchState.failed,
          error: friendlyFailure(e.failure, peer: s.peer, receiving: receiving),
        ),
        keepProgress: false,
      ),
      // Only a connection that was set up has anything to reconnect.
      rust.EventKind.connectionLost => _everConnected ? s.copyWith(phase: LinkPhase.reconnecting) : s,
      rust.EventKind.peerLeft => s.copyWith(endedByPeer: true),
      rust.EventKind.disconnected => s.copyWith(
        phase: LinkPhase.ended,
        batches: _cancelUnfinished(s.batches),
        keepProgress: false,
      ),
      rust.EventKind.failed => s.copyWith(
        phase: LinkPhase.failed,
        batches: _cancelUnfinished(s.batches),
        error: friendlyFailure(e.failure, peer: s.peer, receiving: receiving),
        keepProgress: false,
      ),
    });
  }

  Connection _connected(Connection s, rust.TransferEvent e) {
    _everConnected = true;
    // The route it really took, not the one the code promised: a scan can end up on the
    // router, a Nearby pick on a Wi-Fi Direct group.
    return s.copyWith(phase: LinkPhase.connected, peer: e.text, keepRequest: false, link: linkName(e.route) ?? s.link);
  }

  /// The sender already listed the batch when it was queued; the receiver lists
  /// it when it starts arriving.
  Connection _start(Connection s, rust.TransferEvent e) {
    _speedAt = null;
    _speed = 0;
    final known = s.batches.any((b) => b.id == e.batch);
    final batch = Batch(
      id: e.batch,
      files: e.totalFiles,
      bytes: e.totalBytes,
      state: BatchState.moving,
      rows: _listing.remove(e.batch) ?? const [],
    );
    return s.copyWith(
      batches: known
          ? [
              for (final b in s.batches)
                b.id == e.batch ? b.copyWith(files: e.totalFiles, bytes: e.totalBytes, state: BatchState.moving) : b,
            ]
          : [...s.batches, batch],
      progress: Progress(totalBytes: e.totalBytes, totalFiles: e.totalFiles),
    );
  }

  /// The files of batches the receiver was told about before they started.
  final _listing = <int, List<BatchFile>>{};

  /// The receiving phone learns the file names of a batch from the sender's offer.
  Connection _listed(Connection s, rust.TransferEvent e) {
    final rows = [for (final f in e.listing) BatchFile(name: f.path, size: f.size)];
    if (!s.batches.any((b) => b.id == e.batch)) {
      _listing[e.batch] = rows;
      return s;
    }
    return s.copyWith(batches: [for (final b in s.batches) b.id == e.batch ? b.copyWith(rows: rows) : b]);
  }

  /// Brings the file rows of a batch up to date: which are moving and how far, which
  /// finished, which the user skipped.
  Connection _files(Connection s, rust.TransferEvent e) {
    final active = {for (final a in e.active) a.file: a.bytes};
    final finished = e.finished.toSet();
    final skipped = e.skipped.toSet();
    return s.copyWith(
      batches: [
        for (final b in s.batches)
          if (b.id != e.batch)
            b
          else
            b.copyWith(
              rows: [
                for (var i = 0; i < b.rows.length; i++)
                  if (skipped.contains(i))
                    b.rows[i].copyWith(state: FileState.skipped)
                  else if (finished.contains(i))
                    b.rows[i].copyWith(state: FileState.done, bytes: b.rows[i].size)
                  else if (b.rows[i].state == FileState.done || b.rows[i].state == FileState.skipped)
                    b.rows[i]
                  else if (active.containsKey(i))
                    b.rows[i].copyWith(state: FileState.moving, bytes: active[i])
                  else
                    b.rows[i].copyWith(state: FileState.queued),
              ],
            ),
      ],
    );
  }

  /// Every file the user didn't skip is verified once the batch completes.
  List<Batch> _finishBatch(List<Batch> batches, int id) => [
    for (final b in batches)
      if (b.id != id)
        b
      else
        b.copyWith(
          state: BatchState.done,
          rows: [
            for (final r in b.rows) r.state == FileState.skipped ? r : r.copyWith(state: FileState.done, bytes: r.size),
          ],
        ),
  ];

  /// The connection is over: anything still waiting or moving was not finished, and the
  /// screen must say so instead of still showing "Sending".
  List<Batch> _cancelUnfinished(List<Batch> batches) => [
    for (final b in batches)
      b.state == BatchState.queued || b.state == BatchState.moving ? b.copyWith(state: BatchState.cancelled) : b,
  ];

  List<Batch> _mark(List<Batch> batches, int id, BatchState state, {String? error}) => [
    for (final b in batches) b.id == id ? b.copyWith(state: state, error: error) : b,
  ];

  Progress _progress(rust.TransferEvent e) {
    final now = DateTime.now();
    final at = _speedAt;
    if (at != null && now.difference(at) < const Duration(milliseconds: 500)) return _last(e);
    if (at != null) {
      final instant = (e.doneBytes - _speedBytes) / (now.difference(at).inMicroseconds / 1e6);
      _speed = _speed == 0 ? instant : _speed * 0.7 + instant * 0.3;
    }
    _speedAt = now;
    _speedBytes = e.doneBytes;
    return _last(e);
  }

  Progress _last(rust.TransferEvent e) {
    return Progress(
      doneBytes: e.doneBytes,
      totalBytes: e.totalBytes,
      doneFiles: e.doneFiles,
      totalFiles: e.totalFiles,
      bytesPerSecond: _speed.clamp(0, double.infinity),
    );
  }
}
