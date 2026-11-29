import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../debug.dart';
import '../engine/engine.dart';
import '../engine/messages.dart';
import '../engine/models.dart';
import '../theme.dart';
import 'atoms.dart';
import 'format.dart';

/// How far the transfer is, in one small card: percent, speed and time left on a single
/// bar, and how many files are through and how many are moving right now.
class TransferSummary extends StatelessWidget {
  const TransferSummary({super.key, required this.progress, this.moving = 0, this.reconnecting = false});

  final Progress progress;

  /// Files moving at this moment.
  final int moving;
  final bool reconnecting;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final p = progress;
    final left = p.timeLeft;
    final pace = [
      if (p.bytesPerSecond > 0) formatSpeed(p.bytesPerSecond),
      if (left != null) '${formatDuration(left)} left',
    ].join(' · ');
    final files = [
      '${formatCount(p.doneFiles)} of ${formatCount(p.totalFiles)} files done',
      if (moving > 0) '$moving moving at once',
    ].join(' · ');
    return Panel(
      padding: const EdgeInsets.all(Space.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${(p.fraction * 100).floor()}%',
                style: text.headlineMedium?.copyWith(fontFeatures: tabularFigures),
              ),
              const SizedBox(width: Space.m),
              Expanded(
                child: Text(
                  pace,
                  textAlign: TextAlign.end,
                  style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.s),
          LinearProgressIndicator(
            value: p.fraction,
            minHeight: 8,
            color: reconnecting ? AppColors.warning : AppColors.accent,
            backgroundColor: AppColors.accentSoft,
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: Space.s),
          Text(
            '$files · ${formatBytes(p.doneBytes)} of ${formatBytes(p.totalBytes)}',
            style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// Asks whether to let a phone connect. Resolves to true if accepted, false if
/// declined, and null if the phone left first: the sheet then closes by itself.
Future<bool?> showReceivePrompt(BuildContext context, Request request, {required Stream<void> withdrawn}) {
  return showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    builder: (_) => _ReceivePrompt(request: request, withdrawn: withdrawn),
  );
}

class _ReceivePrompt extends StatefulWidget {
  const _ReceivePrompt({required this.request, required this.withdrawn});

  final Request request;
  final Stream<void> withdrawn;

  @override
  State<_ReceivePrompt> createState() => _ReceivePromptState();
}

class _ReceivePromptState extends State<_ReceivePrompt> {
  late final StreamSubscription<void> _sub;
  NavigatorState? _navigator;
  Route<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    // The phone left: take this sheet, and only this sheet, off the screen.
    _sub = widget.withdrawn.listen((_) {
      final (navigator, route) = (_navigator, _route);
      if (mounted && navigator != null && route != null) navigator.removeRoute(route);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.of(context);
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final text = Theme.of(context).textTheme;
    // Only the buttons answer; the back gesture must not decline by accident.
    return PopScope(canPop: false, child: _sheet(context, request, text));
  }

  Widget _sheet(BuildContext context, Request request, TextTheme text) {
    return SafeArea(
      child: SingleChildScrollView(
        // Room above the phone icon: with none, it sat right on the sheet's curved edge.
        padding: const EdgeInsets.fromLTRB(Space.xl, Space.xl, Space.xl, Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const DeviceIcon(kind: DeviceKind.phone, size: 72),
            const SizedBox(height: Space.l),
            Text(request.from, style: text.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: Space.xs),
            Text(
              'wants to connect and send you files',
              style: text.bodyLarge?.copyWith(color: AppColors.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.l),
            Text(
              'Files are saved to Downloads › Nearvolt and checked as they arrive. '
              'You stay connected until either phone disconnects.',
              style: text.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.xl),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Decline'),
                  ),
                ),
                const SizedBox(width: Space.m),
                Expanded(
                  child: FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Accept')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What a missing switch or permission looks like to the user: a picture, what is
/// wrong and why it matters, and the one button that fixes it.
(IconData, String, String) needDetails(Need need) => switch (need) {
  Need.permission => (
    Icons.devices_other_rounded,
    'Allow Nearby devices so Nearvolt can open its fast Wi-Fi link between phones.',
    'Allow',
  ),
  Need.permissionInSettings => (
    Icons.devices_other_rounded,
    'Nearby devices is off for Nearvolt. Turn it on under Permissions.',
    'Settings',
  ),
  Need.nfc => (Icons.nfc_rounded, 'NFC is off. Turn it on so phones can connect by tapping.', 'Turn on'),
  Need.wifi => (Icons.wifi_off_rounded, 'Wi-Fi is off. Nearvolt needs it to send and receive.', 'Turn on'),
  Need.location => (Icons.location_off_rounded, 'This Android version needs Location on to connect phones.', 'Turn on'),
};

/// Shown instead of a page while something it needs is off. The page, and what it
/// would start (the network, NFC, the camera), stays closed until every
/// need is met; the page opens by itself as soon as the last one is turned on.
class NeedsGate extends StatelessWidget {
  const NeedsGate({super.key, required this.needs, required this.onFix});

  final List<Need> needs;
  final void Function(Need need) onFix;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Turn these on to continue', style: text.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: Space.xs),
            Text(
              'Already on? This checks again by itself.',
              style: text.bodySmall?.copyWith(color: AppColors.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.l),
            for (final need in needs) ...[
              Panel(
                padding: const EdgeInsets.fromLTRB(Space.l, Space.s, Space.s, Space.s),
                child: Row(
                  children: [
                    Icon(needDetails(need).$1, color: AppColors.warning),
                    const SizedBox(width: Space.m),
                    Expanded(child: Text(needDetails(need).$2, style: text.bodyMedium)),
                    TextButton(onPressed: () => onFix(need), child: Text(needDetails(need).$3)),
                  ],
                ),
              ),
              const SizedBox(height: Space.s),
            ],
          ],
        ),
      ),
    );
  }
}

/// Before a screen that opens the camera or another radio: asks for whatever is
/// still off and keeps asking until it is on. Returns false if the user backs out.
Future<bool> ensureReady(BuildContext context, TransferEngine engine, Purpose purpose) async {
  while (true) {
    final missing = await engine.needs(purpose);
    if (missing.isEmpty) return true;
    if (!context.mounted) return false;
    final need = missing.first;
    final (_, message, action) = needDetails(need);
    final turnOn = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Not now')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(action)),
        ],
      ),
    );
    if (turnOn != true) return false;
    await engine.fix(need);
  }
}

enum PickKind { files, folder }

/// A short message at the bottom of the screen, also written to the log so what the
/// user was told can be traced.
void showNote(BuildContext context, String message) {
  DebugLog.log('message', message);
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

/// Picks files or a folder. A big folder takes a moment to read, so after a short
/// wait a notice says so, instead of the screen looking frozen.
Future<Selection?> pickSelection(BuildContext context, TransferEngine engine, PickKind kind) async {
  final picking = kind == PickKind.folder ? engine.pickFolder() : engine.pickFiles();
  var notice = false;
  final navigator = Navigator.of(context, rootNavigator: true);
  final timer = Timer(const Duration(milliseconds: 600), () {
    if (!context.mounted) return;
    notice = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
              SizedBox(width: Space.l),
              Expanded(child: Text('Reading your files…')),
            ],
          ),
        ),
      ),
    );
  });
  try {
    return await picking;
  } finally {
    timer.cancel();
    if (notice) navigator.pop();
  }
}

