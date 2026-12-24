// The import dialog's duplicate check: what it asks, and what it says when it
// could not ask. An import that quietly skipped the check is how a library ends
// up with every book twice.
//
// Run with: node web/tests/import_review.test.js

const vm = require('node:vm');
const assert = require('node:assert');

const source = require('./console_source.js')();

function element(id) {
  return {
    id,
    innerHTML: '',
    textContent: '',
    value: '',
    style: {},
    dataset: {},
    classList: { add() {}, remove() {}, toggle() {}, contains: () => false },
    remove() {},
    focus() {},
    setAttribute() {},
    getBoundingClientRect: () => ({ height: 0, width: 0, top: 0, left: 0 }),
    querySelector: () => element('inner'),
    querySelectorAll: () => [],
    appendChild() {},
    addEventListener() {},
  };
}

/// Loads the console with `fetch` answered by `respond(url, body)`. The requests
/// the console makes as it starts are not the ones under test, and are refused.
function load(respond, crypto = {}) {
  let started = false;
  const els = new Map();
  const get = (id) => {
    if (!els.has(id)) els.set(id, element(id));
    return els.get(id);
  };
  const sandbox = {
    document: {
      getElementById: get,
      querySelector: () => null,
      querySelectorAll: () => [],
      createElement: () => element('made'),
      addEventListener: () => {},
      body: { appendChild: () => {} },
      documentElement: { style: { setProperty: () => {} } },
    },
    window: {
      addEventListener: () => {},
      matchMedia: () => ({ matches: false, addEventListener: () => {} }),
    },
    localStorage: { getItem: () => null, setItem: () => {} },
    sessionStorage: { getItem: () => null, setItem: () => {}, removeItem: () => {} },
    fetch: async (url, options) => {
      if (!started) throw new Error('not while loading');
      const [status, body] = await respond(url, options.body && JSON.parse(options.body));
      return { ok: status < 300, status, json: async () => body };
    },
    crypto,
    console,
    setTimeout,
    clearTimeout,
    URL,
    URLSearchParams,
    Blob: class {},
    location: { hash: '', search: '', pathname: '/', origin: 'http://vellum.test' },
    history: { replaceState: () => {} },
    navigator: {},
    CSS: { escape: (x) => x },
    addEventListener: () => {},
  };
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  started = true;
  return { sandbox, get, run: (js) => vm.runInContext(js, sandbox) };
}

let failures = 0;
async function check(name, fn) {
  try {
    await fn();
    console.log('  ok   ' + name);
  } catch (e) {
    failures++;
    console.log('  FAIL ' + name + '\n       ' + e.message);
  }
}

const row = (i) => ({ title: 'Book ' + i, isbn: '978' + i, authors: [] });

/// The server's own rule: `MAX_CANDIDATES` in src/import_check.rs.
const everythingIsKnown = (url, body) =>
  body.candidates.length > 1000
    ? [400, { error: 'too many rows in one check' }]
    : [200, body.candidates.map((c) => ({
      key: c.key, reason: 'same_isbn', title: c.title, certain: true,
    }))];

const ticked = (page) => page.run('IMP.items.filter(x => x.include).length');

(async () => {
  console.log('import review');

  await check('a catalogue of more than 1,000 rows is checked in parts', async () => {
    const page = load(everythingIsKnown);
    await page.sandbox.importReview(Array.from({ length: 2300 }, (_, i) => row(i)));
    assert.strictEqual(ticked(page), 0, 'every row is recognised, the last ones too');
    assert.match(page.get('imp-status').textContent, /2300 look like books you already have/);
  });

  await check('a check that failed says so, and claims nothing', async () => {
    const page = load(() => [404, { error: 'no such endpoint' }]);
    await page.sandbox.importReview([row(1), row(2)]);
    const status = page.get('imp-status').textContent;
    assert.match(status, /could not be checked for duplicates \(no such endpoint\)/);
    assert.ok(!status.includes('none look familiar'));
    assert.match(page.get('imp-review').innerHTML, /not checked/);
    assert.strictEqual(ticked(page), 2, 'importing is still possible');
  });

  await check('a check that failed halfway says how many rows it missed', async () => {
    let asked = 0;
    const page = load((url, body) =>
      ++asked > 1 ? [500, { error: 'server error' }] : everythingIsKnown(url, body));
    await page.sandbox.importReview(Array.from({ length: 1200 }, (_, i) => row(i)));
    const status = page.get('imp-status').textContent;
    assert.match(status, /1000 look like books you already have/);
    assert.match(status, /200 of them could not be checked/);
  });

  await check('nothing familiar is said only after a full check', async () => {
    const page = load(() => [200, []]);
    await page.sandbox.importReview([row(1)]);
    assert.match(page.get('imp-status').textContent, /none look familiar/);
  });

  const file = { name: 'Frank Herbert - Dune.epub', arrayBuffer: async () => new ArrayBuffer(4) };

  await check('a folder can be imported over plain http, without hashes', async () => {
    let sent;
    // No `crypto.subtle`: what a browser gives a page that is not on HTTPS.
    const page = load((url, body) => { sent = body; return [200, []]; }, {});
    await page.sandbox.importScanFolder([file]);
    assert.strictEqual(sent.candidates[0].title, 'Dune');
    assert.strictEqual(sent.candidates[0].sha256, null);
    assert.strictEqual(ticked(page), 1);
    assert.match(page.get('imp-status').textContent, /could not be compared by their contents/);
  });

  await check('over HTTPS the files are hashed, and nothing is said about it', async () => {
    let sent;
    const subtle = { digest: async () => new Uint8Array([0xab, 0x01]).buffer };
    const page = load((url, body) => { sent = body; return [200, []]; }, { subtle });
    await page.sandbox.importScanFolder([file]);
    assert.strictEqual(sent.candidates[0].sha256, 'ab01');
    assert.ok(!page.get('imp-status').textContent.includes('contents'));
  });

  if (failures) {
    console.log('\n' + failures + ' failure(s)');
    process.exit(1);
  }
  console.log('\nall passed');
})();
