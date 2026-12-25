import 'dart:io';
import 'dart:ui';

/// Writes a PDF with one page per entry of [sizes] (in points), each saying
/// "Page N words here" near its top and framed by a thin border, with real,
/// extractable text. Built here so the repository carries no binary fixture.
File writeSmallPdf(File file, List<Size> sizes, {int lines = 1}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count ${sizes.length} /Kids '
        '[${[for (var i = 0; i < sizes.length; i++) '${4 + i * 2} 0 R'].join(' ')}] >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman >>',
  ];
  for (final (i, size) in sizes.indexed) {
    final w = size.width.round(), h = size.height.round();
    final text = StringBuffer('0.6 G 6 6 ${w - 12} ${h - 12} re S\n'
        'BT /F1 24 Tf 40 ${h - 60} Td (Page ${i + 1} words here) Tj ET\n');
    for (var line = 1; line < lines; line++) {
      final y = h - 80 - line * 15;
      if (y < 40) break;
      text.write('BT /F1 11 Tf 40 $y Td (Line $line of page ${i + 1}, a plain '
          'sentence about nothing in particular.) Tj ET\n');
    }
    objects
      ..add('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $w $h] '
          '/Contents ${5 + i * 2} 0 R '
          '/Resources << /Font << /F1 3 0 R >> >> >>')
      ..add('<< /Length ${text.length} >>\nstream\n${text}endstream');
  }
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (i, object) in objects.indexed) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xref\n%%EOF\n');
  return file..writeAsBytesSync(out.toString().codeUnits);
}
