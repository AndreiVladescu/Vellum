import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/import/csv_export_dialog.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

void main() {
  Future<void> open(WidgetTester tester, CsvExportScope scope) =>
      tester.pumpWidget(MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('en'),
        home: CsvExportDialog(scope: scope),
      ));

  testWidgets('with nothing to narrow to, only asks what to include',
      (tester) async {
    await open(tester, const CsvExportScope());
    expect(find.byType(RadioListTile<Object>), findsNothing);
    expect(find.text('The whole library'), findsNothing);
    expect(find.text('Include my private notes'), findsOneWidget);
    expect(find.text('Include books in the trash'), findsOneWidget);
  });

  testWidgets('a selection is chosen first, and offers no trash',
      (tester) async {
    await open(tester, const CsvExportScope(selected: {'a', 'b'}));
    expect(find.text('The 2 selected books'), findsOneWidget);
    expect(find.text('Include books in the trash'), findsNothing);
    await tester.tap(find.text('The whole library'));
    await tester.pump();
    expect(find.text('Include books in the trash'), findsOneWidget);
  });

  testWidgets('a filtered shelf is offered but not chosen', (tester) async {
    await open(tester, const CsvExportScope(shown: {'a'}));
    expect(find.text('The book shown now'), findsOneWidget);
    expect(find.text('Include books in the trash'), findsOneWidget);
  });
}