/// Asks whether to pick files or a whole folder.
Future<PickKind?> showPickMenu(BuildContext context) => showModalBottomSheet<PickKind>(
  context: context,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(Space.s, 0, Space.s, Space.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.insert_drive_file_rounded, color: AppColors.accent),
            title: const Text('Files'),
            subtitle: const Text('Photos, videos, documents and more'),
            onTap: () => Navigator.of(context).pop(PickKind.files),
          ),
          ListTile(
            leading: const Icon(Icons.folder_rounded, color: AppColors.accent),
            title: const Text('Folder'),
            subtitle: const Text('Everything inside, with its folders'),
            onTap: () => Navigator.of(context).pop(PickKind.folder),
          ),
        ],
      ),
    ),
  ),
);

/// Everything being sent or received on a connection as one list of files, one row
/// each, in the order they go. A cross on a file that is moving or waiting skips just
/// that file; it goes once the file is through.
class FileList extends StatelessWidget {
  const FileList({super.key, required this.batches, required this.sending, this.onSkipFile});

  final List<Batch> batches;

  /// The sender says "sent"; the receiver says "received".
  final bool sending;

  /// Null once the connection is over, so nothing offers to skip.
  final void Function(Batch batch, int file)? onSkipFile;

  /// Rows shown before a long list is cut down to what is happening now.
  static const shown = 40;

