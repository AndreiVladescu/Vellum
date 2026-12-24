// The books table: rendering, selection, inline editing, the selection bar.

import { OPT_COLS, S } from './state.js';
import { authorStr, bookTags, esc, icon, key, plural, toast } from './dom.js';
import { api, hydrateImages } from './api.js';
import { computeRows, filtered, loadAll } from './books.js';
import { openDetail } from './detail.js';
import { menuAttrs } from './menus.js';

// ---- table --------------------------------------------------------------

export function arrow(col){ return S.sort.col===col ? icon(S.sort.dir==='asc' ? 'up' : 'down') : ''; }

export function headHtml(){
  const th = (col, label) => {
    const sorted = S.sort.col===col ? ` aria-sort="${S.sort.dir==='asc'?'ascending':'descending'}"` : '';
    return `<th class="sortable c-${col}"${sorted}><button type="button" data-act="sort" data-col="${esc(col)}">${label}${arrow(col)}</button></th>`;
  };
  let h = '<tr><th class="c-check"><input type="checkbox" id="selall" aria-label="Select every book shown" onchange="toggleAll(this.checked)"></th>';
  // Named for a screen reader only: "Cover" is the column that says whether.
  if (S.cols.has('cover'))  h += '<th class="c-thumb"><span class="sr-only">Cover thumbnail</span></th>';
  h += th('title','Title');
  if (S.cols.has('author')) h += th('author','Author');
  if (S.cols.has('year'))   h += th('year','Year');
  if (S.cols.has('pages'))  h += th('pages','Pages');
  if (S.cols.has('status')) h += th('status','Files') + '<th class="c-cover">Cover</th>';
  h += '<th class="c-tags">Tags</th>';
  if (S.cols.has('added'))  h += th('added','Added');
  if (S.cols.has('owner'))  h += '<th class="c-owner">Added by</th>';
  h += '<th class="c-acts"><span class="sr-only">Actions</span></th></tr>';
  return h;
}

/// Whether a book has files and a cover, in words. Two cells, one column
/// choice: they are the same question, "what is still missing here?".
export function statusCell(b){
  const n = b.file_count || 0;
  return `<td class="c-status${n ? '' : ' muted'}" data-label="Files">${n ? plural(n, 'file') : 'None'}</td>`
       + `<td class="c-cover muted" data-label="Cover">${b.cover_path ? 'Yes' : 'None'}</td>`;
}

/// Two names, then "and others": a row is one line, and the whole list is in
/// the tooltip and the book's own dialog.
function authorCell(b){
  const all = b.authors || [];
  if (!all.length) return '<td class="c-author muted"></td>';
  const short = all.slice(0, 2).join(', ') + (all.length > 2 ? ' and others' : '');
  return `<td class="c-author muted" title="${esc(authorStr(b))}">${esc(short)}</td>`;
}

export function colCount(){
  return 4 + OPT_COLS.filter(([k])=>S.cols.has(k)).length + (S.cols.has('status') ? 1 : 0);
}

/// Drawing replaces the whole table, so the control that had focus is found
/// again afterwards: ticking a box or sorting by keyboard must not throw the
/// reader back to the top of the page.
function focusKey(){
  const el = document.activeElement;
  if (!el || !el.closest || !el.closest('#tbl, #selbar')) return '';
  if (el.id) return '#' + el.id;
  return Object.entries(el.dataset).map(([k, v]) => `[data-${k}="${CSS.escape(v)}"]`).join('');
}
function refocus(selector){
  const el = selector && document.querySelector(selector);
  if (el) el.focus({ preventScroll: true });
}

