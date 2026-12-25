// The console importer's parsing, which is where import bugs actually live
// (next features #5).
//
// `console.js` is a browser script, so this loads it into a context with just
// enough of a DOM stub to let the declarations evaluate, then calls the pure
// functions. That is deliberately shallow — the *duplicate* rules are tested
// against the real server in `tests/import_check.rs`, because they live there.
//
// Run with: node web/tests/import_parse.test.js

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert');

const source = require('./console_source.js')();

// console.js does run a little at load (a few `addEventListener` calls), so the
// stub covers those too. Values it returns are built inside this context, which
// is why the assertions below use `deepEqual` rather than `deepStrictEqual` —
// a cross-realm array has a different prototype and the strict form fails on
// that rather than on the contents.
const sandbox = {
  document: {
    getElementById: () => null,
    createElement: () => ({ classList: { toggle() {}, add() {} } }),
    addEventListener: () => {},
    body: { appendChild: () => {} },
  },
  window: { addEventListener: () => {}, matchMedia: () => ({ matches: false, addEventListener: () => {} }) },
  localStorage: { getItem: () => null, setItem: () => {} },
  sessionStorage: { getItem: () => null, setItem: () => {}, removeItem: () => {} },
  fetch: () => Promise.reject(new Error('no network in this test')),
  crypto: {},
  console,
  setTimeout,
  clearTimeout,
  URL,
  Blob: class {},
  addEventListener: () => {},
  matchMedia: () => ({ matches: false, addEventListener: () => {} }),
  requestAnimationFrame: () => {},
};
vm.createContext(sandbox);
vm.runInContext(source, sandbox);

const { parseCatalogue, fromFilename, splitAuthors, parseCSV, csvCell } = sandbox;

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log('  ok   ' + name);
  } catch (e) {
    failures++;
    console.log('  FAIL ' + name + '\n       ' + e.message);
  }
}

console.log('parseCSV');
check('handles quotes, escaped quotes and CRLF', () => {
  const rows = parseCSV('a,b\r\n"x,1","he said ""hi"""\r\n');
  assert.deepEqual(rows, [
    ['a', 'b'],
    ['x,1', 'he said "hi"'],
  ]);
});

console.log('parseCatalogue — CSV');
check('reads a plain catalogue', () => {
  const { items } = parseCatalogue('title,authors,year\nDune,Frank Herbert,1965');
  assert.strictEqual(items.length, 1);
  assert.strictEqual(items[0].title, 'Dune');
  assert.deepEqual(items[0].authors, ['Frank Herbert']);
  assert.strictEqual(items[0].published_year, 1965);
});

