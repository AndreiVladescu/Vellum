// The stored appearance, put on <html> before anything is drawn. A classic,
// blocking script in <head> on purpose: a module would run after the first
// paint and the page would flash the default theme.
(function () {
  // The first value of each is the default.
  var VALUES = {
    theme: ['vellum', 'dusk', 'spore'],
    mode: ['system', 'light', 'dark'],
    title: ['serif', 'blackletter', 'sans'],
  };
  var chosen = {};

  // Storage can be blocked outright, where even naming it throws.
  function stored(key) {
    try { return localStorage.getItem('vellum_' + key); } catch (e) { return null; }
  }

  function apply() {
    var root = document.documentElement;
    root.setAttribute('data-theme', chosen.theme);
    root.setAttribute('data-title', chosen.title);
    if (chosen.mode === 'system') root.removeAttribute('data-mode');
    else root.setAttribute('data-mode', chosen.mode);
  }

  function set(key, value) {
    if (!VALUES[key] || VALUES[key].indexOf(value) < 0) return;
    chosen[key] = value;
    try { localStorage.setItem('vellum_' + key, value); } catch (e) { /* kept for this page */ }
    apply();
  }

  Object.keys(VALUES).forEach(function (key) {
    var value = stored(key);
    chosen[key] = VALUES[key].indexOf(value) >= 0 ? value : VALUES[key][0];
  });
  apply();

  window.VellumTheme = { set: set, get: function (key) { return chosen[key]; } };
})();