  @override
  Widget build(BuildContext context) {
    final entries = [
      for (final batch in batches) ...[
        if (batch.rows.isEmpty) _Entry(batch, -1) else for (var i = 0; i < batch.rows.length; i++) _Entry(batch, i),
        if (batch.state == BatchState.failed) _Entry(batch, -2),
      ],
    ];
    var from = 0;
    var to = entries.length;
    if (entries.length > shown) {
      from = entries.indexWhere((e) => !e.finished);
      if (from < 0) from = entries.length - shown;
      to = (from + shown).clamp(0, entries.length);
    }
    final text = Theme.of(context).textTheme;
    Widget note(String label) => Padding(
      padding: const EdgeInsets.only(left: 36, top: Space.xs, bottom: Space.xs),
      child: Text(label, style: text.bodySmall?.copyWith(color: AppColors.textSecondary)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (from > 0) note(from == 1 ? '1 file already done' : '$from files already done'),
        for (var k = from; k < to; k++) _tile(entries[k], text),
        if (to < entries.length)
          note(entries.length - to == 1 ? '1 more waiting' : '${entries.length - to} more waiting'),
      ],
    );
  }

  Widget _tile(_Entry e, TextTheme text) {
    final batch = e.batch;
    if (e.index == -2) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, size: 20, color: AppColors.danger),
            const SizedBox(width: Space.m),
            Expanded(
              child: Text(
                batch.error ?? (sending ? "Couldn't be sent" : "Couldn't be received"),
                style: text.bodySmall?.copyWith(color: readableOn(AppColors.danger, AppColors.background)),
              ),
            ),
          ],
        ),
      );
    }
    if (e.index == -1) {
      // A batch the receiver can't list file by file: one row for all of it.
      final row = BatchFile(
        name: filesLabel(batch.files),
        size: batch.bytes,
        state: switch (batch.state) {
          BatchState.done => FileState.done,
          BatchState.moving => FileState.moving,
          _ => FileState.queued,
        },
      );
      return FileTile(row: row, sending: sending, batchState: batch.state);
    }
    return FileTile(
      key: ValueKey('file-${batch.id}-${e.index}'),
      row: batch.rows[e.index],
      sending: sending,
      batchState: batch.state,
      onSkip: onSkipFile == null ? null : () => onSkipFile!(batch, e.index),
    );
  }
}

/// One row of the list: a file of a batch, a batch that can't be listed, or (index -2) why
/// a batch failed.
class _Entry {
  const _Entry(this.batch, this.index);

  final Batch batch;
  final int index;

  /// Nothing more will happen to it.
  bool get finished {
    if (index < 0) return batch.state != BatchState.queued && batch.state != BatchState.moving;
    final row = batch.rows[index];
    final live = batch.state == BatchState.queued || batch.state == BatchState.moving;
    return !live || row.state == FileState.done || row.state == FileState.skipped;
  }
}

/// One file: its name, how far it is, and a cross to skip it while it is moving or waiting.
/// The cross goes once the file is through, or when the batch it belongs to is over.
class FileTile extends StatelessWidget {
  const FileTile({super.key, required this.row, required this.sending, required this.batchState, this.onSkip});

