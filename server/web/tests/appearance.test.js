// The Appearance dialog: three radio groups showing the current choice, each
// applying as soon as it changes, and closing back to the button that opened it.
//
// Run with: node web/tests/appearance.test.js

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert');

const source = require('./console_source.js')();
const themeSource = fs.readFileSync(path.join(__dirname, '..', 'theme.js'), 'utf8');

function element(id) {
  const classes = new Set(id === 'page' ? ['hidden'] : []);
  return {
    id,
    innerHTML: '',
    focused: 0,
    classList: {
      add: (c) => classes.add(c),
      remove: (c) => classes.delete(c),
      contains: (c) => classes.has(c),
      toggle: (c, on) => (on ? classes.add(c) : classes.delete(c)),
    },
    focus() { this.focused++; },
    querySelector: () => null,
    addEventListener() {},
    setAttribute() {},
    value: '',
    textContent: '',
  };
}

const els = new Map();
const get = (id) => {
  if (!els.has(id)) els.set(id, element(id));
  return els.get(id);
};
const attrs = {};
const stored = {};
const sandbox = {
  document: {
    getElementById: get,
    querySelectorAll: () => [],
    addEventListener: () => {},
    documentElement: {
      style: { setProperty: () => {} },
      setAttribute: (k, v) => { attrs[k] = v; },
      removeAttribute: (k) => { delete attrs[k]; },
    },
  },
  localStorage: {
    getItem: (k) => stored[k] || null,
    setItem: (k, v) => { stored[k] = v; },
  },
  sessionStorage: { getItem: () => null, setItem: () => {}, removeItem: () => {} },
  fetch: () => Promise.reject(new Error('no network in this test')),
  console,
  setTimeout,
  clearTimeout,
  Event: class {},
  addEventListener: () => {},
};
// As in a browser: theme.js puts VellumTheme on the global object.
sandbox.window = sandbox;
sandbox.dispatchEvent = () => {};
vm.createContext(sandbox);
vm.runInContext(themeSource, sandbox);
vm.runInContext(source, sandbox);

const checked = (html) =>
  [...html.matchAll(/name="ap-(\w+)" value="(\w+)" checked/g)].map((m) => m[1] + '=' + m[2]);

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

check('opens a labelled dialog with the current choices checked', () => {
  sandbox.openAppearance();
  const html = get('modal-root').innerHTML;
  assert.match(html, /role="dialog"/);
  for (const label of ['Vellum', 'Dusk', 'Spore', 'Blackletter', 'System']) {
    assert.ok(html.includes('>' + label + '<'), label);
  }
  assert.strictEqual((html.match(/<fieldset/g) || []).length, 3);
  assert.deepStrictEqual(checked(html), ['theme=vellum', 'mode=system', 'title=serif']);
});

check('a change applies at once and is remembered', () => {
  sandbox.setAppearance('theme', 'spore');
  sandbox.setAppearance('mode', 'dark');
  assert.strictEqual(attrs['data-theme'], 'spore');
  assert.strictEqual(attrs['data-mode'], 'dark');
  assert.strictEqual(stored.vellum_theme, 'spore');
  sandbox.openAppearance();
  assert.deepStrictEqual(checked(get('modal-root').innerHTML),
    ['theme=spore', 'mode=dark', 'title=serif']);
});

check('closing empties the dialog and returns focus to its button', () => {
  const before = get('appearance-btn').focused;
  sandbox.closeAppearance();
  assert.strictEqual(get('modal-root').innerHTML, '');
  assert.strictEqual(get('appearance-btn').focused, before + 1);
});

process.exit(failures ? 1 : 0);
