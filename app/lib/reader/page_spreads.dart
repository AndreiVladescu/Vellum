/// Which pages of a PDF are shown together, and where they are put.
///
/// One page at a time is the ordinary case and is treated as a spread of one,
/// so the reader asks the same questions either way: which pages are on screen,
/// which come next, what place to save.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show immutable;

/// The pages shown together: [first] and [last], the same when it is one page.
typedef PageSpan = ({int first, int last});

@immutable
class PageSpreads {
  /// One page at a time.
  const PageSpreads.single(this.count)
      : twoUp = false,
        cover = false;

  /// Two pages side by side. With [cover], page 1 stands alone and the pairs
  /// are 2–3, 4–5, as in a printed book; without, 1–2, 3–4.
  const PageSpreads.pairs(this.count, {required this.cover}) : twoUp = true;

  final int count;
  final bool twoUp;
  final bool cover;

  /// Whether pairing [count] pages puts any two side by side.
  static bool hasPairs(int count, {required bool cover}) =>
      count >= (cover ? 3 : 2);

  /// The pages shown when [page] is.
  PageSpan of(int page) {
    if (count <= 0) return (first: page, last: page);
    final at = page.clamp(1, count);
    if (!twoUp || (cover && at == 1)) return (first: at, last: at);
    // The left page of a pair is even after a cover, odd without one.
    final first = at.isEven == cover ? at : at - 1;
    return (first: first, last: math.min(first + 1, count));
  }

  /// The page to turn to from [page]: the first of the next pages for a
  /// [direction] of 1, of the ones before for -1. Null at either end.
  int? step(int page, int direction) {
    final here = of(page);
    if (direction > 0) return here.last >= count ? null : here.last + 1;
    return here.first <= 1 ? null : of(here.first - 1).first;
  }

  /// The place to save when [page] is the one being read.
  ///
  /// The page itself, never the other one beside it: a place taken from a
  /// device that shows one page has to come back as the same number, or two
  /// devices would push each other back and forth. The one exception is the
  /// end — with the last page in view the book has been read to its last page,
  /// though the page turned to was the one before.
  int placeOf(int page) => twoUp && of(page).last == count ? count : page;

  @override
  bool operator ==(Object other) =>
      other is PageSpreads &&
      other.count == count &&
      other.twoUp == twoUp &&
      other.cover == cover;

  @override
  int get hashCode => Object.hash(count, twoUp, cover);
}

/// The narrowest a page may be, in logical pixels, for *Automatic* to put two
/// side by side. Below it an ordinary page's print is too small to read.
const minReadablePageWidth = 480.0;

/// Whether *Automatic* shows two pages of size [page] in a window this big.
///
/// Two conditions: half the window is wide enough to read a page in, and the
/// second page does not cost the first much of its size. The second is what
/// keeps a tall window on one page, and slides, which fill a window by
/// themselves.
bool twoPagesFit({required Size window, required Size page}) {
  if (page.isEmpty || window.isEmpty) return false;
  if (window.width / 2 < minReadablePageWidth) return false;
  final alone =
      math.min(window.width / page.width, window.height / page.height);
  final paired =
      math.min(window.width / (page.width * 2), window.height / page.height);
  return paired >= alone * 0.7;
}

/// The size most of [sizes] have, or null when there are none — what a book's
/// pages are like, whatever its cover or a fold-out is.
Size? typicalPageSize(Iterable<Size> sizes) {
  final seen = <Size, int>{};
  Size? best;
  for (final size in sizes) {
    final rounded =
        Size(size.width.roundToDouble(), size.height.roundToDouble());
    final times = seen[rounded] = (seen[rounded] ?? 0) + 1;
    if (best == null || times > seen[best]!) best = rounded;
  }
  return best;
}

