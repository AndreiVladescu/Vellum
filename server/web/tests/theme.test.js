// theme.js runs before anything else on every page, so it must apply what was
// stored and must never throw: a bad value or blocked storage means the default.
//
// Run with: node web/tests/theme.test.js

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert');

const source = fs.readFileSync(path.join(__dirname, '..', 'theme.js'), 'utf8');

function load(storage) {
  const attrs = {};
  const sandbox = {
    window: {},
    document: {
      documentElement: {
        setAttribute: (k, v) => { attrs[k] = v; },
        removeAttribute: (k) => { delete attrs[k]; },
      },
    },
  };
  if (storage) sandbox.localStorage = storage;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  return { attrs, theme: sandbox.window.VellumTheme };
}

function memory(initial = {}) {
  const data = { ...initial };
  return {
    data,
    getItem: (k) => (k in data ? data[k] : null),
    setItem: (k, v) => { data[k] = String(v); },
  };
}

const DEFAULT = { 'data-theme': 'vellum', 'data-title': 'serif' };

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

check('nothing stored: Vellum, the system mode, serif', () => {
  assert.deepStrictEqual(load(memory()).attrs, DEFAULT);
});

check('a stored choice is applied', () => {
  const { attrs, theme } = load(memory({
    vellum_theme: 'spore', vellum_mode: 'dark', vellum_title: 'blackletter',
  }));
  assert.deepStrictEqual(attrs, {
    'data-theme': 'spore', 'data-mode': 'dark', 'data-title': 'blackletter',
  });
  assert.strictEqual(theme.get('mode'), 'dark');
});

check('a bad stored value falls back to the default', () => {
  const { attrs } = load(memory({
    vellum_theme: '<b>', vellum_mode: 'dusk', vellum_title: '',
  }));
  assert.deepStrictEqual(attrs, DEFAULT);
});

check('setting applies and stores, and system drops data-mode', () => {
  const store = memory({ vellum_mode: 'light' });
  const { attrs, theme } = load(store);
  theme.set('theme', 'dusk');
  theme.set('mode', 'system');
  assert.deepStrictEqual(attrs, { 'data-theme': 'dusk', 'data-title': 'serif' });
  assert.strictEqual(store.data.vellum_theme, 'dusk');
  assert.strictEqual(store.data.vellum_mode, 'system');
  theme.set('theme', 'nope');
  theme.set('nope', 'dusk');
  assert.strictEqual(attrs['data-theme'], 'dusk');
});

check('no localStorage at all', () => {
  const { attrs, theme } = load(null);
  assert.deepStrictEqual(attrs, DEFAULT);
  theme.set('mode', 'dark');
  assert.strictEqual(attrs['data-mode'], 'dark');
});

check('localStorage that throws', () => {
  const blocked = () => { throw new Error('SecurityError'); };
  const { attrs, theme } = load({ getItem: blocked, setItem: blocked });
  assert.deepStrictEqual(attrs, DEFAULT);
  theme.set('title', 'sans');
  assert.strictEqual(attrs['data-title'], 'sans');
});

process.exit(failures ? 1 : 0);
