// Drop-down menus, in the header and in the bar along the bottom.

// ---- menus (plan 6 #7) ----------------------------------------------------
//
// A menu is a real button and the list it controls, tied by `aria-controls`:
//
//     <button data-act="menu" aria-expanded="false" aria-controls="m-x">...</button>
//     <div class="menu hidden" id="m-x">links and buttons</div>
//
// The list is plain links and buttons, not `role="menu"`: the header's hold
// links to pages, and a link announced as a menu item loses what it is. So Tab
// walks them as it would anything else, and the arrows are a shortcut on top.
// One menu is open at a time. It closes on Escape, on a click or focus landing
// elsewhere, and on choosing.

function openMenus(){
  return [...document.querySelectorAll('.menu')].filter(m => !m.classList.contains('hidden'));
}

function menuButton(menu){
  return document.querySelector('[aria-controls="' + menu.id + '"]');
}

/// What makes a button in generated markup open the menu [id].
export function menuAttrs(id){
  return 'data-act="menu" aria-expanded="false" aria-controls="' + id + '"';
}

export function menuOpen(){ return openMenus().length > 0; }

export function openMenu(id){
  closeMenus();
  const menu = document.getElementById(id);
  menu.classList.remove('hidden');
  const button = menuButton(menu);
  if (button) button.setAttribute('aria-expanded', 'true');
}

export function toggleMenu(event, id){
  event.stopPropagation();
  if (document.getElementById(id).classList.contains('hidden')) openMenu(id);
  else closeMenus();
}

/// `refocus` (exactly true) returns focus to the button that opened the menu,
/// so it is not left on something that just disappeared.
export function closeMenus(refocus){
  for (const menu of openMenus()){
    menu.classList.add('hidden');
    const button = menuButton(menu);
    if (!button) continue;
    button.setAttribute('aria-expanded', 'false');
    if (refocus === true) button.focus();
  }
}

/// Runs a menu item and closes the menu: every item wants both, and forgetting
/// the second half leaves the menu hanging over whatever it just opened.
export function pick(fn){
  closeMenus(true);
  closeTools(true);
  fn();
}

/// Arrows, Home and End, on a menu's button or inside its list. Down on the
/// button opens the menu; Left and Right walk the header's menus. Returns
/// whether the key was used.
export function menuKey(ev){
  const at = ev.target;
  if (!at || !at.closest) return false;
  const inside = at.closest('.menu');
  const button = inside ? menuButton(inside) : at.closest('[aria-controls]');
  const menu = inside || (button && document.getElementById(button.getAttribute('aria-controls')));
  if (!menu || !menu.classList.contains('menu')) return false;

  const bar = at.closest('.menubar');
  if (bar && (ev.key === 'ArrowLeft' || ev.key === 'ArrowRight')){
    const buttons = [...bar.querySelectorAll('.menu-btn')];
    const step = ev.key === 'ArrowRight' ? 1 : -1;
    const next = buttons[(buttons.indexOf(button) + step + buttons.length) % buttons.length];
    const wasOpen = menuOpen();
    ev.preventDefault();
    if (wasOpen) openMenu(next.getAttribute('aria-controls'));
    next.focus();
    return true;
  }

  const items = [...menu.querySelectorAll('a, button')];
  if (!items.length) return false;
  const i = items.indexOf(at);
  let to;
  if (ev.key === 'ArrowDown') to = i < 0 ? 0 : (i + 1) % items.length;
  else if (ev.key === 'ArrowUp') to = i <= 0 ? items.length - 1 : i - 1;
  else if (inside && ev.key === 'Home') to = 0;
  else if (inside && ev.key === 'End') to = items.length - 1;
  else return false;
  ev.preventDefault();
  if (!inside && menu.classList.contains('hidden')) openMenu(menu.id);
  items[to].focus();
  return true;
}

/// A click anywhere, or focus moving. `composedPath()` rather than `closest()`,
/// because choosing an item may already have redrawn the list it was in.
export function menuAway(ev){
  const path = ev.composedPath();
  for (const menu of openMenus()){
    if (path.includes(menuButton(menu))) continue;        // toggleMenu's to decide
    if (!path.includes(menu)) closeMenus();
    else if (ev.type === 'click') closeMenus(true);       // chose something
  }
  const tools = openTools();
  if (tools && !path.includes(tools) && !path.includes(menuButton(tools))) closeTools();
}

// ---- the bottom bar's tools on a narrow screen ----------------------------
//
// A phone has room for the main control or two; the rest of the bar folds into
// a panel above it, behind one button. On a wide screen the same elements are
// simply in the bar and the button is not shown.

function openTools(){ return document.querySelector('.bar-tools.open'); }

export function toolsOpen(){ return !!openTools(); }

export function toggleTools(id){
  const panel = document.getElementById(id);
  if (panel.classList.contains('open')) { closeTools(true); return; }
  panel.classList.add('open');
  menuButton(panel).setAttribute('aria-expanded', 'true');
}

export function closeTools(refocus){
  const panel = openTools();
  if (!panel) return;
  panel.classList.remove('open');
  const button = menuButton(panel);
  button.setAttribute('aria-expanded', 'false');
  if (refocus === true) button.focus();
}
