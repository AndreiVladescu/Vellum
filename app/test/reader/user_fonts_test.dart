import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/reader_settings.dart';
import 'package:vellum/reader/user_fonts.dart';
import 'package:vellum/reader/user_fonts_section.dart';

/// The smallest file that passes for a font: real table headers, a real
/// `name` table and nothing inside the others.
File fakeFont(Directory dir, String file, String family, String style,
    {String magic = '\x00\x01\x00\x00'}) {
  final records = [(1, family), (2, style)];
  final strings = BytesBuilder();
  final name = BytesBuilder();
  List<int> u16(int v) => [v >> 8, v & 0xff];
  List<int> u32(int v) => [...u16(v >> 16), ...u16(v & 0xffff)];
  name.add([...u16(0), ...u16(records.length), ...u16(6 + 12 * records.length)]);
  for (final (id, text) in records) {
    final bytes = [for (final c in text.codeUnits) ...u16(c)];
    name.add([
      ...u16(3), ...u16(1), ...u16(0x409), ...u16(id), //
      ...u16(bytes.length), ...u16(strings.length),
    ]);
    strings.add(bytes);
  }
  name.add(strings.takeBytes());
  final tables = {
    'cmap': [0, 0, 0, 0],
    'glyf': [0, 0, 0, 0],
    'head': [0, 0, 0, 0],
    'name': name.takeBytes(),
  };
  final out = BytesBuilder()
    ..add(magic.codeUnits)
    ..add([...u16(tables.length), 0, 0, 0, 0, 0, 0]);
  var offset = 12 + 16 * tables.length;
  for (final e in tables.entries) {
    out.add([
      ...e.key.codeUnits, 0, 0, 0, 0, ...u32(offset), ...u32(e.value.length), //
    ]);
    offset += e.value.length;
  }
  for (final bytes in tables.values) {
    out.add(bytes);
  }
  return File('${dir.path}/$file')..writeAsBytesSync(out.takeBytes());
}

