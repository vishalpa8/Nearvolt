import 'dart:ui' show Size;

import 'package:flutter/widgets.dart' show EditableText;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show FilledButton;
import 'package:nearvolt/app.dart';
import 'package:nearvolt/engine/messages.dart';
import 'package:nearvolt/engine/models.dart';

import 'fake_engine.dart';

void main() {
  late FakeEngine engine;

  setUp(() => engine = FakeEngine());

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(NearvoltApp(engine: engine, profile: profile));
    await tester.pump();
    await tester.tap(find.text('PDF lock'));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester) async {
    await tester.tap(find.text('Choose a PDF'));
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, List<String> values) async {
    final fields = find.byType(EditableText);
    for (var i = 0; i < values.length; i++) {
      await tester.enterText(fields.at(i), values[i]);
      await tester.pump();
    }
  }

  testWidgets('the home screen has a PDF lock card that opens the page', (tester) async {
    await open(tester);
    expect(find.text('Lock or unlock a PDF'), findsOneWidget);
    expect(find.text('Choose a PDF'), findsOneWidget);
  });

  testWidgets('a PDF without a password is locked once the same password is typed twice', (tester) async {
    await open(tester);
    await choose(tester);
    expect(find.text('invoice.pdf'), findsOneWidget);
    expect(find.text('Not locked'), findsOneWidget);
    expect(find.text('Lock PDF'), findsOneWidget);

    await enter(tester, ['secret', 'secre']);
    expect(find.text("The two passwords don't match."), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Lock PDF')).onPressed, isNull);

    await enter(tester, ['secret', 'secret']);
    await tester.tap(find.text('Lock PDF'));
    await tester.pumpAndSettle();
    expect(engine.protected, [('secret', true)]);
    expect(find.text('PDF locked'), findsOneWidget);
    expect(find.text('Saved as invoice-locked.pdf'), findsOneWidget);
    expect(find.text('in Downloads/Nearvolt'), findsOneWidget);
  });

  testWidgets('a locked PDF asks for one password, says when it is wrong and opens with the right one', (tester) async {
    engine.pdf = const PdfPick(token: 4, name: 'bank/statement.pdf', size: 900, locked: true);
    await open(tester);
    await choose(tester);
    expect(find.text('Locked'), findsOneWidget);
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.text('statement.pdf'), findsOneWidget);

    await enter(tester, ['wrong']);
    await tester.tap(find.text('Unlock PDF'));
    await tester.pumpAndSettle();
    expect(find.text(pdfFailureText(PdfFailure.wrongPassword)), findsOneWidget);
    expect(find.text('Unlock PDF'), findsOneWidget);

    await enter(tester, ['right']);
    expect(find.text(pdfFailureText(PdfFailure.wrongPassword)), findsNothing);
    await tester.tap(find.text('Unlock PDF'));
    await tester.pumpAndSettle();
    expect(find.text('PDF unlocked'), findsOneWidget);
    expect(find.text('Saved as statement-unlocked.pdf'), findsOneWidget);
  });

  testWidgets('the button waits for a password', (tester) async {
    await open(tester);
    await choose(tester);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Lock PDF')).onPressed, isNull);
  });

  testWidgets('a file that is not a PDF is explained, and backing out changes nothing', (tester) async {
    engine.pdfPickFails = PdfFailure.notPdf;
    await open(tester);
    await choose(tester);
    expect(find.text(pdfFailureText(PdfFailure.notPdf)), findsOneWidget);
    expect(find.text('Choose a PDF'), findsOneWidget);

    engine
      ..pdfPickFails = null
      ..pdf = null;
    await choose(tester);
    expect(find.text('Choose a PDF'), findsOneWidget);
  });

  testWidgets('choosing another PDF gives the first one back and clears the passwords', (tester) async {
    await open(tester);
    await choose(tester);
    await enter(tester, ['secret', 'secret']);
    await tester.tap(find.text('Choose a different PDF'));
    await tester.pumpAndSettle();
    expect(engine.pdfReleased, 1);
    final fields = tester.widgetList<EditableText>(find.byType(EditableText)).toList();
    expect(fields.map((f) => f.controller.text), ['', '']);
  });

  testWidgets('leaving the page gives the PDF back', (tester) async {
    await open(tester);
    await choose(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(engine.pdfReleased, 1);
  });

  testWidgets('passwords are hidden until the eye is tapped', (tester) async {
    await open(tester);
    await choose(tester);
    expect(tester.widgetList<EditableText>(find.byType(EditableText)).every((f) => f.obscureText), isTrue);
    await tester.tap(find.byTooltip('Show password').first);
    await tester.pump();
    expect(tester.widgetList<EditableText>(find.byType(EditableText)).every((f) => !f.obscureText), isTrue);
  });
}
