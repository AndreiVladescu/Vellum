/// From what is selected on the page to where it stands in the chapter's text.
///
/// The page and [stripHtml] lay the same words out differently: paragraphs are
/// separate pieces of text on the page, with nothing between them, and are one
/// space apart in the plain text. So an offset counted on the page is not an
/// offset in the text — it falls one short with every paragraph passed. What
/// both agree on is the letters, whitespace left out, and those are what is
/// counted and compared here.
library;

import 'dart:ui' show BoxHeightStyle;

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

/// How far down [column] the character at [offset] of [plain] is drawn: the
/// middle of its line. Null when the page does not have those words.
///
/// The reverse of [locateSelection], and needed for the same reason: a place in
/// the text is not a place on the page. A third of the way through the letters
/// is not a third of the way down, with headings, pictures and short paragraphs
/// about, so a jump has to look the words up in the laid-out chapter.
double? textTop(RenderObject column, String plain, int offset) {
  if (offset < 0 || offset >= plain.length) return null;
  final page = _PageLetters.of(column);
  final before = lettersIn(plain.substring(0, offset));
  // The words from there on, so that a common word is not mistaken for one of
  // its neighbours; fewer of them if the page draws something in between.
  var length = 40;
  var rest = plain
      .substring(offset, (offset + 200).clamp(offset, plain.length))
      .replaceAll(_spaces, '');
  for (; length >= 4; length ~/= 2) {
    final wanted = rest.length > length ? rest.substring(0, length) : rest;
    if (wanted.isEmpty) return null;
    var best = -1;
    for (var at = page.letters.indexOf(wanted);
        at >= 0;
        at = page.letters.indexOf(wanted, at + 1)) {
      if (best >= 0 && (at - before).abs() >= (best - before).abs()) break;
      best = at;
    }
    if (best >= 0) return page.lineMiddle(best, column);
  }
  return null;
}

/// Where in [plain] the first line of [column] at or below [y] begins. Null
/// when there is no text there.
int? textOffsetAt(RenderObject column, String plain, double y) {
  final page = _PageLetters.of(column);
  // Lines go down the page, so the letters' heights can be searched by halves.
  var lo = 0, hi = page.letters.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    final middle = page.lineMiddle(mid, column);
    if (middle != null && middle < y) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo >= page.letters.length) return null;
  var seen = 0;
  for (var i = 0; i < plain.length; i++) {
    if (_space.hasMatch(plain[i])) continue;
    if (seen++ == lo) return i;
  }
  return null;
}

/// The letters drawn under a chapter column, whitespace left out, and where
/// each one is.
class _PageLetters {
  _PageLetters._(this.letters, this._places);

  factory _PageLetters.of(RenderObject root) {
    final letters = StringBuffer();
    final places = <({RenderParagraph paragraph, int at})>[];
    _visitText(root, (paragraph, at, piece) {
      for (var i = 0; i < piece.length; i++) {
        if (_space.hasMatch(piece[i])) continue;
        letters.write(piece[i]);
        places.add((paragraph: paragraph, at: at + i));
      }
    });
    return _PageLetters._(letters.toString(), places);
  }

  final String letters;
  final List<({RenderParagraph paragraph, int at})> _places;

  double? lineMiddle(int letter, RenderObject column) {
    final (:paragraph, :at) = _places[letter];
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: at, extentOffset: at + 1),
      boxHeightStyle: BoxHeightStyle.max,
    );
    if (boxes.isEmpty) return null;
    return MatrixUtils.transformRect(
      paragraph.getTransformTo(column),
      boxes.first.toRect(),
    ).center.dy;
  }
}

/// Calls [piece] with each run of selectable text drawn under [root], in
/// reading order, and where in its paragraph the run starts.
void _visitText(
  RenderObject root,
  void Function(RenderParagraph paragraph, int at, String text) piece,
) {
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
    var at = 0;
    for (var i = 0; i < pieces.length; i++) {
      if (node.registrar != null) piece(node, at, pieces[i]);
      at += pieces[i].length + _placeholder.length;
      if (i < inline.length) visit(inline[i]);
    }
    for (var i = pieces.length; i < inline.length; i++) {
      visit(inline[i]);
    }
  }

  visit(root);
}

/// The selectable text drawn under [root], in reading order: what the offsets
/// of a selection there count.
String selectableText(RenderObject root) {
  final out = StringBuffer();
  _visitText(root, (_, _, text) => out.write(text));
  return out.toString();
}
