// Pages: the full-width views that replace the books table.

import { esc, icon } from './dom.js';
import { closeModal } from './dialogs.js';
import { render, renderSelectionBar } from './table.js';

// ---- pages (as opposed to boxes on top) ----------------------------------
//
// Shares, borrow requests, people, rooms and the activity log are *lists you
// read*, not questions you answer, and a modal is the wrong container for one:
// it is small, it floats over the thing you were doing, and it cannot be
// scrolled or linked to comfortably. They open as pages now, in the same place
// the library table sits and with the same shape — a heading, a line saying
// what you are looking at, and rows.
//
// Modals are kept for what they are good at: an action with a decision in it
// (create this link, choose these columns, add this book).

// How many pages have been opened, ever. The router compares it across a
// loader's run to tell "opened its page" from "refused, toasted, opened
// nothing" without every loader having to report which.
let openCount = 0;
export function pageOpens(){ return openCount; }

/// Shows [html] as a page, hiding the library beneath it.
///
/// The way back is a link to the books' address rather than a call to
/// closePage(): the address is what says which page is showing, so leaving a
/// page has to change it. The heading takes focus on a route change (see
/// router.js), hence `tabindex="-1"` — focusable by script, not a Tab stop.
///
/// [tools] is the markup of the page's main controls, which sit on the bar
/// under the header beside the way back, where the books keep theirs. [fold],
/// when given, names the button they fold behind on a narrow screen: for a
/// form, which a phone has no room to keep on screen.
export function openPage(title, subtitle, html, tools = '', fold = ''){
  openCount++;
  closeModal();
  const page = document.getElementById('page');
  page.innerHTML = `
    <div class="toolbar pagebar">
      <a class="tool" href="#/library/books">${icon('back')}Library</a>
      ${tools ? '<span class="sep"></span>' : ''}
      ${tools && fold
        ? `<span class="spacer narrow"></span>
           <button class="tool fold-btn" type="button" data-act="tools"
                   aria-expanded="false" aria-controls="page-tools">${esc(fold)}${icon('down')}</button>
           <div class="bar-tools" id="page-tools">${tools}</div>`
        : tools}
    </div>
    <div class="pagehead">
      <h2 tabindex="-1">${esc(title)}</h2>
      ${subtitle ? `<p class="muted">${esc(subtitle)}</p>` : ''}
    </div>
    <div class="pagebody">${html}</div>`;
  page.classList.remove('hidden');
  document.getElementById('tbl').classList.add('hidden');
  document.getElementById('books-heading').classList.add('hidden');
  document.getElementById('loadmore').classList.add('hidden');
  // The library's own controls — search, filters, selection — belong to the
  // table that is no longer on screen.
  for (const bar of document.querySelectorAll('#topbar .toolbar')) {
    bar.classList.add('hidden');
  }
  document.getElementById('selbar').classList.add('hidden');
  window.scrollTo(0, 0);
}

export function closePage(){
  const page = document.getElementById('page');
  page.classList.add('hidden');
  page.innerHTML = '';
  document.getElementById('tbl').classList.remove('hidden');
  document.getElementById('books-heading').classList.remove('hidden');
  for (const bar of document.querySelectorAll('#topbar .toolbar')) {
    bar.classList.remove('hidden');
  }
  // The selection bar is only on screen while rows are selected; render()
  // decides that, not this.
  renderSelectionBar();
  render();
}

/// True while a page is open, so Escape closes the page rather than nothing.
export function pageOpen(){
  return !document.getElementById('page').classList.contains('hidden');
}