/// A real font shipped with the app.
File realFont(String name) => File('assets/fonts/$name.ttf');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Directory data;
  late UserFonts fonts;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_fonts');
    data = Directory('${dir.path}/data')..createSync();
    fonts = UserFonts(data);
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<FontProblem?> problemWith(File file) async {
    try {
      await fonts.add(file);
      return null;
    } on FontProblemException catch (e) {
      return e.problem;
    }
  }

  test('reads a real font\'s own name, whatever the file is called', () async {
    final renamed = realFont('YoungSerif').copySync('${dir.path}/x123.ttf');
    expect(await fonts.add(renamed), 'Young Serif');
    final font = (await fonts.list()).single;
    expect(font.name, 'Young Serif');
    expect(font.files.single.parent.path, fonts.directory.path);
  });

  test('several weights of one family are one entry', () async {
    await fonts.add(fakeFont(dir, 'a.ttf', 'Lexie', 'Regular'));
    await fonts.add(fakeFont(dir, 'b.ttf', 'Lexie', 'Bold'));
    // The same weight again replaces it.
    await fonts.add(fakeFont(dir, 'c.ttf', 'Lexie', 'Bold'));
    final font = (await fonts.list()).single;
    expect(font.styles, ['Bold', 'Regular']);
    expect(font.files, hasLength(2));

    await fonts.remove('Lexie');
    expect(await fonts.list(), isEmpty);
    expect(fonts.directory.listSync(), isEmpty);
  });

  test('refuses web fonts, junk, cut-off and huge files', () async {
    File bytes(String name, List<int> b) =>
        File('${dir.path}/$name')..writeAsBytesSync(b);
    expect(
        await problemWith(
            bytes('a.woff', [...'wOFF'.codeUnits, ...List.filled(40, 0)])),
        FontProblem.webFont);
    expect(
        await problemWith(
            bytes('a.woff2', [...'wOF2'.codeUnits, ...List.filled(40, 0)])),
        FontProblem.webFont);
    expect(await problemWith(bytes('b.ttf', 'not a font at all'.codeUnits)),
        FontProblem.notAFont);
    expect(await problemWith(bytes('c.ttf', [])), FontProblem.notAFont);
    final whole = realFont('YoungSerif').readAsBytesSync();
    expect(await problemWith(bytes('d.ttf', whole.sublist(0, 2000))),
        FontProblem.notAFont);
    File('${dir.path}/e.ttf').openSync(mode: FileMode.write)
      ..truncateSync(UserFonts.maxBytes + 1)
      ..closeSync();
    expect(await problemWith(File('${dir.path}/e.ttf')), FontProblem.tooLarge);
    expect(await problemWith(File('${dir.path}/gone.ttf')),
        FontProblem.unreadable);
    expect(await fonts.list(), isEmpty);
  });

  test('a chosen font is used, and remembered', () async {
    await fonts.add(realFont('YoungSerif'));
    final settings = await ReaderSettings.load(dataDir: data);
    expect(settings.bodyTextStyle().fontFamily, 'serif');
    expect(await settings.setCustomFont('Young Serif'), isTrue);
    expect(settings.bodyTextStyle().fontFamily, startsWith('user:Young Serif'));

    final again = await ReaderSettings.load(dataDir: data);
    expect(again.customFont, 'Young Serif');
    expect(again.unusableFont, isNull);

    await again.setFont(ReaderFont.sans);
    expect(again.customFont, isNull);
    expect(again.bodyTextStyle().fontFamily, 'sans-serif');
  });

  test('a missing or broken font falls back to the default, once', () async {
    for (final break_ in [
      (File f) => f.deleteSync(),
      (File f) => f.writeAsStringSync('garbage'),
    ]) {
      await fonts.add(realFont('YoungSerif'));
      final settings = await ReaderSettings.load(dataDir: data);
      await settings.setCustomFont('Young Serif');
      break_((await fonts.list()).single.files.single);

      final opened = await ReaderSettings.load(dataDir: data);
      expect(opened.unusableFont, 'Young Serif');
      expect(opened.customFont, isNull);
      expect(opened.bodyTextStyle().fontFamily, 'serif');
      expect((await ReaderSettings.load(dataDir: data)).unusableFont, isNull);
      if (fonts.directory.existsSync()) {
        fonts.directory.deleteSync(recursive: true);
      }
    }
  });

  test('removing the font in use goes back to the generic family', () async {
    await fonts.add(realFont('YoungSerif'));
    final settings = await ReaderSettings.load(dataDir: data);
    await settings.setCustomFont('Young Serif');
    await settings.removeCustomFont('Young Serif');
    expect(settings.customFont, isNull);
    expect(settings.bodyTextStyle().fontFamily, 'serif');
  });

  testWidgets('the options add, refuse and remove fonts', (tester) async {
    Future<void> settle() async {
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    final woff = File('${dir.path}/web.woff')..writeAsStringSync('wOFF        ');
    late ReaderSettings settings;
    await tester.runAsync(
        () async => settings = await ReaderSettings.load(dataDir: data));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => TypefaceSection(
            settings: settings,
            pickFiles: () async =>
                [woff.path, realFont('YoungSerif').path],
          ),
        ),
      ),
    ));
    await settle();

    await tester.tap(find.text('Add font'));
    await settle();
    expect(find.textContaining('web.woff: web fonts'), findsOneWidget);
    expect(settings.customFont, 'Young Serif');
    final preview = tester.widget<Text>(find.textContaining('ă â î ș ț'));
    expect(preview.style!.fontFamily, startsWith('user:Young Serif'));

    await tester.tap(find.byTooltip('Remove'));
    await settle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settle();
    expect(find.text('Young Serif'), findsNothing);
    expect(settings.customFont, isNull);
  });
}
