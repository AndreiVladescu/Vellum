import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/add_book/cover/cover_text.dart';

/// One line of a cover: text, left, top, width, height — and how sure.
OcrLine l(String text, double left, double top, double width, double height,
        [double? confidence]) =>
    OcrLine(text,
        left: left, top: top, width: width, height: height, confidence: confidence);

/// The covers below are laid out as real ones are (positions and heights
/// measured on the picture, letter height rather than line height), with the
/// slips recognisers make on them.
void main() {
  void reads(String name, List<OcrLine> lines, String title, String author) {
    test(name, () {
      final cover = readCoverText(lines);
      expect(cover.title, title);
      expect(cover.author, author);
    });
  }

  group('Romanian covers', () {
    reads('author over two lines and larger than the title', [
      l('LUCIAN', 70, 40, 110, 24),
      l('BOIA', 140, 62, 145, 52),
      l('PRIMUL RĂZBOI', 143, 126, 145, 18),
      l('MONDIAL', 143, 148, 94, 16),
      l('Controverse, paradoxuri,', 143, 170, 150, 12),
      l('reinterpretări', 143, 186, 76, 12),
      l('HUMANITAS', 143, 463, 90, 8),
    ], 'Primul război mondial', 'Lucian Boia');

    reads('a question over three lines', [
      l('LUCIAN', 62, 191, 100, 25),
      l('BOIA', 120, 214, 145, 40),
      l('DE CE ESTE', 118, 280, 147, 22),
      l('ROMÂNIA', 121, 312, 145, 24),
      l('ALTFEL?', 159, 346, 108, 22),
      l('HUMANITAS', 183, 473, 83, 7),
    ], 'De ce este România altfel?', 'Lucian Boia');

    reads('a series name above, the author biggest', [
      l('seria de autor', 195, 38, 95, 14),
      l('MARIN', 62, 70, 190, 48),
      l('PREDA', 62, 128, 230, 48),
      l('Moromeții', 90, 208, 200, 40),
    ], 'Moromeții', 'Marin Preda');

    reads('title in small letters', [
      l('MIRCEA', 10, 16, 70, 15),
      l('CĂRTĂRESCU', 10, 34, 105, 17),
      l('levantul', 10, 56, 70, 20),
      l('HUMANITAS', 100, 186, 30, 5),
    ], 'Levantul', 'Mircea Cărtărescu');

    reads('author and publisher, title page style, with a translator', [
      l('ALICE MILLER', 590, 520, 370, 50),
      l('REVOLTA TRUPULUI', 330, 630, 900, 90),
      l('Traducere din limba germană', 520, 900, 500, 40),
      l('DESPINA NAGHI', 640, 960, 280, 35),
      l('Editura Nemira', 700, 2300, 190, 25),
    ], 'Revolta trupului', 'Alice Miller');

    reads('edition and translator are not the title', [
      l('ARTHUR C.', 230, 660, 800, 190),
      l('CLARKE', 230, 861, 1030, 172),
      l('sfârșitul copilăriei', 324, 1136, 857, 88),
      l('Ediția a II-a', 632, 1316, 238, 41),
      l('Traducere din limba engleză', 453, 1432, 590, 45),
      l('CRISTIANA VIȘAN', 569, 1493, 360, 37),
      l('NEMIRA', 612, 2592, 264, 31),
    ], 'Sfârșitul copilăriei', 'Arthur C. Clarke');

    reads('two authors on one line, a sentence as subtitle', [
      l('GABRIEL LIICEANU ANDREI PLEȘU', 30, 28, 290, 11),
      l('DESPRE DESTIN', 30, 122, 290, 24),
      l('Un dialog (teoretic și confesiv) despre', 30, 154, 280, 12),
      l('cea mai dificilă temă a muritorilor', 30, 172, 285, 12),
      l('HUMANITAS', 30, 380, 8, 90),
    ], 'Despre destin', 'Gabriel Liiceanu, Andrei Pleșu');

    reads('a name with an initial, cartoon type', [
      l('VERONICA D. NICULESCU', 20, 38, 440, 40),
      l('O vară cu Isidor', 88, 170, 320, 62),
      l('JUNIOR', 220, 660, 60, 14),
      l('POLIROM', 215, 700, 70, 14),
    ], 'O vară cu Isidor', 'Veronica D. Niculescu');

    reads('"de" on a line of its own', [
      l('POESII', 130, 420, 560, 90),
      l('de', 500, 540, 45, 40),
      l('MIHAIL', 420, 600, 220, 60),
      l('EMINESCU', 420, 720, 290, 60),
    ], 'Poesii', 'Mihail Eminescu');

    reads('first name set smaller than the surname', [
      l('László', 0, 150, 340, 90),
      l('DARVASI', 420, 60, 880, 180),
      l('vânătorii de câini din Loyang', 0, 348, 1303, 125),
    ], 'Vânătorii de câini din Loyang', 'László Darvasi');

    reads('misspelt with cedillas, and a tag', [
      l('Sophie', 506, 61, 377, 150),
      l('KINSELLA', 135, 221, 1072, 260),
      l('Îţi aminteşti', 203, 659, 939, 177),
      l('de mine?', 300, 860, 700, 150),
      l('CHIC', 600, 1130, 260, 120),
      l('POLIROM', 1330, 40, 40, 260),
    ], 'Îți amintești de mine?', 'Sophie Kinsella');

    reads('a title page with the publisher large at the foot', [
      l('Ion', 640, 600, 130, 70),
      l('CREANGĂ', 430, 720, 560, 90),
      l('AMINTIRI DIN COPILĂRIE', 270, 940, 880, 60),
      l('INTERNAȚIONAL', 480, 1990, 460, 45),
      l('BUCUREȘTI — CHIȘINĂU', 320, 2070, 780, 70),
    ], 'Amintiri din copilărie', 'Ion Creangă');

    reads('names keep their capital in a sentence', [
      l('LIVIU REBREANU', 20, 20, 290, 50),
      l('CLASICI ROMÂNI', 32, 80, 24, 230),
      l('ADAM ȘI EVA', 105, 430, 205, 50),
    ], 'Adam și Eva', 'Liviu Rebreanu');
  });

  group('other covers', () {
    reads('blurbs, a critic and a bestseller line', [
      l('THE #1 NEW YORK TIMES', 72, 25, 196, 12),
      l('AND SUNDAY TIMES BESTSELLER', 44, 40, 252, 12),
      l('THE', 144, 73, 42, 18),
      l('SILENT', 25, 98, 280, 68),
      l('PATIENT', 24, 185, 287, 70),
      l('Only she knows', 54, 284, 107, 15),
      l('what happened.', 52, 303, 106, 15),
      l("'TOTALLY ORIGINAL'", 24, 406, 106, 9),
      l('DAVID BALDACCI', 34, 418, 89, 9),
      l('ALEX MICHAELIDES', 18, 440, 295, 22),
      l('OVER A MILLION COPIES SOLD', 69, 471, 192, 10),
    ], 'The Silent Patient', 'Alex Michaelides');

    reads('the title goes on in small type under a name', [
      l('J.K.ROWLING', 550, 100, 700, 90),
      l('HARRY', 0, 230, 2219, 380),
      l('POTTER', 13, 680, 2240, 365),
      l('and the Chamber of Secrets', 170, 1110, 1942, 120),
      l('Winner of the 1998 Smarties Gold Award', 0, 3700, 2200, 110),
    ], 'Harry Potter and the Chamber of Secrets', 'J.K. Rowling');

    reads('author first and twice as large', [
      l('AUTHOR OF THE NEW YORK TIMES BESTSELLERS', 60, 12, 300, 8),
      l('GILLIAN', 25, 176, 340, 40),
      l('FLYNN', 68, 250, 257, 40),
      l('GONE GIRL', 40, 336, 320, 29),
    ], 'Gone Girl', 'Gillian Flynn');

    reads('letters set apart, a memoir', [
      l('#1 NEW YORK', 60, 190, 170, 30),
      l('TIMES', 100, 225, 90, 30),
      l('BESTSELLER', 80, 260, 130, 30),
      l('Educated', 60, 540, 880, 150),
      l('A MEMOIR', 740, 730, 190, 30),
      l('T A R A', 390, 1290, 230, 50),
      l('W E S T O V E R', 260, 1370, 520, 50),
    ], 'Educated', 'Tara Westover');

    reads('one word at a time down the page', [
      l('ALL THE', 80, 40, 210, 32),
      l('LIGHT', 111, 106, 146, 32),
      l('WE', 150, 180, 65, 30),
      l('CANNOT', 77, 256, 205, 32),
      l('SEE', 140, 328, 80, 32),
      l('A NOVEL', 200, 300, 70, 8),
      l('ANTHONY DOERR', 18, 514, 310, 28),
    ], 'All the Light We Cannot See', 'Anthony Doerr');

    reads('capitals set wide and read in pieces', [
      l('THE', 420, 660, 200, 60, 0.7),
      l('SECRET', 110, 800, 850, 110, 0.7),
      l('HISTORY', 60, 1010, 950, 110, 0.7),
      l('A NOVEL', 420, 1190, 190, 25, 0.8),
      l('DONNA TA RTT', 160, 1580, 750, 55, 0.7),
    ], 'The Secret History', 'Donna Tartt');

    reads('a name read as one word', [
      l('THE MARTIAN', 15, 353, 492, 46, 0.79),
      l('ANDYWEIR', 108, 432, 314, 42, 0.77),
      l('A NOVEL', 226, 787, 70, 11, 0.79),
    ], 'The Martian', 'Andy Weir');

    reads('"by" and small letters', [
      l('THE BOOK THIEF', 200, 230, 1850, 260),
      l('by markus zusak', 1338, 631, 1132, 120),
    ], 'The Book Thief', 'Markus Zusak');

    reads('two authors over two lines, and a name in the subtitle', [
      l('GOOD', 45, 25, 230, 90),
      l('OMENS', 43, 120, 229, 90),
      l('PROPHECIES OF', 44, 320, 259, 27),
      l('AGNES NUTTER,', 44, 352, 255, 27),
      l('WITCH', 122, 388, 103, 23),
      l('NEIL GAIMAN AND', 44, 439, 260, 22),
      l('TERRY PRATCHETT', 45, 470, 259, 22),
      l('A NOVEL', 120, 500, 80, 10),
    ], 'Good Omens', 'Neil Gaiman, Terry Pratchett');

    reads('German, publisher on the kind-of-book line', [
      l('Bernhard', 88, 264, 137, 34),
      l('Schlink', 110, 300, 110, 34),
      l('Der Vorleser', 71, 334, 180, 32),
      l('Roman · Diogenes', 93, 443, 128, 14),
    ], 'Der Vorleser', 'Bernhard Schlink');

    reads('Spanish, with particles in the name', [
      l('GABRIEL', 230, 1130, 480, 90),
      l('GARCÍA', 10, 1240, 560, 90),
      l('MÁRQUEZ', 120, 1370, 1040, 150),
      l('Cien años de soledad', 260, 1560, 900, 100),
    ], 'Cien años de soledad', 'Gabriel García Márquez');

    reads('a title that is a name', [
      l('ANNA KARENINA', 40, 100, 500, 60),
      l('Leo Tolstoy', 160, 600, 250, 35),
      l('PENGUIN CLASSICS', 180, 800, 200, 14),
    ], 'Anna Karenina', 'Leo Tolstoy');

    reads('a title that is also a kind of book', [
      l('MIHAIL SEBASTIAN', 40, 60, 400, 30),
      l('JURNAL', 40, 200, 400, 90),
      l('HUMANITAS', 180, 800, 100, 12),
    ], 'Jurnal', 'Mihail Sebastian');

    reads('a title that is a number', [
      l('George Orwell', 120, 60, 300, 40),
      l('1984', 90, 300, 380, 160),
      l('£8.99', 420, 820, 60, 14),
    ], '1984', 'George Orwell');
  });

  group('noise', () {
    test('Turkish keeps its letters', () {
      final cover = readCoverText([
        l('Orhan Pamuk', 60, 40, 300, 40),
        l('Kafamda Bir Tuhaflık', 20, 200, 400, 60),
        l('Beyoğlu, ağaç, İstanbul aşkı', 20, 600, 400, 20),
      ]);
      expect(cover.lines.last, 'Beyoğlu, ağaç, İstanbul aşkı');
    });

    test('scraps of the illustration are ignored', () {
      final cover = readCoverText([
        l('Wd', 60, 700, 300, 220, 0.43),
        l('ii 7', 55, 332, 45, 33, 0.62),
        l('=', 90, 400, 200, 90, 0.9),
        l('Gaudeamus', 45, 80, 160, 30, 0.96),
        l('MIRCEA ELIADE', 30, 30, 190, 22, 0.95),
        l('ACTES SUD', 100, 455, 50, 9, 0.8),
      ]);
      expect(cover.title, 'Gaudeamus');
      expect(cover.author, 'Mircea Eliade');
      expect(cover.lines, ['MIRCEA ELIADE', 'Gaudeamus', 'ACTES SUD']);
    });

    test('a zero or a one between letters is a letter', () {
      final cover = readCoverText([l('R0MAN1A LITERARĂ', 10, 10, 400, 50)]);
      expect(cover.title, 'Romania literară');
    });

    test('a title that sounds like a blurb is better than none', () {
      final cover = readCoverText([
        l('Million Dollar Baby', 10, 10, 400, 50),
        l('F.X. Toole', 10, 300, 200, 30),
      ]);
      expect(cover.title, 'Million Dollar Baby');
      expect(cover.author, 'F.X. Toole');
    });

    test('nothing in, nothing out', () {
      for (final lines in [
        <OcrLine>[],
        [l('', 0, 0, 0, 0)],
        [l('   ', 0, 0, 10, 10)],
        [l('Title', double.nan, 0, 10, double.infinity)],
        [l('HUMANITAS', 0, 0, 100, 10)],
      ]) {
        final cover = readCoverText(lines);
        expect(cover.title, '');
        expect(cover.author, '');
        expect(cover.isbn13, isNull);
      }
    });

    test('never throws, whatever it is given', () {
      final random = Random(7);
      const pieces = [
        'de', 'by', '"', '”', 'A', 'J.', 'ȘI', 'and', '978', 'ISBN', ',', '.', //
        'Ion', 'POPESCU', '🙂', '\u0326', '€', '-', "'", 'o’', '/', '  ',
        'Достоевский', 'and the', 'FLY NN', 'HARRY POTTER', 'Ana', '1984', 'ANDYWEIR',
      ];
      for (var i = 0; i < 3000; i++) {
        final lines = [
          for (var n = random.nextInt(7); n >= 0; n--)
            l(
              [for (var k = random.nextInt(5); k >= 0; k--) pieces[random.nextInt(pieces.length)]]
                  .join(random.nextBool() ? ' ' : ''),
              random.nextDouble() * 300,
              random.nextDouble() * 300,
              random.nextDouble() * 300,
              random.nextDouble() * 80,
              random.nextBool() ? null : random.nextDouble(),
            ),
        ];
        // readCoverText would hide an exception; this does not.
        guessCoverText(lines);
      }
    });
  });

  group('ISBN', () {
    String? isbnOf(List<String> texts) => readCoverText([
          for (final (i, t) in texts.indexed) l(t, 0, i * 20, 200, 10),
        ]).isbn13;

    test('printed the usual ways', () {
      expect(isbnOf(['ISBN 973-28-0540-4']), '9789732805404');
      expect(isbnOf(['ISBN: 978-973-28-0540-4']), '9789732805404');
      expect(isbnOf(['ISBN-13: 978 973 28 0540 4']), '9789732805404');
      expect(isbnOf(['ISBN-10 0-306-40615-2']), '9780306406157');
      expect(isbnOf(['I.S.B.N. 9789732805404']), '9789732805404');
      expect(isbnOf(['© Humanitas, 1994', 'ISBN', '973-28-0540-4']), '9789732805404');
      expect(isbnOf(['ISBN 0-8044-2957-X']), '9780804429573');
    });

    test('misread', () {
      expect(isbnOf(['1SBN 973-28-O54O-4']), '9789732805404');
      expect(isbnOf(['lSBN 97B-973-2B-0540-4']), '9789732805404');
      expect(isbnOf(['ISBN O-3O6-4O6l5-2']), '9780306406157');
    });

    test('without the word, only when laid out like one', () {
      expect(isbnOf(['9 789732 805404'.replaceFirst(' ', '')]), '9789732805404');
      expect(isbnOf(['973-28-0540-4']), '9789732805404');
      expect(isbnOf(['0306406152']), isNull, reason: 'any ten digits could be a phone number');
    });

    test('a wrong check digit is no ISBN', () {
      expect(isbnOf(['ISBN 973-28-0540-5']), isNull);
      expect(isbnOf(['ISBN 978-973-28-0540-5']), isNull);
    });
  });

  group('rows', () {
    test('words side by side become a line; columns stay apart', () {
      final rows = joinRows([
        l('MARTIAN', 120, 11, 200, 30, 0.9),
        l('THE', 10, 10, 90, 30, 0.7),
        l('left column', 10, 100, 80, 10),
        l('right column', 200, 100, 80, 10),
      ]);
      expect(rows.map((r) => r.text), ['THE MARTIAN', 'left column', 'right column']);
      expect(rows.first.confidence, closeTo(0.84, 0.01));
      expect(joinRows(rows).map((r) => r.text), rows.map((r) => r.text));
    });
  });

  test('capitals in names', () {
    String author(String name) =>
        readCoverText([l('The Title', 10, 200, 400, 60), l('by $name', 10, 10, 300, 30)]).author;
    expect(author('IAN MCEWAN'), 'Ian McEwan');
    expect(author('CORMAC McCARTHY'), 'Cormac McCarthy');
    expect(author("EDNA O'BRIEN"), "Edna O'Brien");
    expect(author('RODICA OJOG-BRAȘOVEANU'), 'Rodica Ojog-Brașoveanu');
    expect(author('SIMONE DE BEAUVOIR'), 'Simone de Beauvoir');
    expect(author('J. R. R. TOLKIEN'), 'J.R.R. Tolkien');
  });

  test('capitals', () {
    expect(titleCase('THE LORD OF THE RINGS'), 'The Lord of the Rings');
    expect(titleCase('CEL MAI IUBIT DINTRE PĂMÂNTENI'), 'Cel mai iubit dintre pământeni');
    expect(titleCase('ISTORIA ROMÂNIEI'), 'Istoria României');
    expect(titleCase('NAPOLEON III'), 'Napoleon III');
    expect(titleCase('Wimpy Kid'), 'Wimpy Kid');
    expect(titleCase('levantul'), 'Levantul');
    expect(titleCase('HARRY POTTER and the Goblet of Fire'),
        'Harry Potter and the Goblet of Fire');
  });
}
