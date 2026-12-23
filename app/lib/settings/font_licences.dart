import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Adds the bundled fonts to the licence list behind the About dialog. The SIL
/// Open Font License asks for its text to travel with the font.
void registerFontLicences() {
  const fonts = {
    'Hanken Grotesk': 'HankenGrotesk',
    'Wix Madefor Text': 'WixMadeforText',
    'Wix Madefor Display': 'WixMadeforDisplay',
    'Instrument Sans': 'InstrumentSans',
    'Young Serif': 'YoungSerif',
    'Grenze Gotisch': 'GrenzeGotisch',
  };
  LicenseRegistry.addLicense(() async* {
    for (final MapEntry(key: name, value: file) in fonts.entries) {
      final text = await rootBundle.loadString('assets/fonts/$file-OFL.txt');
      yield LicenseEntryWithLineBreaks([name], text);
    }
  });
}