/// The pages laid out in rows of up to two, one row under another.
///
/// Pages keep their own size: facing pages meet at the middle of the document
/// and are centred on each other's height, and a page alone is centred. Rows
/// are [margin] apart, as pdfrx's own column of pages is.
({List<Rect> pages, Size size}) layOutSpreads(
  List<Size> sizes,
  PageSpreads spreads, {
  required double margin,
}) {
  var half = 0.0;
  for (final size in sizes) {
    half = math.max(half, size.width);
  }
  final middle = margin + half;
  final pages = <Rect>[];
  var y = margin;
  for (var page = 1; page <= sizes.length;) {
    final span = spreads.of(page);
    final left = sizes[span.first - 1];
    if (span.first == span.last) {
      pages.add(
          Rect.fromLTWH(middle - left.width / 2, y, left.width, left.height));
      y += left.height + margin;
    } else {
      final right = sizes[span.last - 1];
      final height = math.max(left.height, right.height);
      pages
        ..add(Rect.fromLTWH(middle - left.width, y + (height - left.height) / 2,
            left.width, left.height))
        ..add(Rect.fromLTWH(middle, y + (height - right.height) / 2,
            right.width, right.height));
      y += height + margin;
    }
    page = span.last + 1;
  }
  return (pages: pages, size: Size(middle * 2, y));
}

/// The paper of [span]: what the view may be moved over.
Rect spanRect(List<Rect> pages, PageSpan span) {
  final first = pages[span.first - 1];
  return span.first == span.last
      ? first
      : first.expandToInclude(pages[span.last - 1]);
}

/// What the window is fitted to for the pages shown with [page].
///
/// Their paper, except for a page alone — the cover, the last page — which is
/// given the width of the pair next to it: it is then drawn at the size it
/// would have in a pair, instead of swelling to fill the window.
Rect fitRect(List<Rect> pages, PageSpreads spreads, int page) {
  final span = spreads.of(page);
  final paper = spanRect(pages, span);
  if (!spreads.twoUp || span.first != span.last) return paper;
  final beside = span.first > 1 ? span.first - 1 : span.last + 1;
  if (beside > pages.length) return paper;
  final pair = spanRect(pages, spreads.of(beside));
  return Rect.fromCenter(
    center: paper.center,
    width: math.max(paper.width, pair.width),
    height: paper.height,
  );
}

/// The page being read when [visible] is what the window shows of [pages].
///
/// [current] stands for as long as its row does: with two pages up, which of
/// them is being read is not something the view can tell. [target] is the page
/// last jumped to, which stands while half of it is in view even if another
/// row is shown whole. When the row does change, it is its first page that has
/// been come to.
int pageInView({
  required Rect visible,
  required List<Rect> pages,
  required PageSpreads spreads,
  int? current,
  int? target,
}) {
  if (pages.isEmpty) return current ?? 1;
  double shown(PageSpan span) {
    final rect = spanRect(pages, span);
    final overlap = math.min(rect.bottom, visible.bottom) -
        math.max(rect.top, visible.top);
    return rect.height <= 0 ? 0 : (overlap / rect.height).clamp(0.0, 1.0);
  }

  const whole = 0.999;
  final here = current == null ? null : spreads.of(current);
  if (target != null && shown(spreads.of(target)) >= 0.5) {
    return spreads.of(target) == here ? current! : target;
  }
  if (here != null && shown(here) >= whole) {
    // Everything in view and nothing to scroll: stay. At an end of the book,
    // the end is what has been come to.
    final top = shown(spreads.of(1)) >= whole;
    final bottom = shown(spreads.of(pages.length)) >= whole;
    if (top == bottom) return current!;
    final end = spreads.of(top ? 1 : pages.length);
    return end == here ? current! : end.first;
  }
  PageSpan? best;
  var most = 0.0;
  for (var page = 1; page <= pages.length;) {
    final span = spreads.of(page);
    final part = shown(span);
    if (part > most || (part == most && part > 0 && span == here)) {
      most = part;
      best = span;
    }
    // Rows go down the document, so past the view there is nothing more.
    if (part == 0 && most > 0) break;
    page = span.last + 1;
  }
  if (best == null || best == here) return current ?? 1;
  return best.first;
}
