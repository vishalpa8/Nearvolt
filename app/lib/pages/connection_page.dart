import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../engine/engine.dart';
import '../engine/messages.dart';
import '../engine/models.dart';
import '../theme.dart';
import '../ui/atoms.dart';
import '../ui/organisms.dart';
import '../ui/templates.dart';

/// One open connection, on either phone: how it's doing, the batch on the move
/// and every batch so far. The sender adds files here; either phone disconnects.
class ConnectionPage extends StatefulWidget {
  const ConnectionPage({
    super.key,
    required this.engine,
    required this.updates,
    required this.initial,
    required this.sending,
    this.files,
  });

  final TransferEngine engine;
  final Stream<Connection> updates;
  final Connection initial;
  final bool sending;

  /// Chosen before connecting: sent as soon as the connection is fully set up.
  final Selection? files;

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

class _ConnectionPageState extends State<ConnectionPage> {
  late Connection _c = widget.initial;
  late final StreamSubscription<Connection> _sub;
  var _leaving = false;

  /// The engine has already been told to end this connection.
  var _disconnected = false;
  late var _pending = widget.files;

  @override
  void initState() {
    super.initState();
    _sub = widget.updates.listen(_update, onDone: _updatesEnded);
    _update(_c);
  }

  /// The connection's events stopped without saying it ended (the engine behind it is
  /// gone). The screen must not keep claiming to be connected, with buttons that do nothing.
  void _updatesEnded() {
    if (!mounted || !_c.open) return;
    setState(() => _c = _c.copyWith(phase: LinkPhase.ended));
  }

  void _update(Connection c) {
    // Files chosen first wait for the connection to be fully set up. A code, if there was
    // one, was compared on the receiver's screen when it accepted.
    if (c.phase == LinkPhase.connected) _sendPending();
    if (mounted) setState(() => _c = c);
  }

  void _sendPending() {
    final files = _pending;
    if (files == null) return;
    _pending = null;
    try {
      widget.engine.queue(files);
    } on Object {
      _tell(connectionEnded);
    }
  }

  void _tell(String message) {
    if (mounted) showNote(context, message);
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  Future<void> _add() async {
    final kind = await showPickMenu(context);
    if (kind == null || !mounted) return;
    final engine = widget.engine;
    final selection = await pickSelection(context, engine, kind);
    if (selection == null) return;
    if (selection.skipped > 0) _tell(leftOut(selection.skipped));
    if (selection.files.isEmpty) return;
    try {
      engine.queue(selection);
    } on Object {
      _tell(connectionEnded);
    }
  }

  /// Before the other phone has accepted there's nothing to disconnect from, so
  /// leaving just cancels; only a connection that was set up asks first.
  Future<void> _disconnect() async {
    if (_c.phase != LinkPhase.connected) {
      // The screen goes at once; the engine finishes cleaning up in the background,
      // even if it's still in the middle of joining a network.
      _disconnected = true;
      widget.engine.disconnect();
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Disconnect from ${_c.peer}?'),
        content: Text(
          widget.sending
              ? 'Files already sent stay on ${_c.peer}. A file still being sent is cancelled.'
              : 'Files that have finished arriving stay. A file still arriving is removed.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Stay connected')),
          // The one that ends something is red, so it is not mistaken for staying.
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: readableOn(AppColors.danger, AppColors.surface)),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _leaving = true);
    widget.engine.disconnect();
  }

  static bool _live(Batch b) => b.state == BatchState.queued || b.state == BatchState.moving;

  /// Asks first, then cancels every file that isn't through yet, in every batch still
  /// going. Files that already arrived stay.
  Future<void> _cancelAll() async {
    final live = _c.batches.where(_live).toList();
    final left = live.fold(
      0,
      (sum, b) =>
          sum +
          (b.rows.isEmpty
              ? b.files
              : b.rows.where((r) => r.state != FileState.done && r.state != FileState.skipped).length),
    );
    final sure = await _confirm(
      title: 'Cancel what is left?',
      body:
          '${left == 1 ? '1 file' : '$left files'} that haven\'t finished won\'t be ${widget.sending ? 'sent' : 'received'}. '
          'Files that already finished stay.',
      stay: 'Keep going',
      end: 'Cancel',
    );
    if (sure != true || !mounted) return;
    for (final batch in live) {
      widget.engine.cancelBatch(batch.id);
    }
  }

  /// Asks first, then leaves one file out. Everything else carries on.
  Future<void> _skipFile(Batch batch, int file) async {
    final name = batch.rows[file].name.split('/').last;
    final sure = await _confirm(
      title: 'Skip $name?',
      body: 'Only this file is left out. The other files carry on.',
      stay: 'Keep going',
      end: 'Skip file',
    );
    if (sure != true || !mounted) return;
    if (!widget.engine.skipFile(batch.id, file)) {
      showNote(
        context,
        'The other phone needs the latest Nearvolt to skip a single file. Cancel stops everything that is left.',
      );
    }
  }

