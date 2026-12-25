// Two pages side by side: which pages go together, which come next, what place
// is saved, and where they are put.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/l10n/gen/app_localizations_en.dart';
import 'package:vellum/reader/page_metric.dart';
import 'package:vellum/reader/page_spreads.dart';

/// Every spread of a book, as "1", "2-3", …, by turning from the first page.
List<String> _turns(PageSpreads spreads) {
  final out = <String>[];
  int? page = 1;
  while (page != null) {
    final span = spreads.of(page);
    out.add(span.first == span.last
        ? '${span.first}'
        : '${span.first}-${span.last}');
    page = spreads.step(page, 1);
  }
  return out;
}

void main() {
  const a4 = Size(595, 842);

  group('which pages go together', () {
    test('with a cover: 1, then 2-3', () {
      expect(_turns(const PageSpreads.pairs(5, cover: true)),
          ['1', '2-3', '4-5']);
      expect(_turns(const PageSpreads.pairs(6, cover: true)),
          ['1', '2-3', '4-5', '6']);
    });

    test('without: 1-2, 3-4', () {
      expect(_turns(const PageSpreads.pairs(6, cover: false)),
          ['1-2', '3-4', '5-6']);
      expect(_turns(const PageSpreads.pairs(5, cover: false)),
          ['1-2', '3-4', '5']);
    });

    test('one page at a time', () {
      expect(_turns(const PageSpreads.single(3)), ['1', '2', '3']);
    });

    test('either page of a pair finds the pair', () {
      const book = PageSpreads.pairs(300, cover: true);
      expect(book.of(12), (first: 12, last: 13));
      expect(book.of(13), (first: 12, last: 13));
      expect(book.of(300), (first: 300, last: 300));
    });

    test('every page is in exactly one spread, whatever the count', () {
      for (final cover in [true, false]) {
        for (var count = 1; count <= 9; count++) {
          final book = PageSpreads.pairs(count, cover: cover);
          final seen = <int>[];
          for (int? page = 1; page != null; page = book.step(page, 1)) {
            final span = book.of(page);
            seen.addAll({span.first, span.last});
          }
          expect(seen, [for (var p = 1; p <= count; p++) p],
              reason: '$count pages, cover: $cover');
        }
      }
    });

    test('a page out of range is held to the book', () {
      const book = PageSpreads.pairs(5, cover: true);
      expect(book.of(0), (first: 1, last: 1));
      expect(book.of(99), (first: 4, last: 5));
      expect(const PageSpreads.single(0).of(7), (first: 7, last: 7));
    });

    test('too short to pair', () {
      expect(PageSpreads.hasPairs(1, cover: false), isFalse);
      expect(PageSpreads.hasPairs(2, cover: false), isTrue);
      expect(PageSpreads.hasPairs(2, cover: true), isFalse);
      expect(PageSpreads.hasPairs(3, cover: true), isTrue);
    });
  });

  group('turning', () {
    const book = PageSpreads.pairs(6, cover: true);
    test('forward from either page of a pair', () {
      expect(book.step(1, 1), 2);
      expect(book.step(2, 1), 4);
      expect(book.step(3, 1), 4);
      expect(book.step(5, 1), 6);
      expect(book.step(6, 1), isNull);
    });
    test('back, to the first page of the pair before', () {
      expect(book.step(6, -1), 4);
      expect(book.step(5, -1), 2);
      expect(book.step(2, -1), 1);
      expect(book.step(1, -1), isNull);
    });
  });

  group('the place that is saved', () {
    const book = PageSpreads.pairs(301, cover: true);
    test('is the page itself, so another device gets back what it sent', () {
      for (final page in [1, 12, 13, 298, 299]) {
        expect(book.placeOf(page), page);
      }
    });
    test('is the last page once that is in view', () {
      expect(book.placeOf(300), 301);
      expect(book.placeOf(301), 301);
      expect(const PageSpreads.pairs(300, cover: true).placeOf(300), 300);
    });
    test('one page at a time has nothing to add', () {
      expect(const PageSpreads.single(301).placeOf(300), 300);
    });
  });

  group('Automatic', () {
    bool two(double w, double h, [Size page = a4]) =>
        twoPagesFit(window: Size(w, h), page: page);
    test('a wide window, a tablet on its side', () {
      expect(two(1280, 800), isTrue);
      expect(two(1366, 768), isTrue);
      expect(two(1024, 768), isTrue);
    });
    test('not a phone either way up, nor a tablet held upright', () {
      expect(two(360, 780), isFalse);
      expect(two(780, 360), isFalse);
      expect(two(915, 412), isFalse);
      expect(two(800, 1280), isFalse);
      expect(two(1000, 1400), isFalse, reason: 'one page fills this better');
    });
    test('slides fill a window by themselves', () {
      expect(two(1920, 1080, const Size(960, 540)), isFalse);
    });
    test('nothing measured yet', () => expect(two(1280, 800, Size.zero), isFalse));
    test('goes by what most pages are like', () {
      expect(typicalPageSize([const Size(900, 500), a4, a4, const Size(595.2, 841.9)]),
          a4);
      expect(typicalPageSize(const []), isNull);
    });
  });

  group('the layout', () {
    test('facing pages meet in the middle, rows do not overlap', () {
      const book = PageSpreads.pairs(4, cover: true);
      final laid = layOutSpreads(List.filled(4, a4), book, margin: 8);
      expect(laid.size, const Size(595 * 2 + 16, 842 * 3 + 32));
      expect(laid.pages[0].center.dx, laid.size.width / 2);
      expect(laid.pages[1].topRight, laid.pages[2].topLeft);
      expect(laid.pages[1].right, laid.size.width / 2);
      expect(laid.pages[1].top, laid.pages[0].bottom + 8);
      expect(laid.pages[3].center.dx, laid.size.width / 2);
    });

    test('pages of different sizes keep them, side by side and inside', () {
      const sizes = [a4, a4, Size(842, 595), Size(842, 595), Size(420, 595), a4];
      const book = PageSpreads.pairs(6, cover: true);
      final laid = layOutSpreads(sizes, book, margin: 8);
      final all = Offset.zero & laid.size;
      for (final (i, rect) in laid.pages.indexed) {
        expect(rect.size, sizes[i]);
        expect(all.expandToInclude(rect), all);
        for (final other in laid.pages.skip(i + 1)) {
          expect(rect.overlaps(other), isFalse);
        }
      }
      expect(laid.pages[1].center.dy, laid.pages[2].center.dy);
    });

    test('a page alone is fitted as if it had one beside it', () {
      const book = PageSpreads.pairs(4, cover: true);
      final laid = layOutSpreads(List.filled(4, a4), book, margin: 8);
      for (final page in [1, 2, 3, 4]) {
        expect(fitRect(laid.pages, book, page).width, 595 * 2, reason: '$page');
      }
      expect(spanRect(laid.pages, book.of(1)), laid.pages[0]);
      const single = PageSpreads.single(4);
      expect(fitRect(laid.pages, single, 2), laid.pages[1]);
    });
  });

  group('the page being read', () {
    const book = PageSpreads.pairs(7, cover: true);
    final pages = layOutSpreads(List.filled(7, a4), book, margin: 8).pages;
    int at(double top, {double height = 860, int? current, int? target}) =>
        pageInView(
          visible: Rect.fromLTWH(0, top, 1206, height),
          pages: pages,
          spreads: book,
          current: current,
          target: target,
        );
    test('stays on the page it was, left or right, while the pair is up', () {
      expect(at(850, current: 2), 2);
      expect(at(850, current: 3), 3);
      expect(at(1000, current: 3), 3);
    });
    test('is the first of the pair scrolled to', () {
      expect(at(850 + 600, current: 3), 4);
      expect(at(850 + 600, current: null), 4);
    });
    test('is the last pair at the end, even with the one before in view', () {
      expect(at(1700, height: 1720, current: 4), 6);
      expect(at(0, height: 1720, current: 2), 1);
    });
    test('is the page jumped to while that is in view', () {
      expect(at(1700, height: 1720, current: 4, target: 5), 4);
      expect(at(1700, height: 1720, current: 1, target: 5), 5);
      expect(at(850 + 600, current: 2, target: 3), 4,
          reason: 'scrolled away from it');
    });
  });

  group('what the counter says', () {
    String say(PageMetric metric, PageSpan span, {double? pace}) =>
        pageMetricLabel(L10nEn(), metric,
            page: const PageSpreads.pairs(301, cover: true).placeOf(span.first),
            span: span,
            count: 301,
            pagesPerMinute: pace);
    test('both pages', () {
      expect(say(PageMetric.pagesOf, (first: 12, last: 13)), '12–13 / 301');
      expect(say(PageMetric.pagesRead, (first: 12, last: 13)), 'pages 12–13');
      expect(say(PageMetric.pagesOf, (first: 1, last: 1)), '1 / 301');
      expect(
          readingModeStatus(L10nEn(),
              page: 12, count: 301, span: (first: 12, last: 13)),
          startsWith('pages 12–13 of 301'));
    });
    test('and nothing left once the last one shows', () {
      expect(say(PageMetric.pagesLeft, (first: 298, last: 299)), '2 left');
      expect(say(PageMetric.pagesLeft, (first: 300, last: 301)), 'last page');
      expect(say(PageMetric.percent, (first: 300, last: 301)), '100%');
      expect(say(PageMetric.timeLeft, (first: 300, last: 301), pace: 1),
          'nearly done');
    });
  });
}
