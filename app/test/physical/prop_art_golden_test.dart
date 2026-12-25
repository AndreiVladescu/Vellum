// Renders every decoration side by side and writes it out, so the drawing can be
// *looked at* rather than only asserted on. Not a golden test — there is no
// committed reference image — just a way to see the set as a whole: matching
// the room, then each in its natural colour, in a light theme and a dark one.
//
//   flutter test test/physical/prop_art_golden_test.dart
//
// The PNGs land in build/prop_art_light.png and build/prop_art_dark.png. No
// labels: `flutter test` has no real font. They are in `PropKind.values` order.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/settings/app_look.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('draw the whole set for inspection, ${brightness.name}',
        (tester) async {
      tester.view.physicalSize = const Size(1500, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      final scheme = lookTheme(AppLook.vellum, brightness).colorScheme;

      Widget piece(PropKind kind, Color? chosen) {
        final px = kind.place == PropPlace.shelf ? 450.0 : 220.0;
        return Padding(
          padding: EdgeInsets.only(bottom: kind.height * kind.overhang * px),
          child: SizedBox(
            width: kind.width * px,
            height: kind.height * px,
            child: PropArt(kind: kind, color: scheme.tertiary, chosen: chosen),
          ),
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: scheme.surface,
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  for (final own in [false, true])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 32),
                      child: Wrap(
                        spacing: 24,
                        runSpacing: 16,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        children: [
                          for (final kind in PropKind.values)
                            piece(kind,
                                own ? Color(kind.natural.argb) : null),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final out = File('build/prop_art_${brightness.name}.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(bytes!.buffer.asUint8List());
        // ignore: avoid_print
        print('wrote ${out.path}');
      });
    });
  }
}