  Future<bool?> _confirm({required String title, required String body, required String stay, required String end}) =>
      showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep going')),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: TextButton.styleFrom(foregroundColor: readableOn(AppColors.danger, AppColors.surface)),
              child: Text(end),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final c = _c;
    final (status, color) = switch (c.phase) {
      LinkPhase.connecting ||
      LinkPhase.waiting ||
      LinkPhase.reconnecting when _leaving => ('Cancelling…', AppColors.warning),
      LinkPhase.connecting => ('Connecting…', AppColors.accent),
      LinkPhase.waiting => ('Waiting for ${c.peer} to accept', AppColors.accent),
      LinkPhase.connected when _leaving => ('Disconnecting…', AppColors.warning),
      LinkPhase.connected => (['Connected', if (c.link.isNotEmpty) c.link, 'Encrypted'].join(' · '), AppColors.success),
      LinkPhase.reconnecting => ('Link dropped · Reconnecting…', AppColors.warning),
      LinkPhase.ended => (c.endedByPeer ? '${c.peer} disconnected' : 'Disconnected', AppColors.textSecondary),
      LinkPhase.failed => ('Connection failed', AppColors.danger),
    };
    return PopScope(
      // Only a connection that was set up asks first; before that, Back just cancels.
      canPop: !c.open || c.phase != LinkPhase.connected,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _disconnect();
        } else if (c.open && !_disconnected) {
          widget.engine.disconnect();
        }
      },
      child: PageScaffold(
        body: ListView(
          padding: const EdgeInsets.only(top: Space.l, bottom: Space.xl),
          children: [
            Text(
              widget.sending ? 'Sending to' : 'Receiving from',
              style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 2),
            Text(c.peer, style: text.titleLarge),
            const SizedBox(height: Space.m),
            Align(
              alignment: Alignment.centerLeft,
              child: Pill(label: status, color: color),
            ),
            const SizedBox(height: Space.xxl),
            _middle(context, c),
            if (c.batches.isNotEmpty) ...[
              const SizedBox(height: Space.xl),
              Row(
                children: [
                  Text('Files', style: text.titleMedium),
                  const Spacer(),
                  // Everything not through yet; what already arrived stays.
                  if (c.open && c.batches.any(_live))
                    OutlinedButton(
                      onPressed: _cancelAll,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: readableOn(AppColors.danger, AppColors.background),
                        side: BorderSide(color: AppColors.danger.withValues(alpha: 0.6)),
                        minimumSize: const Size(0, 38),
                        padding: const EdgeInsets.symmetric(horizontal: Space.xl),
                      ),
                      child: const Text('Cancel'),
                    ),
                ],
              ),
              const SizedBox(height: Space.xs),
              FileList(
                batches: c.batches,
                sending: widget.sending,
                // Nothing to skip once the connection is over.
                onSkipFile: c.open ? _skipFile : null,
              ),
            ],
          ],
        ),
        bottom: !c.open
            ? FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done'))
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Files can be added once the connection is set up, not before.
                  if (widget.sending && c.phase == LinkPhase.connected)
                    FilledButton.icon(
                      onPressed: _leaving ? null : _add,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Add files'),
                    ),
                  const SizedBox(height: Space.s),
                  TextButton(
                    onPressed: _leaving ? null : _disconnect,
                    child: Text(switch (c.phase) {
                      LinkPhase.connected => 'Disconnect',
                      LinkPhase.reconnecting => 'Stop reconnecting',
                      _ => 'Cancel',
                    }),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _middle(BuildContext context, Connection c) {
    final text = Theme.of(context).textTheme;
    final p = c.progress;
    if (c.phase == LinkPhase.waiting && c.code != null) {
      return CodeBadge(code: c.code!, caption: 'Check that ${c.peer} shows the same code, then accept there');
    }
    if (p != null && c.open) {
      return TransferSummary(
        progress: p,
        moving: c.batches.expand((b) => b.rows).where((r) => r.state == FileState.moving).length,
        reconnecting: c.phase == LinkPhase.reconnecting,
      );
    }
    final (icon, line) = switch (c.phase) {
      LinkPhase.connecting => (Icons.link_rounded, 'Setting up a direct, encrypted link.'),
      LinkPhase.waiting => (Icons.hourglass_top_rounded, 'Waiting for ${c.peer} to accept on their phone.'),
      LinkPhase.reconnecting => (Icons.sync_rounded, 'Nothing is lost: it picks up where it stopped.'),
      LinkPhase.ended => (Icons.link_off_rounded, endedLine(sending: widget.sending, batches: c.batches)),
      LinkPhase.failed => (Icons.error_outline_rounded, c.error ?? friendlyFailure(null)),
      LinkPhase.connected when widget.sending => (
        Icons.add_circle_outline_rounded,
        'Add files to send them to ${c.peer}.',
      ),
      LinkPhase.connected => (Icons.download_rounded, 'Files ${c.peer} sends appear here.'),
    };
    return Panel(
      child: Row(
        children: [
          Icon(icon, color: AppColors.textSecondary),
          const SizedBox(width: Space.m),
          Expanded(child: Text(line, style: text.bodyMedium)),
        ],
      ),
    );
  }
}
