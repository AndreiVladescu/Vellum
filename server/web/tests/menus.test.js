// The console's menus: the four in the header and the ones on the bottom bar.
//
// Everything the console can do is behind one of these, so what matters is that
// a menu can always be opened, walked and left, by mouse and by keyboard, and
// that focus is never dropped on something that has just disappeared. Runs
// against a small stand-in for the DOM: the tree navHtml() really produces,
// parsed, with focus and events that bubble.
//
// Run with: node web/tests/menus.test.js

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert');

const source = require('./console_source.js')();
const page = fs.readFileSync(path.join(__dirname, '..', 'console.html'), 'utf8');

const VOID = new Set(['input', 'img', 'hr', 'br', 'meta', 'link', 'path']);

/// Just enough of a DOM for menus.js, router.js and boot.js.
function makeDocument() {
  const listeners = {};
  const doc = {
    activeElement: null,
    addEventListener: (type, fn) => (listeners[type] ||= []).push(fn),
    getElementById: (id) => doc.body.all().find((e) => e.attrs.id === id) || null,
    querySelector: (sel) => doc.querySelectorAll(sel)[0] || null,
    querySelectorAll: (sel) => doc.body.querySelectorAll(sel),
    createElement: (tag) => new El(tag),
  };

  class El {
    constructor(tag, attrs = {}) {
      this.tagName = tag.toUpperCase();
      this.attrs = attrs;
      this.children = [];
      this.parent = null;
      this.style = { setProperty() {} };
      const names = () => (this.attrs.class || '').split(/\s+/).filter(Boolean);
      const write = (list) => { this.attrs.class = list.join(' '); };
      this.classList = {
        contains: (c) => names().includes(c),
        add: (c) => write([...new Set([...names(), c])]),
        remove: (c) => write(names().filter((n) => n !== c)),
        toggle: (c, on = !names().includes(c)) =>
          (on ? this.classList.add(c) : this.classList.remove(c)),
      };
    }
    get id() { return this.attrs.id || ''; }
    get dataset() {
      return Object.fromEntries(Object.entries(this.attrs)
        .filter(([k]) => k.startsWith('data-')).map(([k, v]) => [k.slice(5), v]));
    }
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
    setAttribute(k, v) { this.attrs[k] = String(v); }
    get innerHTML() { return this.html || ''; }
    set innerHTML(html) { this.html = html; this.children = []; parse(html, this); }
    all() { return this.children.flatMap((c) => [c, ...c.all()]); }
    path() { return this.parent ? [this, ...this.parent.path()] : [this]; }
    contains(el) { return el.path().includes(this); }
    matches(selectors) {
      return selectors.split(',').some((selector) => {
        const parts = selector.trim().split(/\s+/);
        if (!this.matchesOne(parts.pop())) return false;
        let at = this.parent;
        while (parts.length) {
          while (at && !at.matchesOne(parts[parts.length - 1])) at = at.parent;
          if (!at) return false;
          parts.pop();
          at = at.parent;
        }
        return true;
      });
    }
    matchesOne(simple) {
      return (simple.match(/^[a-z]+|#[\w-]+|\.[\w-]+|\[[^\]]+\]/g) || []).every((bit) => {
        if (bit[0] === '#') return this.id === bit.slice(1);
        if (bit[0] === '.') return this.classList.contains(bit.slice(1));
        if (bit[0] === '[') {
          const [, k, v] = bit.match(/^\[([\w-]+)(?:="(.*)")?\]$/);
          return v === undefined ? k in this.attrs : this.attrs[k] === v;
        }
        return this.tagName === bit.toUpperCase();
      });
    }
    querySelectorAll(sel) { return this.all().filter((e) => e.matches(sel)); }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    closest(sel) { return this.path().find((e) => e.matches(sel)) || null; }
    getBoundingClientRect() { return { height: 0 }; }
    focus() { doc.activeElement = this; fire('focusin', this); }
    appendChild(c) { c.parent = this; this.children.push(c); }
    addEventListener() {}
    remove() {}
  }

  function parse(html, into) {
    let at = into;
    for (const m of html.replace(/<!--[\s\S]*?-->/g, '').matchAll(/<(\/?)([a-z][\w-]*)([^>]*?)(\/?)>/gi)) {
      const [, close, tag, rest, self] = m;
      if (close) { if (at !== into) at = at.parent; continue; }
      const attrs = {};
      for (const a of rest.matchAll(/([\w-]+)(?:="([^"]*)")?/g)) attrs[a[1]] = a[2] ?? '';
      const el = new El(tag, attrs);
      at.appendChild(el);
      if (!self && !VOID.has(tag.toLowerCase())) at = el;
    }
  }

  /// Dispatches on the document, which is where the console listens.
  function fire(type, target, extra = {}) {
    const way = target.path();
    const ev = {
      type, target, composedPath: () => way,
      prevented: false, preventDefault() { this.prevented = true; }, stopPropagation() {},
      ...extra,
    };
    for (const fn of listeners[type] || []) fn(ev);
    return ev;
  }

  doc.body = new El('body');
  doc.documentElement = new El('html');
  parse(page.slice(page.indexOf('<body>') + 6, page.indexOf('<script type="module"')), doc.body);
  return { doc, fire };
}

/// The console with someone signed in, on [hash].
async function open(hash = '#/library/books', master = true) {
  const { doc, fire } = makeDocument();
  const sandbox = {
    document: doc,
    window: { addEventListener() {}, scrollTo() {} },
    location: { hash },
    history: { replaceState: (_s, _t, url) => { sandbox.location.hash = url; } },
    localStorage: { getItem: () => null, setItem() {} },
    sessionStorage: { getItem: () => null, setItem() {}, removeItem() {} },
    fetch: async () => ({ status: 200, ok: true, json: async () => [] }),
    CSS: { escape: (s) => s },
    addEventListener() {}, setTimeout: () => 0, clearTimeout() {}, console,
  };
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  doc.getElementById('login').classList.add('hidden');
  vm.runInContext(`S.isMaster = ${master}; S.groups = [{ id: 'g1', name: 'Classics' }]`, sandbox);
  sandbox.renderFilters();
  await sandbox.renderRoute();
  const by = (id) => doc.getElementById(id);
  return {
    sandbox, doc, by,
    click: (el) => { el.focus(); return fire('click', el); },
    key: (key) => fire('keydown', doc.activeElement || doc.body, { key }),
    button: (menu) => doc.querySelector('[aria-controls="' + menu + '"]'),
    shown: () => doc.querySelectorAll('.menu').filter((m) => !m.classList.contains('hidden')).map((m) => m.id),
    focused: () => doc.activeElement,
  };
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

async function main() {
  await check('the header has the four menus, closed, each naming what it controls', async () => {
    const c = await open();
    const buttons = c.doc.querySelectorAll('#nav-groups .menu-btn');
    assert.deepEqual(buttons.map((b) => b.getAttribute('aria-controls')),
      ['nm-library', 'nm-lending', 'nm-people', 'nm-server']);
    for (const b of buttons) {
      assert.strictEqual(b.tagName, 'BUTTON');
      assert.strictEqual(b.getAttribute('aria-expanded'), 'false');
      assert.ok(c.by(b.getAttribute('aria-controls')), 'the menu exists');
    }
    assert.deepEqual(c.shown(), []);
  });

  await check('every menu button in the page controls a menu that exists', async () => {
    const c = await open();
    for (const b of c.doc.querySelectorAll('[data-act="menu"]')) {
      const id = b.getAttribute('aria-controls');
      assert.ok(c.by(id) && c.by(id).classList.contains('menu'), id);
    }
  });

  await check('a click opens a menu, another closes it, and aria-expanded follows', async () => {
    const c = await open();
    const b = c.button('nm-lending');
    c.click(b);
    assert.deepEqual(c.shown(), ['nm-lending']);
    assert.strictEqual(b.getAttribute('aria-expanded'), 'true');
    c.click(b);
    assert.deepEqual(c.shown(), []);
    assert.strictEqual(b.getAttribute('aria-expanded'), 'false');
  });

  await check('opening one closes the other, in the header or on the bar', async () => {
    const c = await open();
    c.click(c.button('nm-server'));
    c.click(c.button('m-tags'));
    assert.deepEqual(c.shown(), ['m-tags']);
    assert.strictEqual(c.button('nm-server').getAttribute('aria-expanded'), 'false');
  });

  await check('a click outside closes it, and so does focus leaving', async () => {
    const c = await open();
    c.click(c.button('m-views'));
    c.click(c.by('tbl'));
    assert.deepEqual(c.shown(), []);
    c.click(c.button('m-views'));
    c.by('q').focus();
    assert.deepEqual(c.shown(), []);
    assert.strictEqual(c.focused(), c.by('q'), 'focus stays where it went');
  });

  await check('Escape closes the menu, returns focus, and leaves the page open', async () => {
    const c = await open('#/lending/loans');
    const b = c.button('nm-people');
    b.focus();
    c.key('ArrowDown');
    c.key('Escape');
    assert.deepEqual(c.shown(), []);
    assert.strictEqual(c.focused(), b);
    assert.strictEqual(c.sandbox.location.hash, '#/lending/loans', 'only the menu closed');
    c.key('Escape');
    assert.strictEqual(c.sandbox.location.hash, '#/library/books', 'the next one leaves the page');
  });

  await check('the arrows, Home and End walk a menu and wrap', async () => {
    const c = await open();
    const items = c.by('nm-lending').querySelectorAll('a, button');
    c.button('nm-lending').focus();
    assert.ok(c.key('ArrowDown').prevented, 'the page does not scroll');
    assert.deepEqual(c.shown(), ['nm-lending']);
    assert.strictEqual(c.focused(), items[0]);
    c.key('ArrowDown');
    assert.strictEqual(c.focused(), items[1]);
    c.key('End');
    assert.strictEqual(c.focused(), items[items.length - 1]);
    c.key('ArrowDown');
    assert.strictEqual(c.focused(), items[0]);
    c.key('ArrowUp');
    assert.strictEqual(c.focused(), items[items.length - 1]);
    c.key('Home');
    assert.strictEqual(c.focused(), items[0]);
  });

  await check('Left and Right move between the header menus, opening as they go', async () => {
    const c = await open();
    c.button('nm-library').focus();
    c.key('ArrowRight');
    assert.strictEqual(c.focused(), c.button('nm-lending'));
    assert.deepEqual(c.shown(), [], 'nothing was open, so nothing opens');
    c.key('ArrowDown');
    c.key('ArrowRight');
    assert.strictEqual(c.focused(), c.button('nm-people'));
    assert.deepEqual(c.shown(), ['nm-people']);
    c.key('ArrowLeft'); c.key('ArrowLeft'); c.key('ArrowLeft');
    assert.deepEqual(c.shown(), ['nm-server'], 'and wrap');
  });

  await check('choosing closes the menu, returns focus, and the button says what was chosen', async () => {
    const c = await open();
    c.click(c.button('m-tags'));
    c.click(c.by('tagfilters').querySelector('button'));
    assert.deepEqual(c.shown(), []);
    assert.strictEqual(c.focused(), c.by('tagbtn'));
    assert.strictEqual(vm.runInContext('S.fTag', c.sandbox), 'g1');
    assert.strictEqual(c.by('tag-label').textContent, 'Classics');
    assert.strictEqual(c.by('tagfilters').querySelector('button').getAttribute('aria-pressed'), 'true');
    assert.ok(!c.by('clearfilters').classList.contains('hidden'), 'and it can be cleared');
  });

  await check('a page, wherever it is, is marked current once and its menu shows it', async () => {
    for (const [hash, group] of [['#/library/books', 'library'], ['#/people/rooms', 'people']]) {
      const c = await open(hash);
      const current = c.doc.querySelectorAll('[aria-current="page"]');
      assert.deepEqual(current.map((a) => a.getAttribute('href')), [hash]);
      assert.deepEqual(c.doc.querySelectorAll('#nav-groups .menu-btn.on').map((b) => b.getAttribute('aria-controls')),
        ['nm-' + group]);
    }
  });

  await check('a member gets the same four menus without the owner\'s pages', async () => {
    const c = await open('#/library/books', false);
    assert.strictEqual(c.doc.querySelectorAll('#nav-groups .menu-btn').length, 4);
    assert.strictEqual(c.doc.querySelector('[href="#/people/users"]'), null);
    assert.ok(c.doc.querySelector('[href="#/people/shares"]'));
  });

  await check('the narrow Menu panel closes on Escape and on a click outside', async () => {
    const c = await open();
    c.sandbox.toggleNav();
    assert.ok(c.by('nm-library').contains(c.focused()), 'focus goes to the first page');
    c.key('Escape');
    assert.strictEqual(c.by('nav-toggle').getAttribute('aria-expanded'), 'false');
    assert.strictEqual(c.focused(), c.by('nav-toggle'));
    c.sandbox.toggleNav();
    c.click(c.by('tbl'));
    assert.strictEqual(c.sandbox.navOpen(), false);
  });

  await check('the narrow Filters panel opens, holds its menus, and closes', async () => {
    const c = await open();
    const b = c.by('tools-toggle');
    c.click(b);
    assert.strictEqual(b.getAttribute('aria-expanded'), 'true');
    c.click(c.by('missingbtn'));
    assert.ok(c.sandbox.toolsOpen(), 'a menu inside does not close it');
    c.key('Escape');
    assert.deepEqual(c.shown(), [], 'Escape closes the menu first');
    assert.ok(c.sandbox.toolsOpen());
    c.key('Escape');
    assert.strictEqual(b.getAttribute('aria-expanded'), 'false');
    assert.strictEqual(c.focused(), b);
  });

  if (failures) {
    console.log(`\n${failures} failing`);
    process.exit(1);
  }
  console.log('\nall passed');
}

main();