export function render(){
  const focused = focusKey();
  document.getElementById('thead').innerHTML = headHtml();

  S.view = computeRows();
  if (S.cursor >= S.view.length) S.cursor = -1;

  const rows = document.getElementById('rows');
  // The server filters, so no rows is an empty library only when nothing narrows it.
  if (!S.books.length && !filtered()){
    rows.innerHTML = `<tr class="empty"><td colspan="${colCount()}" class="muted">Your library is empty. Add your first book to get started.</td></tr>`;
  } else if (!S.view.length){
    rows.innerHTML = `<tr class="empty"><td colspan="${colCount()}" class="muted">No books match the current filters.</td></tr>`;
  } else {
    rows.innerHTML = S.view.map((b,i)=>{
      const chips = bookTags(b).map(g=>
        `<span class="chip"><span>${esc(g.name)}</span><button type="button" title="Remove tag" aria-label="Remove the tag ${esc(g.name)} from ${esc(b.title)}" data-act="removetag" data-group="${esc(g.id)}" data-book="${esc(b.id)}">${icon('close')}</button></span>`
      ).join('');
      const rowCls = [S.selected.has(b.id)?'sel':'', i===S.cursor?'cursor':''].filter(Boolean).join(' ');
      let r = `<tr class="${rowCls}"
          ondragover="dragOver(event,this)" ondragleave="dragLeave(this)" data-dropbook="${esc(b.id)}"
          title="Drop a PDF/EPUB or cover image here">
        <td class="c-check"><input type="checkbox" aria-label="Select ${esc(b.title)}" ${S.selected.has(b.id)?'checked':''} data-changeact="togglerow" data-book="${esc(b.id)}"></td>`;
      if (S.cols.has('cover'))
        r += `<td class="c-thumb">${b.cover_path
          ? `<img class="thumb" data-src="/api/books/${b.id}/cover?w=160&t=${encodeURIComponent(b.updated_at||'')}" alt="" onerror="this.replaceWith(Object.assign(document.createElement('span'),{className:'nothumb'}))">`
          : '<span class="nothumb"></span>'}</td>`;
      r += `<td class="title c-title"><span class="link" title="${esc(b.title)}" data-act="titleclick" data-dblact="titleedit" data-book="${esc(b.id)}">${esc(b.title)}</span></td>`;
      if (S.cols.has('author')) r += authorCell(b);
      if (S.cols.has('year'))   r += `<td class="year editable c-year" data-dblact="startedit" data-book="${esc(b.id)}" data-field="year">${b.published_year??''}</td>`;
      if (S.cols.has('pages'))  r += `<td class="year c-pages" data-label="Pages">${b.page_count??''}</td>`;
      if (S.cols.has('status')) r += statusCell(b);
      r += `<td class="c-tags">${chips}<button type="button" class="addtag" title="Add a tag" aria-label="Add a tag to ${esc(b.title)}" data-act="quickadd" data-book="${esc(b.id)}">${icon('plus')}</button></td>`;
      if (S.cols.has('added'))  r += `<td class="muted c-added" data-label="Added">${esc((b.created_at||'').slice(0,10))}</td>`;
      if (S.cols.has('owner'))  r += `<td class="muted c-owner" data-label="Added by">${esc(b.owner_name)}</td>`;
      r += `<td class="actions c-acts">
        <button type="button" class="act" data-act="openreader" data-book="${esc(b.id)}">Read</button>
        <button type="button" class="act" data-act="pickupload" data-book="${esc(b.id)}">Upload</button>
        <button type="button" class="act" data-act="openlink" data-book="${esc(b.id)}">Link</button>
        <button type="button" class="act" data-act="showcopies" data-book="${esc(b.id)}">Copies</button>
      </td></tr>`;
      return r;
    }).join('');
    hydrateImages(rows);
  }

  const selShown = S.view.filter(b=>S.selected.has(b.id)).length;
  // The server's count of what matches, whether or not all of it is loaded yet
  // (the button under the table says so when it is not). The selection is
  // counted in its own bar.
  document.getElementById('count').textContent =
    plural(S.total, 'book') + (filtered() ? ' found' : '');
  renderSelectionBar();
  syncStickyHead();
  document.getElementById('selall').checked = S.view.length>0 && selShown===S.view.length;

  // Search, sort and filters run on the server since plan 5 #35, so "no
  // matches" now means no matches in the *library* rather than in the pages
  // loaded so far, and the row count below is the real one.
  const more = document.getElementById('loadmore');
  if (more){
    more.classList.toggle('hidden', S.nextPage == null);
    if (S.nextPage != null)
      more.querySelector('button').textContent = `Load more (${S.books.length} of ${S.total} loaded)`;
  }
  refocus(focused);
}

export function toggleRow(id, on){ on?S.selected.add(id):S.selected.delete(id); render(); }
export function toggleAll(on){ for(const b of S.view){ on?S.selected.add(b.id):S.selected.delete(b.id); } render(); }

// ---- inline editing -----------------------------------------------------

// Single click on a title opens the detail modal; a double click edits it in
// place. We defer the open briefly so a double click can cancel it.
export let clickTimer = null;
export function titleClick(id){
  if (clickTimer) return;                       // second click of a dblclick
  clickTimer = setTimeout(()=>{ clickTimer=null; openDetail(id); }, 220);
}
export function titleDbl(ev, id){
  if (clickTimer){ clearTimeout(clickTimer); clickTimer=null; }
  startEdit(ev, id, 'title');
}

