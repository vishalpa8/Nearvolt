import 'package:material_ui/material_ui.dart';

import '../engine/engine.dart';
import '../engine/messages.dart';
import '../engine/models.dart';
import '../theme.dart';
import '../ui/format.dart';
import '../ui/templates.dart';

/// Lock a PDF with a password, or unlock one. Works on this phone only; the original is
/// never changed, the result is a new file in the Nearvolt folder of Downloads.
class PdfPage extends StatefulWidget {
  const PdfPage({super.key, required this.engine});

  final TransferEngine engine;

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  PdfPick? _pdf;
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  var _show = false;
  var _busy = false;

  /// Why the last pick or attempt failed.
  String? _problem;

  /// The saved file, once done, and whether it was locked.
  String? _saved;
  var _lockedIt = true;

  @override
  void initState() {
    super.initState();
    _password.addListener(_changed);
    _repeat.addListener(_changed);
  }

  @override
  void dispose() {
    _drop();
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  void _changed() => setState(() => _problem = _busy ? _problem : null);

  void _drop() {
    if (_pdf case final old?) widget.engine.releasePdf(old);
    _pdf = null;
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    PdfPick? picked;
    String? problem;
    try {
      picked = await widget.engine.pickPdf();
    } on PdfException catch (e) {
      problem = pdfFailureText(e.failure);
    } catch (_) {
      problem = pdfFailureText(PdfFailure.unreadable);
    }
    if (!mounted) return;
    if (picked == null && problem == null) {
      setState(() => _busy = false); // backed out: keep what was there
      return;
    }
    // Typing clears a problem, so the fields are emptied first.
    _password.clear();
    _repeat.clear();
    setState(() {
      _busy = false;
      _drop();
      _pdf = picked;
      _problem = problem;
      _saved = null;
    });
  }

  bool get _ready {
    final pdf = _pdf;
    if (pdf == null || _busy || _password.text.isEmpty) return false;
    return pdf.locked || _password.text == _repeat.text;
  }

  Future<void> _run() async {
    final pdf = _pdf;
    if (pdf == null || !_ready) return;
    final lock = !pdf.locked;
    setState(() {
      _busy = true;
      _problem = null;
    });
    String? saved;
    String? problem;
    try {
      saved = await widget.engine.protectPdf(pdf, _password.text, lock: lock);
    } on PdfException catch (e) {
      problem = pdfFailureText(e.failure);
    } catch (_) {
      problem = pdfFailureText(PdfFailure.unreadable);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
      if (saved != null) {
        _saved = saved;
        _lockedIt = lock;
        _password.clear();
        _repeat.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final body = _saved != null ? _done(text) : (_pdf == null ? _empty(text) : _form(text, _pdf!));
    return PageScaffold(
      title: 'PDF lock',
      onBack: () => Navigator.of(context).maybePop(),
      body: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: body,
          ),
        ),
      ),
      bottom: _bottom(),
    );
  }

  Widget _bottom() {
    final pdf = _pdf;
    if (_saved != null) {
      return Row(
        children: [
          Expanded(
            child: OutlinedButton(onPressed: _pick, child: const Text('Another PDF')),
          ),
          const SizedBox(width: Space.m),
          Expanded(
            child: FilledButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Done')),
          ),
        ],
      );
    }
    if (pdf == null) {
      return FilledButton(onPressed: _busy ? null : _pick, child: const Text('Choose a PDF'));
    }
    return FilledButton(
      onPressed: _ready ? _run : null,
      child: Text(_busy ? (pdf.locked ? 'Unlocking…' : 'Locking…') : (pdf.locked ? 'Unlock PDF' : 'Lock PDF')),
    );
  }

  Widget _empty(TextTheme text) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Container(
        width: 72,
        height: 72,
        decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.accentSoft),
        child: const Icon(Icons.lock_outline_rounded, size: 32, color: AppColors.accent),
      ),
      const SizedBox(height: Space.xl),
      Text('Lock or unlock a PDF', style: text.titleLarge, textAlign: TextAlign.center),
      const SizedBox(height: Space.s),
      Text(
        'Choose a PDF and give it a password, or open one that has a password. '
        'It all happens on this phone.',
        style: text.bodyMedium?.copyWith(color: AppColors.textSecondary),
        textAlign: TextAlign.center,
      ),
      if (_problem case final problem?) ...[const SizedBox(height: Space.l), _Problem(problem)],
    ],
  );

  Widget _form(TextTheme text, PdfPick pdf) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: Space.l),
      Container(
        padding: const EdgeInsets.all(Space.l),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            const Icon(Icons.picture_as_pdf_rounded, color: AppColors.accent),
            const SizedBox(width: Space.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(pdf.name.split('/').last, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                  const SizedBox(height: 2),
                  Text(formatBytes(pdf.size), style: text.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: Space.s),
            _Chip(pdf.locked ? 'Locked' : 'Not locked', pdf.locked),
          ],
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(onPressed: _busy ? null : _pick, child: const Text('Choose a different PDF')),
      ),
      const SizedBox(height: Space.s),
      _field(_password, 'Password', done: pdf.locked),
      if (!pdf.locked) ...[const SizedBox(height: Space.m), _field(_repeat, 'Repeat password', done: true)],
      const SizedBox(height: Space.m),
      if (_problem case final problem?)
        _Problem(problem)
      else if (!pdf.locked && _repeat.text.isNotEmpty && _password.text != _repeat.text)
        const _Problem("The two passwords don't match.")
      else
        Text(
          pdf.locked
              ? 'The unlocked copy has no password. Your locked PDF stays as it is.'
              : 'Opens in any PDF app with this password. Nearvolt can\'t recover it if you forget it.',
          style: text.bodySmall,
        ),
    ],
  );

  Widget _field(TextEditingController controller, String label, {required bool done}) => TextField(
    controller: controller,
    obscureText: !_show,
    enabled: !_busy,
    autocorrect: false,
    enableSuggestions: false,
    textInputAction: done ? TextInputAction.done : TextInputAction.next,
    onSubmitted: done ? (_) => _run() : null,
    decoration: InputDecoration(
      labelText: label,
      suffixIcon: IconButton(
        tooltip: _show ? 'Hide password' : 'Show password',
        onPressed: () => setState(() => _show = !_show),
        icon: Icon(_show ? Icons.visibility_off_rounded : Icons.visibility_rounded),
      ),
    ),
  );

  Widget _done(TextTheme text) {
    final name = _saved!.split(RegExp(r'[/\\]')).last;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.success.withValues(alpha: 0.14)),
          child: const Icon(Icons.check_rounded, size: 36, color: AppColors.success),
        ),
        const SizedBox(height: Space.xl),
        Text(_lockedIt ? 'PDF locked' : 'PDF unlocked', style: text.titleLarge, textAlign: TextAlign.center),
        const SizedBox(height: Space.s),
        Text('Saved as $name', style: text.bodyLarge, textAlign: TextAlign.center),
        const SizedBox(height: 2),
        Text('in Downloads/Nearvolt', style: text.bodySmall, textAlign: TextAlign.center),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.label, this.locked);

  final String label;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final color = locked ? AppColors.accent : AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.m, vertical: Space.xs),
      decoration: BoxDecoration(
        color: locked ? AppColors.accentSoft : AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(Radii.button),
      ),
      child: Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color)),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final color = readableOn(AppColors.danger, AppColors.background);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 20, color: color),
        const SizedBox(width: Space.s),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color)),
        ),
      ],
    );
  }
}
