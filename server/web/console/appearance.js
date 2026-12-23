// The Appearance dialog: theme, light or dark, and the title typeface. The
// storing and applying is theme.js's job, which every page loads; this only
// asks. Changes apply at once, so there is nothing to confirm or cancel.

import { closeModal } from './dialogs.js';
import { closeNav } from './router.js';

const CHOICES = [
  { key: 'theme', legend: 'Theme',
    options: [['vellum', 'Vellum'], ['dusk', 'Dusk'], ['spore', 'Spore']] },
  { key: 'mode', legend: 'Light or dark',
    options: [['system', 'System'], ['light', 'Light'], ['dark', 'Dark']] },
  { key: 'title', legend: 'Title typeface',
    options: [['serif', 'Serif'], ['blackletter', 'Blackletter'], ['sans', 'Sans']] },
];

export function appearanceHtml(current){
  const groups = CHOICES.map(c => `
    <fieldset class="choices">
      <legend>${c.legend}</legend>
      ${c.options.map(([value, label]) => `
        <label class="choice">
          <input type="radio" name="ap-${c.key}" value="${value}"${
            current(c.key) === value ? ' checked' : ''}
            data-changeact="appearance" data-key="${c.key}">
          ${c.key === 'theme'
            ? `<span class="swatch" data-theme="${value}" aria-hidden="true"><i></i><b></b></span>`
            : ''}
          <span>${label}</span>
        </label>`).join('')}
    </fieldset>`).join('');

  return `
   <div class="modal-bg" onclick="if(event.target===this)closeAppearance()">
    <div class="modal" role="dialog" aria-modal="true" aria-labelledby="ap-heading"
         style="width:min(490px,92vw)"
         onkeydown="if(event.key==='Escape'){event.stopPropagation();closeAppearance()}">
      <h2 id="ap-heading">Appearance</h2>
      ${groups}
      <div class="row">
        <button class="btn primary" type="button" onclick="closeAppearance()">Done</button>
      </div>
    </div></div>`;
}

export function openAppearance(){
  closeNav(false);
  const root = document.getElementById('modal-root');
  root.innerHTML = appearanceHtml(key => window.VellumTheme.get(key));
  const checked = root.querySelector('input:checked');
  if (checked) checked.focus();
}

export function setAppearance(key, value){
  window.VellumTheme.set(key, value);
  // The header's height follows the typeface, and the table header sits under it.
  window.dispatchEvent(new Event('resize'));
}

export function closeAppearance(){
  closeModal();
  // On a narrow screen that button is inside the menu that opening this closed.
  const opener = document.getElementById('appearance-btn');
  if (opener) opener.focus();
  if (opener && opener.offsetParent === null) document.getElementById('nav-toggle').focus();
}