export function startEdit(ev, id, field){
  // `target`: the listener is on the document, so `currentTarget` is that.
  const td = ev.target.closest('td');
  const b = S.books.find(x=>x.id===id);
  if (!td || !b) return;
  const cur = field==='title' ? (b.title||'') : (b.published_year??'');
  const inp = document.createElement('input');
  inp.type='text'; inp.className='celledit'; inp.value=cur;
  td.textContent=''; td.appendChild(inp); inp.focus(); inp.select();
  let closed = false;
  const finish = async (save)=>{
    if (closed) return; closed = true;
    if (save) await commitEdit(id, field, inp.value);
    render();
  };
  inp.addEventListener('keydown', e=>{
    if (e.key==='Enter'){ e.preventDefault(); finish(true); }
    else if (e.key==='Escape'){ e.preventDefault(); finish(false); }
  });
  inp.addEventListener('blur', ()=>finish(true));
}

export async function commitEdit(id, field, raw){
  const b = S.books.find(x=>x.id===id); if (!b) return;
  const v = raw.trim(), body = {};
  if (field==='title'){
    if (!v){ toast('Title cannot be empty'); return; }
    if (v===b.title) return;
    body.title = v; b.title = v;
  } else {
    if (!v){ toast('Year left unchanged (clearing isn’t supported here)'); return; }
    const y = parseInt(v,10);
    if (isNaN(y)){ toast('Year must be a number'); return; }
    if (y===b.published_year) return;
    body.published_year = y; b.published_year = y;
  }
  try { await api('PATCH','/api/books/'+id, body); toast('Saved'); }
  catch(e){ toast(e.message); loadAll(); }
}

export function afterCursorMove(){
  render();
  const el = document.querySelector('tr.cursor');
  if (el) el.scrollIntoView({ block:'nearest' });
}

/// The bar that appears when rows are selected. Rebuilt on every render so the
/// count is honest and the tag list matches the tags that currently exist.
export function renderSelectionBar(){
  const bar = document.getElementById('selbar');
  if (!bar) return;
  const n = S.selected.size;
  if (n === 0){ bar.classList.add('hidden'); bar.innerHTML = ''; return; }
  const groups = S.groups || [];
  // Untag offers only what some selected book carries; anything else would
  // change nothing.
  const worn = groups.filter(g => [...S.selected].some(id => S.members.has(key(g.id, id))));
  const items = (list, add, none) => list.length
    ? list.map(g => `<button type="button" data-act="bulktag" data-add="${add}" data-id="${esc(g.id)}">${esc(g.name)}</button>`).join('')
    : `<p class="label">${none}</p>`;
  const menu = (id, label, body) => `
    <div class="menu-wrap">
      <button type="button" class="tool" id="${id}-btn" ${menuAttrs('m-' + id)}>${label}${icon('up')}</button>
      <div class="menu up hidden" id="m-${id}">${body}</div>
    </div>`;
  const focused = focusKey();
  bar.classList.remove('hidden');
  bar.innerHTML = `
    <input type="hidden" id="bulktag">
    <span class="count">${n} selected</span>
    <span class="sep"></span>
    ${menu('tag', 'Tag', items(groups, 1, 'No tags yet. Make one with New tag in the Library menu.'))}
    ${menu('untag', 'Untag', items(worn, 0, 'None of these books has a tag.'))}
    <button type="button" class="tool" onclick="openBulkEdit()">Edit</button>
    <button type="button" class="tool" onclick="enrichSelected()">Fetch metadata</button>
    <button type="button" class="tool" onclick="uploadToSelected()">Upload file</button>
    <button type="button" class="tool" onclick="clearSelection()">Clear selection</button>
    <span class="spacer"></span>
    <button type="button" class="tool danger" onclick="deleteSelected()">${icon('trash')}Delete</button>`;
  refocus(focused);
}

export function clearSelection(){ S.selected.clear(); render(); }

/// Keeps the books' bar directly under the header, and the sticky table head
/// directly under that. Both heights follow the typeface, and the bar takes a
/// second line on a narrower window: measured, or things float or leave a gap.
export function syncStickyHead(){
  const nav = document.getElementById('nav');
  const bar = document.getElementById('topbar');
  if (!nav || !bar) return;
  const top = nav.getBoundingClientRect().height;
  const style = document.documentElement.style;
  style.setProperty('--bar-top', top + 'px');
  style.setProperty('--thead-top', top + bar.getBoundingClientRect().height + 'px');
}