check('a title that looks like a formula is guarded, and comes back as it was', () => {
  for (const title of ['=HYPERLINK("x")', '+1', '-30-', '@home', "'=quoted", "'Salem's Lot"]) {
    const cell = csvCell(title);
    assert.doesNotMatch(cell, /^"?[=+@-]/);
    const { items } = parseCatalogue('title,authors\n' + cell + ',A');
    assert.strictEqual(items[0].title, title);
  }
  assert.strictEqual(csvCell(-5), '-5', 'a number stays a number');
});

check('understands the aliases a real export uses', () => {
  // A Goodreads-shaped header, which is the whole point of having aliases.
  const { items } = parseCatalogue(
    'Book Title,Primary Author,Original Publication Year,ISBN/UID,Number of Pages,Language\n' +
      'Piranesi,Susanna Clarke,2020,9781526622426,272,English',
  );
  assert.strictEqual(items[0].title, 'Piranesi');
  assert.deepEqual(items[0].authors, ['Susanna Clarke']);
  assert.strictEqual(items[0].published_year, 2020);
  assert.strictEqual(items[0].isbn, '9781526622426');
  assert.strictEqual(items[0].page_count, 272);
  assert.strictEqual(items[0].language, 'English');
});

check('an ISBN loses the ="..." Goodreads wraps it in', () => {
  // As the file has it: a quoted cell whose own quotes are doubled.
  const { items } = parseCatalogue(
    'Title,ISBN13\nDune,"=""9780441013593"""\nUnnumbered,"="""""\nPlain,9781526622426\n',
  );
  assert.deepEqual(items.map((i) => i.isbn), ['9780441013593', null, '9781526622426']);
});

check('splits several authors', () => {
  assert.deepEqual(splitAuthors('Gaiman, Neil; Pratchett, Terry'), [
    'Gaiman',
    'Neil',
    'Pratchett',
    'Terry',
  ]);
  assert.deepEqual(splitAuthors('Neil Gaiman and Terry Pratchett'), [
    'Neil Gaiman',
    'Terry Pratchett',
  ]);
});

check('a missing title column is refused by name', () => {
  const r = parseCatalogue('author,year\nHomer,1996');
  assert.match(r.error, /title/);
});

check('rows without a title are skipped, not imported blank', () => {
  const { items } = parseCatalogue('title,year\n,1996\nSolaris,1961');
  assert.strictEqual(items.length, 1);
  assert.strictEqual(items[0].title, 'Solaris');
});

console.log('parseCatalogue — JSON');
check('reads a bare array', () => {
  const { items } = parseCatalogue(
    '[{"title":"Dune","authors":["Frank Herbert"],"year":1965}]',
  );
  assert.strictEqual(items[0].title, 'Dune');
  assert.strictEqual(items[0].published_year, 1965);
});

check('reads a {books:[...]} envelope', () => {
  const { items } = parseCatalogue('{"books":[{"title":"Solaris"}]}');
  assert.strictEqual(items[0].title, 'Solaris');
});

check('broken JSON says so instead of silently importing nothing', () => {
  const r = parseCatalogue('[{"title": ');
  assert.match(r.error, /not valid JSON/);
});

console.log('fromFilename');
check('reads Author - Title (Year)', () => {
  const m = fromFilename('Frank Herbert - Dune (1965).epub');
  assert.strictEqual(m.title, 'Dune');
  assert.deepEqual(m.authors, ['Frank Herbert']);
  assert.strictEqual(m.published_year, 1965);
});

check('falls back to the file name', () => {
  const m = fromFilename('some scanned thing.pdf');
  assert.strictEqual(m.title, 'some scanned thing');
  assert.deepEqual(m.authors, []);
  assert.strictEqual(m.published_year, null);
});

check('a title containing a dash is not mistaken for an author', () => {
  // The separator is " - " with spaces, so a hyphenated title survives.
  const m = fromFilename('Spider-Man.epub');
  assert.strictEqual(m.title, 'Spider-Man');
  assert.deepEqual(m.authors, []);
});

// ---- no inline handlers carrying interpolated values ----------------------
//
// The security audit's S5: `onclick="fn('${value}')"` is a JS string inside an
// HTML attribute, and the parser decodes `&#39;` back to `'` before the JS
// engine sees it — so HTML-escaping is undone and a room named
// `x'+alert(1)+'` executes in the admin console. Data attributes have no such
// nesting. A source check, because the failure is silent and only one call
// site has to be wrong.
console.log('inline handlers');
check('no on*= handler interpolates a value', () => {
  const offenders = [];
  source.split('\n').forEach((line, i) => {
    // The doc comment on ACTIONS quotes the pattern it forbids.
    if (line.includes('onclick="fn(')) return;
    if (/on[a-z]+="[^"]*\$\{/.test(line)) offenders.push(i + 1 + ': ' + line.trim());
  });
  assert.deepEqual(offenders, [],
    'use data-* attributes and the delegated ACTIONS table:\n' + offenders.join('\n'));
});

// ---- a dialog's table header sticks to the dialog, not to the page --------
//
// `thead th` is sticky at `top: var(--thead-top)`, which is the page top bar's
// height. A dialog's table scrolls in its own box and has no top bar to clear,
// so without an override the header parks a third of the way down the list and
// covers rows — which is what an 87-book import review looked like. A source
// check because the symptom only appears with enough rows to scroll, which no
// unit test renders.
console.log('dialog table headers');
check('a modal overrides the page-level sticky offset', () => {
  const css = fs.readFileSync(
    path.join(__dirname, '..', 'console.css'), 'utf8');
  assert.match(
    css,
    /\.modal\s+thead\s+th\s*\{[^}]*top\s*:\s*0/,
    'console.css needs `.modal thead th { top:0 }` — see the comment beside it',
  );
});

if (failures) {
  console.log('\n' + failures + ' failure(s)');
  process.exit(1);
}
console.log('\nall import parsing tests passed');