  final BatchFile row;
  final bool sending;
  final BatchState batchState;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final live = batchState == BatchState.queued || batchState == BatchState.moving;
    // A batch that ended leaves nothing moving: what hadn't finished is just not sent.
    final state = !live && row.state == FileState.moving ? FileState.queued : row.state;
    final skippable = live && onSkip != null && (state == FileState.queued || state == FileState.moving);
    final (icon, color) = switch (state) {
      FileState.done => (Icons.check_circle_rounded, AppColors.success),
      FileState.moving => (Icons.sync_rounded, AppColors.accent),
      FileState.skipped => (Icons.block_rounded, AppColors.warning),
      FileState.queued => (live ? Icons.schedule_rounded : Icons.block_rounded, AppColors.textSecondary),
    };
    final not = sending ? 'not sent' : 'not received';
    final detail = switch (state) {
      FileState.done => '${formatBytes(row.size)} · ${sending ? 'sent' : 'received'}',
      FileState.moving => '${formatBytes(row.bytes)} of ${formatBytes(row.size)}',
      FileState.skipped => 'Cancelled · $not',
      FileState.queued when live => '${formatBytes(row.size)} · waiting',
      FileState.queued when batchState == BatchState.cancelled => 'Cancelled · $not',
      FileState.queued => '${formatBytes(row.size)} · $not',
    };
    return Semantics(
      label: '${row.name}, $detail',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon, size: 24, color: color),
            const SizedBox(width: Space.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.name.split('/').last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 2),
                  if (state == FileState.moving) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: row.fraction,
                        minHeight: 5,
                        color: AppColors.accent,
                        backgroundColor: AppColors.accentSoft,
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                  Text(detail, style: text.bodySmall?.copyWith(color: AppColors.textSecondary)),
                ],
              ),
            ),
            // The cross takes room only while it is shown, so the rows don't shift when it goes.
            SizedBox(
              width: 40,
              child: skippable
                  ? IconButton(
                      onPressed: onSkip,
                      tooltip: 'Skip ${row.name.split('/').last}',
                      icon: const Icon(Icons.close_rounded, size: 22, color: AppColors.textSecondary),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// A phone on a Wi-Fi network shares its one radio with a direct link, which can slow a
/// transfer. Shown only while it is on one (and checked again every few seconds), with a
/// button to the Wi-Fi settings, so the person can disconnect from the network.
class RouterTip extends StatefulWidget {
  const RouterTip({super.key, required this.engine});

  final TransferEngine engine;

  @override
  State<RouterTip> createState() => _RouterTipState();
}

class _RouterTipState extends State<RouterTip> {
  var _onNetwork = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _look();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _look());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    final now = await widget.engine.onWifiNetwork();
    if (mounted && now != _onNetwork) setState(() => _onNetwork = now);
  }

  @override
  Widget build(BuildContext context) {
    if (!_onNetwork) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.l),
      child: Panel(
        padding: const EdgeInsets.fromLTRB(Space.m, Space.s, Space.s, Space.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(Icons.speed_rounded, size: 20, color: AppColors.warning),
                ),
                const SizedBox(width: Space.s),
                Expanded(
                  child: Text(
                    'For the fastest transfer, disconnect from the Wi-Fi network on both phones. '
                    'Keep Wi-Fi itself on: the direct link then gets the whole radio.',
                    style: text.bodyMedium,
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => widget.engine.fix(Need.wifi),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36)),
                child: const Text('Open Wi-Fi'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Connected to (phone) by USB cable": the two things to do with it, right on the home screen.
class CableCard extends StatelessWidget {
  const CableCard({super.key, required this.name, required this.onSend, required this.onReceive});

  final String name;
  final VoidCallback onSend;
  final VoidCallback onReceive;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Panel(
      padding: const EdgeInsets.fromLTRB(Space.m, Space.s, Space.s, Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.usb_rounded, size: 20, color: AppColors.accent),
              ),
              const SizedBox(width: Space.s),
              Expanded(
                child: Text(
                  'Connected to $name by USB cable. Send files, or open Receive to get them.',
                  style: text.bodyMedium,
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: Space.xs,
              children: [
                TextButton(
                  onPressed: onReceive,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36)),
                  child: const Text('Receive'),
                ),
                FilledButton(
                  onPressed: onSend,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: Space.l),
                  ),
                  child: const Text('Send files'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "A new version is available": asks first, since an update closes the app for a moment.
class UpdateOffer extends StatelessWidget {
  const UpdateOffer({super.key, required this.version, required this.onLater, required this.onUpdate});

  final String version;
  final VoidCallback onLater;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) =>
      _UpdateAsk(message: updateAvailableText(version), onLater: onLater, onUpdate: onUpdate);
}

/// What the update question says, in the home card and after a manual check alike.
String updateAvailableText(String version) => 'Nearvolt $version is available. Download and install it now?';

/// The question itself, kept small: the words, then the two answers under them.
class _UpdateAsk extends StatelessWidget {
  const _UpdateAsk({required this.message, required this.onLater, required this.onUpdate});

  final String message;
  final VoidCallback onLater;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Panel(
      padding: const EdgeInsets.fromLTRB(Space.m, Space.s, Space.s, Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.system_update_rounded, size: 20, color: AppColors.accent),
              ),
              const SizedBox(width: Space.s),
              Expanded(child: Text(message, style: text.bodyMedium)),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: Space.xs,
              children: [
                TextButton(
                  onPressed: onLater,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36)),
                  child: const Text('Later'),
                ),
                FilledButton(
                  onPressed: onUpdate,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: Space.l),
                  ),
                  child: const Text('Update'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _UpdateStep { checking, latest, available, downloading, installing, failed }

/// Checks for a new version when shown. When there is one it says so and asks; only
/// on Update does it download and install.
class UpdateCard extends StatefulWidget {
  const UpdateCard({
    super.key,
    required this.current,
    required this.check,
    required this.install,
    required this.onClose,
    this.onDone,
    this.ask = true,
  });

  /// The installed version.
  final String current;
  final Future<String?> Function() check;
  final Stream<double> Function() install;
  final VoidCallback onClose;

  /// Whether to ask before downloading. False when the user already said yes, for example
  /// to a background offer.
  final bool ask;

  /// Called once the check, and any install it started, has ended one way or another.
  final VoidCallback? onDone;

  @override
  State<UpdateCard> createState() => _UpdateCardState();
}

class _UpdateCardState extends State<UpdateCard> {
  var _step = _UpdateStep.checking;
  String? _version;
  double _progress = 0;
  String? _error;
  Timer? _dismiss;
  final _answer = Completer<bool>();

  /// How long "you're up to date" stays before it goes by itself. Anything the user
  /// has to act on or read (a failure, an install in progress) stays until closed.
  static const _latestFor = Duration(seconds: 4);

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _dismiss?.cancel();
    if (!_answer.isCompleted) _answer.complete(false);
    super.dispose();
  }

  Future<void> _run() async {
    try {
      await _checkAndInstall();
    } finally {
      widget.onDone?.call();
    }
  }

  Future<void> _checkAndInstall() async {
    try {
      final version = await widget.check();
      if (!mounted) return;
      if (version == null) {
        setState(() => _step = _UpdateStep.latest);
        _dismiss = Timer(_latestFor, widget.onClose);
        return;
      }
      _version = version;
      if (widget.ask) {
        // Never starts by itself: the user may be in the middle of something.
        setState(() => _step = _UpdateStep.available);
        if (!await _answer.future || !mounted) return;
      }
      setState(() => _step = _UpdateStep.downloading);
      // Reaching 1 means the APK is ready and Android is installing it; the stream
      // ends with an error if Android refuses.
      await for (final progress in widget.install()) {
        if (!mounted) continue;
        setState(() {
          _progress = progress;
          if (progress >= 1) _step = _UpdateStep.installing;
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _UpdateStep.failed;
        _error = friendlyPlatform(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final message = switch (_step) {
      _UpdateStep.checking => 'Checking for updates…',
      _UpdateStep.latest => 'Nearvolt ${widget.current} is the latest version.',
      _UpdateStep.available => updateAvailableText(_version ?? ''),
      _UpdateStep.downloading => 'Downloading version $_version…',
      _UpdateStep.installing =>
        'Installing version $_version. Nearvolt closes for a moment and opens again; if it doesn\'t, tap the notification.',
      _UpdateStep.failed => _error ?? "The update didn't finish. Try again.",
    };
    if (_step == _UpdateStep.available) {
      return _UpdateAsk(
        message: message,
        onLater: () {
          _answer.complete(false);
          widget.onClose();
        },
        onUpdate: () => _answer.complete(true),
      );
    }
    final busy = _step == _UpdateStep.checking || _step == _UpdateStep.installing;
    return Panel(
      padding: const EdgeInsets.fromLTRB(Space.l, Space.m, Space.s, Space.m),
      child: Row(
        children: [
          Icon(
            _step == _UpdateStep.failed ? Icons.error_outline_rounded : Icons.system_update_rounded,
            color: _step == _UpdateStep.failed ? AppColors.danger : AppColors.accent,
          ),
          const SizedBox(width: Space.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: text.bodyMedium),
                if (_step == _UpdateStep.downloading) ...[
                  const SizedBox(height: Space.s),
                  LinearProgressIndicator(
                    value: _progress,
                    color: AppColors.accent,
                    backgroundColor: AppColors.surfaceMuted,
                    borderRadius: BorderRadius.circular(Radii.button),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: Space.s),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(Space.m),
              child: SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
              ),
            )
          else if (_step != _UpdateStep.downloading)
            IconButton(
              onPressed: widget.onClose,
              tooltip: 'Close',
              icon: const Icon(Icons.close_rounded, color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }
}
