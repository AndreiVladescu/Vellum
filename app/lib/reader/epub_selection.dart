/// From what is selected on the page to where it stands in the chapter's text.
///
/// The page and [stripHtml] lay the same words out differently: paragraphs are
/// separate pieces of text on the page, with nothing between them, and are one
/// space apart in the plain text. So an offset counted on the page is not an
/// offset in the text — it falls one short with every paragraph passed. What
/// both agree on is the letters, whitespace left out, and those are what is
/// counted and compared here.
library;

import 'package:flutter/rendering.dart';

/// A passage of a chapter's plain text: `text.substring(start, end)`, as
/// [quote].
typedef LocatedText = ({int start, int end, String quote});

final _space = RegExp(r'\s');
final _spaces = RegExp(r'\s+');

/// Stands in a paragraph's text for a widget set into the line.
const _placeholder = '\uFFFC';

/// Finds [selected], the words as the page gave them, in [plain], the chapter's
/// text. [lettersBefore] is how many letters ([lettersIn]) the page has before
/// the selection; it picks the occurrence meant when the words come up more
/// than once.
///
/// Null when they are not there, which takes a page that draws something the
/// text has not got (a quotation mark from a `<q>`).
LocatedText? locateSelection({
  required String plain,
  required String selected,
  required int lettersBefore,
}) {
  final wanted = selected.replaceAll(_spaces, '');
  if (wanted.isEmpty) return null;
  // The letters of [plain], and where each one is.
  final letters = StringBuffer();
  final places = <int>[];
  for (var i = 0; i < plain.length; i++) {
    final ch = plain[i];
    if (_space.hasMatch(ch)) continue;
    letters.write(ch);
    places.add(i);
  }
  final all = letters.toString();
  var best = -1;
  for (var at = all.indexOf(wanted); at >= 0; at = all.indexOf(wanted, at + 1)) {
    if (best >= 0 &&
        (at - lettersBefore).abs() >= (best - lettersBefore).abs()) {
      break; // Going away from it: the last one was the nearest.
    }
    best = at;
  }
  if (best < 0) return null;
  final start = places[best];
  final end = places[best + wanted.length - 1] + 1;
  return (start: start, end: end, quote: plain.substring(start, end));
}

/// How many characters of [text] are not whitespace.
int lettersIn(String text) => text.replaceAll(_spaces, '').length;

/// The selectable text drawn under [root], in reading order: what the offsets
/// of a selection there count.
String selectableText(RenderObject root) {
  final out = StringBuffer();
  void visit(RenderObject node) {
    if (node is! RenderParagraph) {
      node.visitChildren(visit);
      return;
    }
    final pieces = node.text
        .toPlainText(includeSemanticsLabels: false)
        .split(_placeholder);
    final inline = <RenderObject>[];
    node.visitChildren(inline.add);
    for (var i = 0; i < pieces.length; i++) {
      if (node.registrar != null) out.write(pieces[i]);
      if (i < inline.length) visit(inline[i]);
    }
  }

  visit(root);
  return out.toString();
}
