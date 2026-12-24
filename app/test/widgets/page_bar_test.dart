// The bar-topped page: what it tells a phone about its status bar.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/widgets/page_bar.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('no strip behind the clock, ${brightness.name}',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: const Scaffold(
          body: PageWithBar(bar: PageBar(children: []), body: SizedBox()),
        ),
      ));
      final style = SystemChrome.latestStyle!;
      expect(style.statusBarColor, Colors.transparent);
      expect(style.statusBarIconBrightness,
          brightness == Brightness.dark ? Brightness.light : Brightness.dark);
    });
  }
}
