// Small helpers every module uses: escaping, toasts, and reading a book row.

import { S } from './state.js';

export function esc(s){ return (s??'').toString().replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
export function toast(m){ const t=document.createElement('div'); t.className='toast'; t.textContent=m;
  document.body.appendChild(t); setTimeout(()=>t.remove(),2200); }

/// The few icons the console draws, as inline SVG: stroked in the text colour,
/// and hidden from a screen reader because the button around it has a name.
const ICONS = {
  up: 'M6 15l6-6 6 6',
  down: 'M6 9l6 6 6-6',
  back: 'M20 12H4m7-7-7 7 7 7',
  plus: 'M12 5v14M5 12h14',
  close: 'M7 7l10 10M17 7 7 17',
  check: 'M5 13l4 4L19 7',
  trash: 'M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13',
};
export function icon(name){
  return `<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS[name]}"/></svg>`;
}
/// "Romanian" for "ro"; the code itself where the browser knows no name.
export function languageName(code){
  if (!code) return '';
  try { return new Intl.DisplayNames(['en'], { type:'language' }).of(code) || code; }
  catch(_){ return code; }
}
export function plural(n, one, many){ return n + ' ' + (n === 1 ? one : many || one + 's'); }

export function key(g,b){ return g+'|'+b; }
export function authorStr(b){ return (b.authors||[]).join(', '); }
export function bookTags(b){ return S.groups.filter(g=>S.members.has(key(g.id,b.id))); }

/// The small cover beside an online search result, or ''. The addresses in a
/// result are of full-size covers; both sites have a small one next to it.
export function matchCover(r){
  if (r.cover_id) return 'https://covers.openlibrary.org/b/id/'+r.cover_id+'-S.jpg';
  const url = r.cover_url || (r.other_covers||[])[0] || '';
  return url
    .replace(/^(https:\/\/covers\.openlibrary\.org\/.+)-L\.jpg$/, '$1-S.jpg')
    .replace('fife=w800-h1200', 'fife=w80-h120');
}
