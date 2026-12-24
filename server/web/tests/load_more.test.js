// "Load more" under the books table.
//
// Run with: node web/tests/load_more.test.js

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

const ids = (page) => page.run('S.books.map(b => b.id).join()');

(async () => {
  console.log('load more');

  await check('pressed twice, it asks once and lists each book once', async () => {
    let asked = 0;
    const page = load(() => {
      asked++;
      return [200, { items: [{ id: 'b51', title: 'Emma' }], next: 3, total: 200 }];
    });
    page.run('S.books = []; S.nextPage = 2');
    await Promise.all([page.sandbox.loadMoreBooks(), page.sandbox.loadMoreBooks()]);
    assert.strictEqual(asked, 1);
    assert.strictEqual(ids(page), 'b51');
  });

  await check('it can be pressed again afterwards, also after a failure', async () => {
    let asked = 0;
    const page = load(() =>
      ++asked === 1
        ? [500, { error: 'server error' }]
        : [200, { items: [{ id: 'b' + asked, title: 'Emma' }], next: 3, total: 200 }]);
    page.run('S.books = []; S.nextPage = 2');
    for (let i = 0; i < 3; i++) await page.sandbox.loadMoreBooks();
    assert.strictEqual(ids(page), 'b2,b3');
  });

  await check('a page that arrives after the list was reloaded is dropped', async () => {
    let page;
    page = load(() => {
      page.run("S.books = [{ id: 'new', title: 'Found' }]; S.nextPage = null");
      return [200, { items: [{ id: 'old', title: 'Emma' }], next: 3, total: 200 }];
    });
    page.run('S.books = []; S.nextPage = 2');
    await page.sandbox.loadMoreBooks();
    assert.strictEqual(ids(page), 'new');
    assert.strictEqual(page.run('S.nextPage'), null);
  });

  if (failures) {
    console.log('\n' + failures + ' failure(s)');
    process.exit(1);
  }
  console.log('\nall passed');
})();
