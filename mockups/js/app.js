(() => {
  const E = window.Engine, $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const esc = (s) => String(s).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
  const plural = (n, w = 'photo') => `${n} ${w}${n === 1 ? '' : 's'}`;
  const ICON = {
    side: '<rect x="3" y="4.5" width="18" height="15" rx="2.5"/><path d="M9 4.5v15"/>',
    keys: '<rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6.5 10h.01M10 10h.01M14 10h.01M17.5 10h.01M8 14h8"/>',
    export: '<path d="M12 15V3.5M8 7l4-3.5L16 7M5 12v6.5A1.5 1.5 0 0 0 6.5 20h11a1.5 1.5 0 0 0 1.5-1.5V12"/>',
    star: '<path d="m12 3.5 2.6 5.4 5.9.8-4.3 4.1 1 5.9L12 16.9l-5.2 2.8 1-5.9L3.500 9.700l5.900-.8z"/>',
    photo: '<rect x="3" y="5" width="18" height="14" rx="2.500"/><circle cx="8.500" cy="10" r="1.500"/><path d="m4 18 5-4.500 3 2.500 4-4.500 5 5"/>',
    heart: '<path d="M12 20S4 15 4 9.300A4.300 4.300 0 0 1 12 7a4.300 4.300 0 0 1 8 2.300C20 15 12 20 12 20z"/>',
    flag: '<path d="M6 21V4M6 4.500h11.500L15 8.500l2.500 4H6"/>',
    x: '<path d="m6 6 12 12M18 6 6 18"/>', check: '<path d="m5 12.500 4.500 4.500L19 7.500"/>', plus: '<path d="M12 5v14M5 12h14"/>',
    sliders: '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
    album: '<rect x="4" y="8" width="16" height="12" rx="2"/><path d="M6.500 5h11"/>',
    undo: '<path d="M8 5 4 9l4 4M4 9h10a5.500 5.500 0 0 1 0 11h-3"/>', redo: '<path d="m16 5 4 4-4 4M20 9H10a5.500 5.500 0 0 0 0 11h3"/>',
    crop: '<path d="M7 2.500V17h14.500M2.500 7H17v14.500"/>', split: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M12 3v18"/>',
    rotate: '<path d="M19 12a7 7 0 1 1-2.500-5.400M17 2.500v4.500h-4.500"/>', flip: '<path d="M12 3v18M9 7 3.500 17H9zM15 7l5.500 10H15z"/>',
    chev: '<path d="m9 5 7 7-7 7"/>', zoom: '<circle cx="10.500" cy="10.500" r="6.500"/><path d="m15.500 15.500 5 5M10.500 8v5M8 10.500h5"/>'
  };
  const icon = (n, solid) => `<svg class="od-icon${solid ? ' solid' : ''}" viewBox="0 0 24 24" aria-hidden="true">${ICON[n]}</svg>`;
  $$('[data-i]').forEach((n) => { n.innerHTML = icon(n.dataset.i); });

  /* ---------- state ---------- */
  const albums = LIBRARY.albums.map((a) => ({ ...a, ids: [...a.ids] }));
  const presets = PRESETS.map((p) => ({ ...p }));
  const photos = LIBRARY.photos.map(([id, w, h, name, place, date, rating, flag, fav]) => {
    const edit = E.newEdit();
    return { id, w, h, name, place, date, rating, flag, fav: !!fav, edit, hist: [{ label: 'Original', edit: E.clone(edit) }], hi: 0, ver: 0, thumb: null };
  });
  const by = Object.fromEntries(photos.map((p) => [p.id, p]));
  const S = { view: 'library', src: 'all', stars: 0, flag: 'any', sort: 'new', q: '', sel: new Set(['coast']), act: 'coast', clip: null, preset: presets[1], strength: 100, pBefore: false, crop: null, aspect: 'free', before: false, split: false, wipe: 50, zoom: false, mix: 5, list: [] };
  const cur = () => by[S.act], selected = () => photos.filter((p) => S.sel.has(p.id));

  const queue = new Set(); let working = false;
  function commit(p, label) {
    p.hist = p.hist.slice(0, p.hi + 1); p.hist.push({ label, edit: E.clone(p.edit) }); p.hi++; touch(p);
  }
  function step(p, to) { if (to < 0 || to >= p.hist.length) return; p.hi = to; p.edit = E.clone(p.hist[to].edit); touch(p); }
  function touch(p) { p.ver++; queueThumb(p); }
  [['coast', 1, 70], ['tokyo', 13, 80], ['alley', 9, 100], ['fog', 3, 75], ['camp', 15, 60]].forEach(([id, i, s]) => {
    const p = by[id]; p.edit = E.withPreset(p.edit, presets[i], s); commit(p, presets[i].name);
  });

  /* ---------- thumbnails ---------- */
  function queueThumb(p) { queue.add(p.id); if (!working) { working = true; setTimeout(drain, 30); } }
  async function drain() {
    const c = document.createElement('canvas');
    while (queue.size) {
      const id = queue.values().next().value, p = by[id]; queue.delete(id);
      try {
        const ver = p.ver;
        if (E.isPristine(p.edit)) p.thumb = null;
        else { await E.render(c, p, p.edit, 420); if (ver === p.ver) p.thumb = c.toDataURL('image/jpeg', .86); }
      } catch { /* keep the previous thumbnail */ }
      $$(`img[data-thumb="${id}"]`).forEach((n) => { n.src = src(p); const li = n.closest('li'); if (li) li.style.setProperty('--ratio', ratio(p)); });
      await new Promise((r) => setTimeout(r, 0));
    }
    working = false;
  }
  const src = (p) => p.thumb || `assets/stock/${p.id}.jpg`;
  const ratio = (p) => E.geometry(p, p.edit).ratio.toFixed(4);

  /* ---------- library ---------- */
  const SRC = {
    all: ['All photos', 'photo', () => true], fav: ['Favorites', 'heart', (p) => p.fav], edited: ['Edited', 'sliders', (p) => !E.isPristine(p.edit)],
    picks: ['Picks', 'flag', (p) => p.flag === 1], rejected: ['Rejected', 'x', (p) => p.flag === -1]
  };
  const inSrc = (k) => SRC[k] ? SRC[k][2] : ((a) => (p) => a.ids.includes(p.id))(albums.find((a) => a.id === k));
  function filtered() {
    const f = inSrc(S.src), q = S.q.trim().toLowerCase();
    const l = photos.filter((p) => f(p) && p.rating >= S.stars && (S.flag === 'any' || p.flag === +S.flag) &&
      (!q || [p.name, p.place, ...albums.filter((a) => a.ids.includes(p.id)).map((a) => a.name)].join(' ').toLowerCase().includes(q)));
    const s = { new: (a, b) => b.date.localeCompare(a.date), old: (a, b) => a.date.localeCompare(b.date), rating: (a, b) => b.rating - a.rating, name: (a, b) => a.name.localeCompare(b.name) };
    return l.sort(s[S.sort]);
  }
  const stars = (n, id) => [1, 2, 3, 4, 5].map((i) => `<button tabindex="-1" class="${i <= n ? 'on' : ''}" data-act="rate" data-id="${id}" data-n="${i}" aria-label="${plural(i, 'star')}">${icon('star', i <= n)}</button>`).join('');
  const marks = (p) => (p.fav ? icon('heart', true) : '') + (E.isPristine(p.edit) ? '' : icon('sliders')) + (p.flag === 1 ? icon('flag', true) : p.flag === -1 ? icon('x') : '');
  const label = (p) => `${p.name}, ${p.rating ? plural(p.rating, 'star') : 'no rating'}${p.flag === 1 ? ', pick' : p.flag === -1 ? ', rejected' : ''}${E.isPristine(p.edit) ? '' : ', edited'}`;
  const cell = (p, check, under) => `<li class="cell" data-cell="${p.id}" style="--ratio:${ratio(p)}">
    <button class="pic" data-act="pick" data-id="${p.id}" tabindex="-1" aria-label="${esc(label(p))}"><img data-thumb="${p.id}" src="${src(p)}" width="${p.w}" height="${p.h}" alt="" loading="lazy" draggable="false"></button>
    ${check ? `<button class="check" data-act="toggle" data-id="${p.id}" tabindex="-1" aria-label="Add ${esc(p.name)} to selection">${icon('check')}</button>` : ''}
    ${under ? `<div class="under"><div class="stars">${stars(p.rating, p.id)}</div><div class="marks">${marks(p)}</div></div>` : ''}</li>`;

  function drawSidebar() {
    const row = (k, name, ic, n) => `<li><button class="src" data-act="src" data-k="${k}" aria-current="${S.src === k}">${icon(ic)}<span class="od-fill od-truncate">${esc(name)}</span><span class="muted num">${n}</span></button></li>`;
    $('#sidebar').innerHTML = `<h3>Library</h3><ul>${Object.entries(SRC).map(([k, [n, i, f]]) => row(k, n, i, photos.filter(f).length)).join('')}</ul>
      <h3>Albums</h3><ul>${albums.map((a) => row(a.id, a.name, 'album', a.ids.length)).join('')}</ul>
      <button class="src muted" data-act="newAlbum">${icon('plus')}<span>New album</span></button>`;
  }
  function drawLists() {
    S.list = filtered();
    const a = albums.find((x) => x.id === S.src);
    $('#gTitle').textContent = a ? a.name : SRC[S.src][0]; $('#gCount').textContent = plural(S.list.length);
    $('#fStars').innerHTML = [1, 2, 3, 4, 5].map((i) => `<button class="${i <= S.stars ? 'on' : ''}" data-act="minStars" data-n="${i}" aria-pressed="${i === S.stars}" aria-label="${plural(i, 'star')} or more">${icon('star', i <= S.stars)}</button>`).join('');
    $('#grid').innerHTML = S.list.map((p) => cell(p, true, true)).join(''); $('#grid').hidden = !S.list.length;
    const none = !S.list.length, filters = S.stars || S.flag !== 'any' || S.q;
    $('#empty').hidden = !none;
    if (none) {
      $('#eTitle').textContent = filters ? 'No photos match' : 'Nothing here yet';
      $('#eText').textContent = filters ? 'Try a lower rating, a different flag or another search.' : a ? 'Select photos in your library, then choose Add to album.' : 'Photos show up here as you flag, favorite or edit them.';
      $('#eBtn').textContent = filters ? 'Clear filters' : 'Show all photos';
    }
    const film = S.list.length ? S.list : [cur()];
    $$('[data-film]').forEach((n) => { n.innerHTML = film.map((p) => cell(p, n.dataset.film === 'check')).join(''); });
    drawSidebar(); drawSel();
  }
  function drawSel() {
    document.body.classList.toggle('multi', S.sel.size > 1);
    const tab = S.list.some((p) => p.id === S.act) ? S.act : S.list[0] && S.list[0].id;
    $$('[data-cell]').forEach((n) => {
      const id = n.dataset.cell, on = n.closest('#edit') ? id === S.act : S.sel.has(id), pic = $('.pic', n);
      n.classList.toggle('sel', on); n.classList.toggle('act', id === S.act && S.sel.size > 1 && !n.closest('#edit')); n.classList.toggle('rej', by[id].flag === -1);
      pic.setAttribute('aria-pressed', on); pic.tabIndex = id === tab || S.list.length === 0 ? 0 : -1;
      const c = $('.check', n); if (c) c.setAttribute('aria-pressed', on);
    });
    drawInfo(); syncPresetBar();
  }
  function drawInfo() {
    const l = selected(), box = $('#info');
    if (!l.length) { box.innerHTML = '<h2>No photo selected</h2><p class="muted">Select a photo to rate, organize or edit it.</p>'; return; }
    const one = l.length === 1 ? l[0] : null, all = (f) => l.every(f);
    const g = one && E.geometry(one, one.edit), al = one && albums.filter((a) => a.ids.includes(one.id)).map((a) => a.name);
    const flag = (v, n, ic) => `<button class="btn" data-act="flag" data-n="${v}" aria-pressed="${all((p) => p.flag === v)}">${icon(ic)}${n}</button>`;
    box.innerHTML = `${one ? `<img class="preview" data-thumb="${one.id}" src="${src(one)}" alt="${esc(one.name)}">` : ''}
      <h2>${one ? esc(one.name) : `${plural(l.length)} selected`}</h2>
      ${one ? `<dl class="facts"><dt>Taken</dt><dd>${new Date(one.date + 'T12:00').toLocaleDateString('en-US', { month: 'long', day: 'numeric', year: 'numeric' })}</dd>
        ${one.place ? `<dt>Place</dt><dd>${esc(one.place)}</dd>` : ''}<dt>Size</dt><dd class="num">${Math.round(g.width)} × ${Math.round(g.height)}</dd>
        <dt>Albums</dt><dd>${al.length ? esc(al.join(', ')) : 'None'}</dd><dt>Edits</dt><dd>${E.isPristine(one.edit) ? 'None' : esc([one.edit.preset, one.edit.look && one.edit.look.name].filter(Boolean).join(' + ') || 'Custom')}</dd></dl>` : ''}
      <div class="od-row flags">${flag(1, 'Pick', 'flag')}${flag(-1, 'Reject', 'x')}</div>
      <div class="acts"><button class="btn primary full" data-act="view" data-v="edit">Edit${one ? ' photo' : ' first photo'}</button>
        <button class="btn full" data-act="view" data-v="presets">Apply a preset</button>
        <button class="btn full" data-act="toAlbum">Add to album</button>
        <button class="btn full" data-act="fav">${all((p) => p.fav) ? 'Remove from favorites' : 'Add to favorites'}</button>
        <button class="btn" data-act="copy" ${one ? '' : 'disabled'}>Copy edits</button><button class="btn" data-act="paste" ${S.clip ? '' : 'disabled'}>Paste edits</button></div>`;
  }
  function select(id, how) {
    const film = S.list.map((p) => p.id);
    if (how === 'toggle') { S.sel.has(id) && S.sel.size > 1 ? S.sel.delete(id) : S.sel.add(id); S.act = S.sel.has(id) ? id : [...S.sel][0]; }
    else if (how === 'range') { const [a, b] = [film.indexOf(S.act), film.indexOf(id)].sort((x, y) => x - y); film.slice(Math.max(0, a), b + 1).forEach((i) => S.sel.add(i)); S.act = id; }
    else { S.sel = new Set([id]); S.act = id; }
    afterActive();
  }
  let shown = null;
  function afterActive() {
    if (shown !== S.act) { if (S.crop) endCrop(true); shown = S.act; S.before = false; if (S.view === 'presets') drawTiles(); }
    drawSel();
    if (S.view === 'edit') { syncPanel(); draw(); } if (S.view === 'presets') drawPreset();
    const n = $(`#${S.view} [data-cell="${S.act}"]`); if (n) n.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }

  /* ---------- views ---------- */
  const narrow = matchMedia('(max-width: 1080px)');
  const syncSide = () => $('#sideBtn').setAttribute('aria-expanded', document.body.classList.contains('side') === narrow.matches);
  narrow.addEventListener('change', syncSide);
  function go(v) {
    if (S.crop) endCrop(true);
    S.view = v;
    ['library', 'edit', 'presets'].forEach((k) => { $('#' + k).hidden = k !== v; });
    $$('.top nav [data-v]').forEach((b) => b.dataset.v === v ? b.setAttribute('aria-current', 'page') : b.removeAttribute('aria-current'));
    $('#searchBox').hidden = v !== 'library'; $('#sideBtn').hidden = v !== 'library';
    if (!S.sel.size) S.sel.add(S.act); if (!S.sel.has(S.act)) S.act = [...S.sel][0];
    drawLists(); shown = null; afterActive();
    try { history.replaceState(null, '', '#' + v); } catch { /* sandboxed preview */ }
  }

  /* ---------- edit panel ---------- */
  const row = (k, name, min = -100, max = 100, st = 1, cls = '') => `<div class="sl" data-row="${k}"><label for="r-${k}" data-reset="${k}">${name}</label><input type="number" data-k="${k}" min="${min}" max="${max}" step="${st}" aria-label="${name} value"><input type="range" id="r-${k}" class="${cls}" data-k="${k}" min="${min}" max="${max}" step="${st}"></div>`;
  const sec = (name, body, open) => `<details class="sec" ${open ? 'open' : ''}><summary>${name}${icon('chev')}</summary><div class="in">${body}</div></details>`;
  const MIXC = ['#e25454', '#e58a3c', '#dcc63f', '#55b95a', '#45bcc0', '#4f7fe6', '#8f62dc', '#d256b8'];
  $('#secs').innerHTML = [
    sec('Light', row('exposure', 'Exposure', -4, 4, .05) + row('contrast', 'Contrast') + row('highlights', 'Highlights') + row('shadows', 'Shadows') + row('whites', 'Whites') + row('blacks', 'Blacks'), true),
    sec('Color', row('temp', 'Temperature', -100, 100, 1, 't-temp') + row('tint', 'Tint', -100, 100, 1, 't-tint') + row('vibrance', 'Vibrance') + row('saturation', 'Saturation'), true),
    sec('Look', `<div class="look"><label class="od-field"><span class="muted">Imported LUT</span><select id="look"></select></label>
      <div class="sl" id="lookRow"><label for="lookAmt">Amount</label><output class="num" id="lookOut" for="lookAmt" style="text-align:right"></output><input type="range" id="lookAmt" min="0" max="100"></div>
      <p class="muted" id="lookNone">Import a .cube file to use it here.</p><button class="btn" data-act="import">Import</button></div>`),
    sec('Curve', `<svg class="curve" id="curve" viewBox="0 0 256 256" role="group" aria-label="Tone curve"><path d="M64 0V256M128 0V256M192 0V256M0 64H256M0 128H256M0 192H256" stroke="#3a3a3a" fill="none"/><path d="M0 256 256 0" stroke="#555" fill="none"/><path id="curvePath" stroke="#fff" stroke-width="2" fill="none"/><g id="curvePts"></g></svg><p class="muted" style="padding-top:8px">Click to add a point. Double-click a point to remove it.</p>`),
    sec('Color mixer', `<div class="chips" role="group" aria-label="Color to adjust">${E.MIX.map((n, i) => `<button data-act="mix" data-n="${i}" aria-label="${n}" style="--c:${MIXC[i]}"><span></span></button>`).join('')}</div><h3 id="mixName" style="padding-top:12px"></h3>` + row('mh', 'Hue') + row('ms', 'Saturation') + row('ml', 'Brightness')),
    sec('Toning', row('shHue', 'Shadow color', 0, 360, 1, 't-hue') + row('shAmt', 'Shadow amount', 0) + row('hiHue', 'Highlight color', 0, 360, 1, 't-hue') + row('hiAmt', 'Highlight amount', 0)),
    sec('Detail and effects', row('clarity', 'Clarity') + row('dehaze', 'Dehaze') + row('sharpen', 'Sharpening', 0) + row('noise', 'Noise reduction', 0) + row('vignette', 'Vignette') + row('grain', 'Grain', 0)),
    sec('History', '<ul class="log" id="log"></ul>')
  ].join('');
  const key = (k) => /^m[hsl]$/.test(k) ? `m${S.mix}${k[1]}` : k;
  function fill(r) {
    const min = +r.min, max = +r.max, v = (r.value - min) / (max - min) * 100, z = min < 0 ? -min / (max - min) * 100 : 0;
    r.style.setProperty('--a', Math.min(v, z) + '%'); r.style.setProperty('--b', Math.max(v, z) + '%');
  }
  function syncPanel() {
    const p = cur();
    $$('#secs [data-k]').forEach((n) => { if (n !== document.activeElement || n.type === 'range') n.value = p.edit.p[key(n.dataset.k)]; if (n.type === 'range') fill(n); });
    $$('.chips button').forEach((b, i) => b.setAttribute('aria-pressed', i === S.mix)); $('#mixName').textContent = E.MIX[S.mix];
    $('#log').innerHTML = p.hist.map((h, i) => `<li><button data-act="jump" data-n="${i}" aria-current="${i === p.hi}">${esc(h.label)}</button></li>`).reverse().join('');
    $('#pasteBtn').disabled = !S.clip; $('#resetBtn').disabled = E.isPristine(p.edit);
    drawLook(); drawCurve(); drawTools();
  }
  const looks = () => presets.filter((x) => x.group === 'Looks');
  function drawLook() {
    const l = cur().edit.look, all = looks(), a = $('#lookAmt');
    $('#look').innerHTML = `<option value="">None</option>${all.map((x) => `<option value="${x.look.id}">${esc(x.name)}</option>`).join('')}`;
    $('#look').value = l ? l.id : ''; $('#look').disabled = !all.length; $('#lookNone').hidden = !!all.length; $('#lookRow').hidden = !l;
    if (l) { a.value = l.amount; fill(a); $('#lookOut').textContent = `${l.amount}%`; }
  }
  function drawTools() {
    const p = cur(), b = (act, name, ic, on, dis) => `<button class="btn" data-act="${act}" ${on === undefined ? '' : `aria-pressed="${on}"`} ${dis ? 'disabled' : ''}>${icon(ic)}<span>${name}</span></button>`;
    const had = document.activeElement && document.activeElement.closest('#tools') && document.activeElement.dataset.act;
    if (S.crop) {
      $('#tools').innerHTML = `<label class="od-row">Shape<select id="aspect">${[['free', 'Freeform'], ['orig', 'Original'], ['1', 'Square'], ['1.5', '3:2'], ['0.6667', '2:3'], ['0.8', '4:5'], ['1.7778', '16:9']].map(([v, n]) => `<option value="${v}" ${v === S.aspect ? 'selected' : ''}>${n}</option>`).join('')}</select></label>
        <label class="strength">Straighten<input type="range" id="angle" min="-20" max="20" step=".1" value="${p.edit.angle}"><output class="num od-nowrap" id="angleOut">${p.edit.angle}°</output></label>
        ${b('rotate', 'Rotate', 'rotate')}${b('flip', 'Flip', 'flip')}<span class="od-fill"></span><button class="btn" data-act="cropCancel">Cancel</button><button class="btn primary" data-act="cropDone">Done</button>`;
      fill($('#angle'));
    } else {
      $('#tools').innerHTML = `${b('undo', 'Undo', 'undo', undefined, p.hi === 0)}${b('redo', 'Redo', 'redo', undefined, p.hi >= p.hist.length - 1)}<span class="od-fill"></span>
        ${b('crop', 'Crop', 'crop')}${b('before', 'Original', 'photo', S.before)}${b('split', 'Compare', 'split', S.split)}${b('zoom', 'Zoom 2×', 'zoom', S.zoom)}
        ${S.split ? `<label class="strength">Divider<input type="range" id="wipe" min="0" max="100" value="${S.wipe}"></label>` : ''}`;
    }
    const again = had && $(`#tools [data-act="${had}"]:not(:disabled)`); if (again) again.focus();
  }

  /* ---------- drawing ---------- */
  function size(stage, r, zoom) {
    const box = $('.scroller', stage), W = Math.max(40, box.clientWidth - 40), H = Math.max(40, box.clientHeight - 40), z = zoom ? 2 : 1;
    const w = Math.min(W, H * r) * z, f = $('.frame', stage); f.style.width = `${w}px`; f.style.height = `${w / r}px`;
    return Math.min(2400, Math.round(Math.max(w, w / r) * Math.min(2, devicePixelRatio || 1)));
  }
  let seq = 0, busy = false, again = false;
  async function draw() {
    if (S.view !== 'edit') return;
    if (busy) { again = true; return; } busy = true;
    const p = cur(), st = $('#eStage'), after = $('.after', st), before = $('.before', st), full = !!S.crop;
    const long = size(st, E.geometry(p, p.edit, full).ratio, S.zoom && !full);
    const plain = E.newEdit(); Object.assign(plain, { crop: p.edit.crop, angle: p.edit.angle, rot: p.edit.rot, flip: p.edit.flip });
    try {
      const r = await E.render(after, p, S.before && !full ? plain : p.edit, long, { full, hist: true });
      const split = S.split && !full && !S.before;
      if (split) await E.render(before, p, plain, long);
      before.hidden = !split; $('.wipe', st).hidden = !split; setWipe();
      $('#tagL').hidden = !(split || (S.before && !full)); $('#tagL').textContent = S.before ? 'Original' : 'Before'; $('#tagR').hidden = !split;
      after.setAttribute('aria-label', `${p.name}${S.before ? ', original' : ''}`);
      if (r && r.hist) drawHist(r.hist);
      drawCropBox();
    } catch { toast('This photo couldn’t be opened. Try selecting it again.'); }
    busy = false; if (again) { again = false; draw(); }
  }
  function setWipe() { const st = $('#eStage'); $('.before', st).style.clipPath = `inset(0 ${100 - S.wipe}% 0 0)`; $('.wipe', st).style.left = `${S.wipe}%`; }
  function drawHist(h) {
    const c = $('#hist'), x = c.getContext('2d'); c.width = 640; c.height = 184;
    const top = Math.max(...h.flatMap((a) => [...a].slice(1, 63))) || 1; x.globalCompositeOperation = 'lighter';
    ['#b23a3a', '#3a9a3a', '#3a5cc4'].forEach((col, i) => { x.fillStyle = col; x.beginPath(); x.moveTo(0, 184); h[i].forEach((v, n) => x.lineTo(n / 63 * 640, 184 - Math.min(1, v / top) * 168)); x.lineTo(640, 184); x.fill(); });
  }
  new ResizeObserver(() => { if (S.view === 'edit') draw(); else if (S.view === 'presets') drawPreset(); }).observe($('#app'));

  /* ---------- curve ---------- */
  function drawCurve() {
    const c = cur().edit.curve, f = E.curveFn(c); let d = '';
    for (let i = 0; i <= 64; i++) d += `${i ? 'L' : 'M'}${i * 4} ${(256 - f(i / 64) * 256).toFixed(1)}`;
    $('#curvePath').setAttribute('d', d);
    const foc = document.activeElement && document.activeElement.dataset && document.activeElement.dataset.pt;
    $('#curvePts').innerHTML = c.map(([x, y], i) => `<circle data-pt="${i}" cx="${x * 256}" cy="${256 - y * 256}" r="6" tabindex="0" role="slider" aria-label="Curve point ${i + 1}" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(y * 100)}"></circle>`).join('');
    if (foc !== undefined && foc !== null) { const n = $(`[data-pt="${foc}"]`); if (n) n.focus(); }
  }
  function movePt(i, x, y) {
    const c = cur().edit.curve, last = c.length - 1;
    const lo = i ? c[i - 1][0] + .02 : 0, hi = i < last ? c[i + 1][0] - .02 : 1;
    c[i] = [Math.min(hi, Math.max(lo, x)), Math.min(1, Math.max(0, y))]; drawCurve(); draw();
  }
  const curve = $('#curve'); let cd = null;
  const cxy = (e) => { const r = curve.getBoundingClientRect(); return [(e.clientX - r.left) / r.width, 1 - (e.clientY - r.top) / r.height]; };
  curve.addEventListener('pointerdown', (e) => {
    const c = cur().edit.curve, [x, y] = cxy(e); let i = e.target.dataset.pt;
    if (i === undefined) { if (c.length > 7) return; i = c.findIndex((p) => p[0] > x); if (i < 1) i = x <= c[0][0] ? 0 : c.length - 1; else c.splice(i, 0, [x, y]); }
    cd = { i: +i, moved: e.target.dataset.pt === undefined }; curve.setPointerCapture(e.pointerId); if (cd.moved) movePt(cd.i, x, y); e.preventDefault();
    const n = $(`[data-pt="${cd.i}"]`); if (n) n.focus();
  });
  curve.addEventListener('pointermove', (e) => { if (cd) { cd.moved = true; movePt(cd.i, ...cxy(e)); } });
  const endCurve = () => { if (cd && cd.moved) { commit(cur(), 'Curve'); syncPanel(); } cd = null; };
  curve.addEventListener('pointerup', endCurve); curve.addEventListener('pointercancel', endCurve);
  const dropPt = (i) => { const c = cur().edit.curve; if (i > 0 && i < c.length - 1) { c.splice(i, 1); commit(cur(), 'Remove curve point'); syncPanel(); draw(); $(`[data-pt="${i - 1}"]`).focus(); } };
  // Pointer capture retargets dblclick to the svg, so find the nearest point by position.
  curve.addEventListener('dblclick', (e) => { const [x, y] = cxy(e); dropPt(cur().edit.curve.findIndex((p) => Math.hypot(p[0] - x, p[1] - y) < .05)); });
  curve.addEventListener('keydown', (e) => {
    const i = +e.target.dataset.pt; if (Number.isNaN(i)) return; const [x, y] = cur().edit.curve[i];
    const d = { ArrowUp: [0, .02], ArrowDown: [0, -.02], ArrowLeft: [-.02, 0], ArrowRight: [.02, 0] }[e.key];
    if (d) { e.preventDefault(); e.stopPropagation(); movePt(i, x + d[0], y + d[1]); commit(cur(), 'Curve'); syncPanel(); }
    if (e.key === 'Delete' || e.key === 'Backspace') { e.preventDefault(); dropPt(i); }
  });

  /* ---------- crop ---------- */
  const geo = (e) => JSON.stringify([e.crop, e.angle, e.rot, e.flip]);
  function startCrop() { const e = cur().edit; S.crop = { id: S.act, was: E.clone(e) }; S.aspect = 'free'; S.before = false; $('#eStage').classList.add('cropping'); drawTools(); draw(); }
  function endCrop(keep) {
    const p = by[S.crop.id], was = S.crop.was; S.crop = null; $('#eStage').classList.remove('cropping'); $('#crop').hidden = true;
    if (!keep) p.edit = was; else if (geo(p.edit) !== geo(was)) commit(p, 'Crop');
    if (S.view === 'edit') { syncPanel(); draw(); }
  }
  function drawCropBox() {
    const b = $('#crop'); b.hidden = !S.crop; if (!S.crop) return; const c = cur().edit.crop;
    Object.assign(b.style, { left: c.x * 100 + '%', top: c.y * 100 + '%', width: c.w * 100 + '%', height: c.h * 100 + '%' });
  }
  const normRatio = () => { const base = E.geometry(cur(), cur().edit, true).base; return S.aspect === 'free' ? 0 : S.aspect === 'orig' ? 1 : +S.aspect / base; };
  function fitAspect() {
    const n = normRatio(), c = cur().edit.crop; if (!n) return; const cx = c.x + c.w / 2, cy = c.y + c.h / 2;
    const w = Math.min(1, n), h = w / n; cur().edit.crop = { w, h, x: Math.min(1 - w, Math.max(0, cx - w / 2)), y: Math.min(1 - h, Math.max(0, cy - h / 2)) }; drawCropBox();
  }
  const cropEl = $('#crop'); let drag = null;
  cropEl.addEventListener('pointerdown', (e) => { drag = { h: e.target.dataset.h, x: e.clientX, y: e.clientY, c: { ...cur().edit.crop }, r: $('#eStage .frame').getBoundingClientRect() }; cropEl.setPointerCapture(e.pointerId); });
  cropEl.addEventListener('pointermove', (e) => {
    if (!drag) return; const { c, h, r } = drag, dx = (e.clientX - drag.x) / r.width, dy = (e.clientY - drag.y) / r.height;
    if (!h) { cur().edit.crop = { ...c, x: Math.min(1 - c.w, Math.max(0, c.x + dx)), y: Math.min(1 - c.h, Math.max(0, c.y + dy)) }; return drawCropBox(); }
    const W = h[1] === 'w', N = h[0] === 'n', ax = W ? c.x + c.w : c.x, ay = N ? c.y + c.h : c.y, mw = W ? ax : 1 - ax, mh = N ? ay : 1 - ay, n = normRatio();
    let w = Math.min(mw, Math.max(.08, c.w + (W ? -dx : dx))), t = Math.min(mh, Math.max(.08, c.h + (N ? -dy : dy)));
    if (n) { t = w / n; if (t > mh) { t = mh; w = t * n; } }
    cur().edit.crop = { x: W ? ax - w : ax, y: N ? ay - t : ay, w, h: t }; drawCropBox();
  });
  ['pointerup', 'pointercancel'].forEach((t) => cropEl.addEventListener(t, () => { drag = null; }));
  cropEl.addEventListener('keydown', (e) => {
    const d = { ArrowUp: [0, -.01], ArrowDown: [0, .01], ArrowLeft: [-.01, 0], ArrowRight: [.01, 0] }[e.key]; if (!d) return; e.preventDefault(); e.stopPropagation();
    const c = cur().edit.crop; c.x = Math.min(1 - c.w, Math.max(0, c.x + d[0])); c.y = Math.min(1 - c.h, Math.max(0, c.y + d[1])); drawCropBox();
  });

  /* ---------- presets ---------- */
  let tileRun = 0;
  function drawTiles() {
    const groups = [...new Set(presets.map((p) => p.group))], g = $('#pGroup'), was = g.value || 'all';
    g.innerHTML = `<option value="all">All presets</option>${groups.map((n) => `<option>${esc(n)}</option>`).join('')}`; g.value = was;
    const p = cur(), top = $('#tiles').scrollTop;
    $('#tiles').innerHTML = groups.filter((n) => g.value === 'all' || n === g.value).map((n) => `<h3>${esc(n)}</h3><ul>${presets.map((x, i) => x.group === n ? `<li><button class="tile" data-act="preset" data-n="${i}" style="--ratio:${ratio(p)}"><canvas data-tile="${i}" width="300" height="${Math.round(300 / ratio(p))}"></canvas><span class="name od-truncate">${esc(x.name)}</span></button></li>` : '').join('')}</ul>`).join('');
    $('#tiles').scrollTop = top; markTile();
    const run = ++tileRun;
    (async () => { for (const c of $$('[data-tile]')) { if (run !== tileRun) return; try { await E.render(c, p, E.withPreset(p.edit, presets[c.dataset.tile], 100), 320, { stale: () => run !== tileRun }); } catch { return; } await new Promise((r) => setTimeout(r, 0)); } })();
  }
  const markTile = () => $$('.tile').forEach((t) => t.setAttribute('aria-pressed', presets[t.dataset.n] === S.preset));
  let pBusy = false, pAgain = false;
  async function drawPreset() {
    if (S.view !== 'presets') return; if (pBusy) { pAgain = true; return; } pBusy = true;
    const p = cur(), st = $('#pStage'), c = $('.after', st), orig = E.withPreset(p.edit, { name: null, p: {} }, 100); orig.look = null;
    const long = size(st, E.geometry(p, p.edit).ratio);
    try { await E.render(c, p, S.pBefore ? orig : E.withPreset(p.edit, S.preset, S.strength), long); c.setAttribute('aria-label', `${p.name} with ${S.pBefore ? 'no preset' : S.preset.name}`); $('#pTag').textContent = S.pBefore ? 'Original' : S.preset.name; }
    catch { toast('This photo couldn’t be opened. Try selecting it again.'); }
    pBusy = false; if (pAgain) { pAgain = false; drawPreset(); }
  }
  function syncPresetBar() {
    $('#applyBtn').textContent = `Apply to ${plural(S.sel.size)}`; $('#pBefore').setAttribute('aria-pressed', S.pBefore);
    $('#allFilm').textContent = S.list.length && S.list.every((p) => S.sel.has(p.id)) ? 'Select one' : 'Select all';
  }

  /* ---------- batch edits, toast, dialogs ---------- */
  function batch(list, label, fn, msg) {
    list.forEach((p) => { fn(p); commit(p, label); });
    const vers = list.map((p) => [p, p.hi]); drawLists(); if (S.view === 'edit') { syncPanel(); draw(); }
    toast(msg, 'Undo', () => { vers.forEach(([p, h]) => { if (p.hi === h) step(p, h - 1); }); drawLists(); if (S.view === 'edit') { syncPanel(); draw(); } if (S.view === 'presets') drawPreset(); });
  }
  let tt, undoFn;
  function toast(msg, act, fn) { const t = $('#toast'); t.innerHTML = `<span>${esc(msg)}</span>${act ? `<button data-act="toastAct">${act}</button>` : ''}`; undoFn = fn; t.hidden = false; clearTimeout(tt); tt = setTimeout(() => { t.hidden = true; }, act ? 7000 : 4000); }
  $$('dialog').forEach((d) => { d.setAttribute('closedby', d.id === 'perm' ? 'closerequest' : 'any'); d.addEventListener('close', () => { if (!document.activeElement || document.activeElement === document.body) { const n = $(`#${S.view} .pic[tabindex="0"]`); if (n && !$('#app').inert) n.focus(); } }); });
  let nameCb;
  function askName(title, lab, cb) { $('#nameT').textContent = title; $('#nameL').textContent = lab; $('#nameIn').value = ''; $('#nameE').hidden = true; nameCb = cb; $('#nameDlg').showModal(); $('#nameIn').focus(); }
  function nameOk() { const v = $('#nameIn').value.trim(), er = v ? nameCb(v) : 'Enter a name to save it.'; $('#nameE').hidden = !er; $('#nameE').textContent = er || ''; if (er) $('#nameIn').focus(); else $('#nameDlg').close(); }

  async function doExport() {
    const l = selected(), type = $('#xFmt').value, edge = +$('#xSize').value, b = $('#xOk'); b.disabled = true; $('#xErr').hidden = true;
    try {
      for (const [i, p] of l.entries()) {
        b.textContent = `Exporting ${i + 1} of ${l.length}`;
        const c = document.createElement('canvas'), g = E.geometry(p, p.edit), full = Math.round(Math.max(g.width, g.height));
        await E.render(c, p, p.edit, edge ? Math.min(edge, full) : full);
        const blob = await new Promise((r) => c.toBlob(r, type, $('#xQ').value / 100)), a = document.createElement('a');
        a.href = URL.createObjectURL(blob); a.download = `${p.name}.${type === 'image/png' ? 'png' : 'jpg'}`; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 8000);
        await new Promise((r) => setTimeout(r, 250));
      }
      $('#exportDlg').close(); toast(`${plural(l.length)} sent to your Downloads folder`);
    } catch { $('#xErr').textContent = 'Export stopped because a photo couldn’t be read. Try again.'; $('#xErr').hidden = false; }
    b.disabled = false; b.textContent = 'Export';
  }

  /* ---------- import ---------- */
  function freeName(n) { let v = n, i = 2; while (presets.some((x) => x.name.toLowerCase() === v.toLowerCase())) v = `${n} ${i++}`; return v; }
  async function importFiles(files) {
    const res = [], added = [];
    for (const f of files) {
      const ext = (/\.([^.]+)$/.exec(f.name) || [, ''])[1].toLowerCase(), base = f.name.replace(/\.[^.]+$/, '').trim() || 'Untitled';
      try {
        if (ext === 'lrtemplate') throw Error('This is Lightroom’s older preset format. Open it in Lightroom and export it as .xmp first.');
        if (ext !== 'cube' && ext !== 'xmp') throw Error('Only .cube and .xmp files can be imported.');
        if (f.size > 80e6) throw Error('The file is too large.');
        const text = await f.text(); let x;
        if (ext === 'cube') {
          const id = `look${Date.now()}-${added.length}`, table = Importer.parseCube(text), name = freeName(base);
          E.addLook(id, table); x = { name, group: 'Looks', look: { id, name, amount: 100 } }; res.push({ f: name, ok: 'Added to Looks.' });
        } else {
          const r = Importer.parseXmp(text); x = { name: freeName(r.name || base), group: 'Imported presets', p: r.p, curve: r.curve };
          res.push({ f: x.name, ok: 'Added to Imported presets.', skip: r.skipped });
        }
        presets.unshift(x); added.push(x);
      } catch (err) { res.push({ f: f.name, bad: err.message }); }
    }
    if (added.length) {
      const x = added[0];
      if (S.view === 'edit' && !S.crop && added.length === 1 && x.look) { const p = cur(); p.edit = E.withPreset(p.edit, x, 100); commit(p, x.name); draw(); }
      if (S.view === 'edit') syncPanel(); else { S.preset = x; S.strength = 100; S.pBefore = false; $('#strength').value = 100; fill($('#strength')); $('#strengthOut').textContent = '100%'; $('#pGroup').value = 'all'; if (S.view === 'presets') { drawTiles(); $('#tiles').scrollTop = 0; syncPresetBar(); drawPreset(); } }
    }
    if (res.some((r) => r.bad || (r.skip && r.skip.length))) {
      $('#importT').textContent = added.length ? `Imported ${added.length} of ${plural(res.length, 'file')}` : 'Nothing was imported';
      $('#importList').innerHTML = res.map((r) => `<li><strong>${esc(r.f)}</strong><span class="${r.bad ? 'err' : ''}">${esc(r.bad || r.ok)}</span>${r.skip && r.skip.length ? `<span>Left out: ${esc(r.skip.join(', '))}.</span>` : ''}</li>`).join('');
      $('#importDlg').showModal();
    } else if (added.length) toast(added.length === 1 ? `Imported ${added[0].name}` : `Imported ${plural(added.length, 'file')}`, S.view === 'presets' ? '' : 'Show', () => go('presets'));
  }
  $('#files').addEventListener('change', async (e) => { const l = [...e.target.files]; e.target.value = ''; if (l.length) await importFiles(l); });
  const hasFiles = (e) => e.dataTransfer && [...e.dataTransfer.types].includes('Files');
  const canDrop = () => !$('#app').inert && !$('dialog[open]');
  document.addEventListener('dragover', (e) => { if (hasFiles(e)) { e.preventDefault(); document.body.classList.toggle('drop', canDrop()); } });
  document.addEventListener('dragleave', (e) => { if (!e.relatedTarget) document.body.classList.remove('drop'); });
  document.addEventListener('drop', (e) => { if (!hasFiles(e)) return; e.preventDefault(); document.body.classList.remove('drop'); if (canDrop()) importFiles([...e.dataTransfer.files]); });

  /* ---------- connect ---------- */
  let imp;
  const stepTo = (s) => { $$('#connect .step').forEach((n) => { n.hidden = n.dataset.step !== s; }); const h = $(`[data-step="${s}"] h1`); if (h) h.focus({ preventScroll: true }); };
  function enter(v) { clearInterval(imp); $('#connect').hidden = true; $('#app').inert = false; go(v); }
  function importNow() {
    let n = 0; stepTo('import'); const show = () => { $('#prog').value = n; $('#progText').textContent = `${n} of ${photos.length} photos, ${albums.length} albums`; }; show();
    clearInterval(imp); imp = setInterval(() => { n++; show(); if (n >= photos.length) { enter('library'); const f = $('#grid .pic[tabindex="0"]'); if (f) f.focus(); } }, 80);
  }

  /* ---------- actions ---------- */
  const setAll = (fn) => { selected().forEach(fn); drawLists(); };
  const A = {
    ask: () => $('#perm').showModal(), allow: () => { $('#perm').close(); importNow(); }, deny: () => { $('#perm').close(); stepTo('denied'); },
    cancelImport: () => { clearInterval(imp); stepTo('intro'); },
    side: () => { document.body.classList.toggle('side'); syncSide(); }, view: (d) => go(d.v), keys: () => $('#keysDlg').showModal(), close: (d, n) => n.closest('dialog').close(),
    src: (d) => { S.src = d.k; if (narrow.matches) { document.body.classList.remove('side'); syncSide(); } drawLists(); $('#gridWrap').scrollTop = 0; const n = $(`[data-k="${CSS.escape(d.k)}"].src`); if (n) n.focus(); },
    minStars: (d) => { S.stars = S.stars === +d.n ? 0 : +d.n; drawLists(); $(`#fStars [data-n="${d.n}"]`).focus(); },
    clear: () => { if (!(S.stars || S.flag !== 'any' || S.q)) S.src = 'all'; S.stars = 0; S.flag = 'any'; S.q = ''; $('#q').value = ''; $('#fFlag').value = 'any'; drawLists(); const n = $('#grid .pic[tabindex="0"]') || $('.src'); n.focus(); },
    pick: (d, n, e) => { const film = n.closest('#edit'); select(d.id, film ? '' : e.metaKey || e.ctrlKey ? 'toggle' : e.shiftKey ? 'range' : ''); },
    toggle: (d) => select(d.id, 'toggle'),
    rate: (d) => { const p = by[d.id]; p.rating = p.rating === +d.n ? 0 : +d.n; drawLists(); },
    flag: (d) => { const v = +d.n, on = selected().every((p) => p.flag === v); setAll((p) => { p.flag = on ? 0 : v; }); $(`#info [data-act="flag"][data-n="${v}"]`).focus(); },
    fav: () => { const on = selected().every((p) => p.fav); setAll((p) => { p.fav = !on; }); $('#info [data-act="fav"]').focus(); },
    newAlbum: () => askName('New album', 'Album name', (v) => { if (albums.some((a) => a.name.toLowerCase() === v.toLowerCase())) return 'You already have an album with that name.'; albums.push({ id: `a${Date.now()}`, name: v, ids: [] }); S.src = albums[albums.length - 1].id; drawLists(); }),
    toAlbum: () => { const l = selected(); $('#albumT').textContent = `Albums for ${plural(l.length)}`; $('#albumList').innerHTML = albums.map((a) => { const n = l.filter((p) => a.ids.includes(p.id)).length; return `<label class="rowlab"><input type="checkbox" value="${a.id}" ${n === l.length ? 'checked' : ''}><span class="od-fill od-truncate">${esc(a.name)}</span>${n && n < l.length ? `<span class="muted">${n} already in</span>` : ''}</label>`; }).join(''); $$('#albumList input').forEach((i) => { i.dataset.was = i.checked; }); $('#albumDlg').showModal(); },
    albumOk: () => { $$('#albumList input').forEach((i) => { if (String(i.checked) === i.dataset.was) return; const a = albums.find((x) => x.id === i.value), s = new Set(a.ids); S.sel.forEach((id) => i.checked ? s.add(id) : s.delete(id)); a.ids = [...s]; }); drawLists(); $('#albumDlg').close(); toast('Albums updated'); },
    nameOk, import: () => $('#files').click(),
    mix: (d) => { S.mix = +d.n; syncPanel(); },
    undo: () => { step(cur(), cur().hi - 1); syncPanel(); draw(); }, redo: () => { step(cur(), cur().hi + 1); syncPanel(); draw(); },
    jump: (d) => { step(cur(), +d.n); syncPanel(); draw(); $(`#log [data-n="${d.n}"]`).focus(); },
    reset: () => batch([cur()], 'Reset', (p) => { p.edit = E.newEdit(); }, 'Edits removed'),
    copy: () => { S.clip = E.clone(cur().edit); drawInfo(); $('#pasteBtn').disabled = false; toast(`Copied edits from ${cur().name}`); },
    paste: () => { if (!S.clip) return; const l = S.view === 'edit' ? [cur()] : selected(); batch(l, 'Paste edits', (p) => { const c = E.clone(S.clip); Object.assign(p.edit, { p: c.p, curve: c.curve, preset: c.preset, strength: c.strength, look: c.look }); }, `Pasted edits to ${plural(l.length)}`); },
    savePreset: () => askName('Save as preset', 'Preset name', (v) => { if (presets.some((x) => x.name.toLowerCase() === v.toLowerCase())) return 'That name is taken. Try another.'; const e = cur().edit, p = {}; Object.keys(E.DEF).forEach((k) => { if (e.p[k] !== E.DEF[k]) p[k] = e.p[k]; }); const x = { name: v, group: 'My presets', p, curve: E.clone(e.curve), look: e.look && { ...e.look } }; presets.unshift(x); S.preset = x; toast(`Saved ${v}`, 'Show presets', () => go('presets')); }),
    before: () => { S.before = !S.before; drawTools(); draw(); }, split: () => { S.split = !S.split; S.before = false; drawTools(); draw(); }, zoom: () => { S.zoom = !S.zoom; drawTools(); draw(); },
    crop: () => { startCrop(); $('#crop').focus(); }, cropDone: () => { endCrop(true); $('#tools [data-act="crop"]').focus(); }, cropCancel: () => { endCrop(false); $('#tools [data-act="crop"]').focus(); },
    rotate: () => { const e = cur().edit, c = e.crop; e.rot = (e.rot + (e.flip ? 3 : 1)) % 4; e.crop = { x: 1 - c.y - c.h, y: c.x, w: c.h, h: c.w }; fitAspect(); draw(); },
    flip: () => { const e = cur().edit; e.flip = !e.flip; e.angle = -e.angle || 0; e.crop.x = 1 - e.crop.x - e.crop.w; drawTools(); draw(); },
    preset: (d) => { S.preset = presets[d.n]; S.pBefore = false; markTile(); syncPresetBar(); drawPreset(); },
    pBefore: () => { S.pBefore = !S.pBefore; syncPresetBar(); drawPreset(); },
    allFilm: () => { const all = S.list.every((p) => S.sel.has(p.id)); S.sel = new Set(all ? [S.act] : S.list.map((p) => p.id)); if (!S.sel.has(S.act)) S.act = [...S.sel][0]; afterActive(); },
    applyPreset: () => { const l = selected(), x = S.preset, s = S.strength; batch(l, `${x.name} ${s}%`, (p) => { p.edit = E.withPreset(p.edit, x, s); }, `Applied ${x.name} to ${plural(l.length)}`); },
    export: () => { if (!S.sel.size) return toast('Select a photo to export first'); if (S.crop) endCrop(true); $('#exportT').textContent = `Export ${plural(S.sel.size)}`; $('#xErr').hidden = true; fill($('#xQ')); $('#exportDlg').showModal(); },
    exportOk: doExport, toastAct: () => { $('#toast').hidden = true; if (undoFn) undoFn(); }
  };
  document.addEventListener('click', (e) => { const n = e.target.closest('[data-act]'); if (n && !n.disabled) A[n.dataset.act](n.dataset, n, e); });
  $('#grid').addEventListener('dblclick', (e) => { if (e.target.closest('.pic')) go('edit'); });
  $$('dialog').forEach((d) => d.addEventListener('click', (e) => { if (e.target !== d || d.id === 'perm' || 'closedBy' in d) return; const r = d.getBoundingClientRect(); if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) d.close(); }));

  document.addEventListener('input', (e) => {
    const t = e.target, k = t.dataset.k;
    if (k && t.closest('#secs')) {
      if (t.value === '' || Number.isNaN(+t.value)) return; const v = Math.min(+t.max, Math.max(+t.min, +t.value)), p = cur(); p.edit.p[key(k)] = v; S.before = false;
      $$(`#secs [data-k="${k}"]`).forEach((n) => { if (n !== t) n.value = v; if (n.type === 'range') fill(n); }); draw();
    } else if (t.id === 'q') { S.q = t.value; drawLists(); }
    else if (t.id === 'fSize') { fill(t); $('#grid').style.setProperty('--row', `${t.value}px`); }
    else if (t.id === 'strength') { S.strength = +t.value; fill(t); $('#strengthOut').textContent = `${t.value}%`; S.pBefore = false; syncPresetBar(); drawPreset(); }
    else if (t.id === 'angle') { cur().edit.angle = +t.value; fill(t); $('#angleOut').textContent = `${(+t.value).toFixed(1)}°`; draw(); }
    else if (t.id === 'lookAmt') { cur().edit.look.amount = +t.value; S.before = false; fill(t); $('#lookOut').textContent = `${t.value}%`; draw(); }
    else if (t.id === 'wipe') { S.wipe = +t.value; fill(t); setWipe(); }
    else if (t.id === 'xQ') { fill(t); $('#xQOut').textContent = `${t.value}%`; }
  });
  document.addEventListener('change', (e) => {
    const t = e.target, k = t.dataset.k;
    if (k && t.closest('#secs')) { const p = cur(), v = p.edit.p[key(k)], name = $(`[data-row="${k}"] label`).textContent; if (v !== p.hist[p.hi].edit.p[key(k)]) commit(p, `${/^m[hsl]$/.test(k) ? E.MIX[S.mix] + ' ' + name.toLowerCase() : name} ${v > 0 && +t.min < 0 ? '+' : ''}${v}`); t.value = v; syncPanel(); draw(); }
    else if (t.id === 'fFlag') { S.flag = t.value; drawLists(); } else if (t.id === 'fSort') { S.sort = t.value; drawLists(); }
    else if (t.id === 'look') { const p = cur(), x = looks().find((y) => y.look.id === t.value); p.edit.look = x ? { ...x.look } : null; S.before = false; commit(p, x ? x.name : 'Remove look'); syncPanel(); draw(); }
    else if (t.id === 'lookAmt') { const p = cur(); commit(p, `${p.edit.look.name} ${t.value}%`); syncPanel(); }
    else if (t.id === 'aspect') { S.aspect = t.value; fitAspect(); } else if (t.id === 'pGroup') drawTiles();
    else if (t.id === 'xFmt') $('#xQWrap').hidden = t.value === 'image/png';
  });
  $('#secs').addEventListener('dblclick', (e) => { const k = e.target.dataset.reset; if (!k) return; const p = cur(), kk = key(k); if (p.edit.p[kk] === E.DEF[kk]) return; p.edit.p[kk] = E.DEF[kk]; commit(p, `Reset ${e.target.textContent.toLowerCase()}`); syncPanel(); draw(); });

  document.addEventListener('keydown', (e) => {
    const t = e.target, typing = t.matches('input:not([type="range"]):not([type="checkbox"]), select');
    if (t.id === 'nameIn' && e.key === 'Enter') { e.preventDefault(); return nameOk(); }
    if ($('#app').inert || $('dialog[open]') || typing) return;
    const m = e.metaKey || e.ctrlKey, k = e.key.toLowerCase(), done = () => e.preventDefault();
    if (m) {
      if (k === 'z' && S.view === 'edit' && !S.crop) { done(); e.shiftKey ? A.redo() : A.undo(); }
      else if (k === 'z' && !$('#toast').hidden && undoFn) { done(); A.toastAct(); }
      else if (k === 'a' && S.view !== 'edit' && S.list.length) { done(); S.sel = new Set(S.list.map((p) => p.id)); if (!S.sel.has(S.act)) S.act = S.list[0].id; afterActive(); }
      else if (k === 'c' && !String(getSelection())) { done(); A.copy(); } else if (k === 'v') { done(); if (!S.crop) A.paste(); }
      return;
    }
    if (e.altKey) return;
    if (S.crop) { if (k === 'enter' && !t.matches('button')) { done(); A.cropDone(); } else if (k === 'escape') { done(); A.cropCancel(); } return; }
    if (k === 'g') go('library'); else if (k === 'e') go('edit'); else if (k === 'd') go('presets');
    else if (/^[0-5]$/.test(k)) { setAll((p) => { p.rating = +k; }); refocus(); }
    else if ('pxu'.includes(k)) { setAll((p) => { p.flag = { p: 1, x: -1, u: 0 }[k]; }); refocus(); }
    else if (k === 'r') { if (S.view !== 'edit') go('edit'); A.crop(); }
    else if (k === '\\') { if (S.view === 'edit') A.before(); else if (S.view === 'presets') A.pBefore(); }
    else if (k === 'escape' && S.view !== 'edit') { S.sel = new Set([S.act]); drawSel(); }
    else if (k.startsWith('arrow') && !t.matches('input') && S.list.length) {
      const l = S.list.map((p) => p.id), i = l.indexOf(S.act); let to = i;
      if (k === 'arrowleft') to = i - 1; else if (k === 'arrowright') to = i + 1;
      else if (S.view === 'library' && i >= 0) {
        const c = $$('#grid .cell').map((n) => n.getBoundingClientRect()), a = c[i], up = k === 'arrowup', mid = a.left + a.width / 2; let best = Infinity;
        c.forEach((r, j) => { if (up ? r.top > a.top - 10 : r.top < a.top + 10) return; const d = Math.abs(r.top - a.top) * 10 + Math.abs(r.left + r.width / 2 - mid); if (d < best) { best = d; to = j; } });
      } else return;
      done(); to = Math.max(0, Math.min(l.length - 1, to)); select(l[to], e.shiftKey && S.view !== 'edit' ? 'range' : ''); refocus();
    }
  });
  function refocus() { const n = $(`#${S.view} [data-cell="${S.act}"] .pic`); if (n) n.focus({ preventScroll: true }); }

  $$('input[type="range"]').forEach(fill); syncSide();
  if (!E.live) setTimeout(() => toast('This browser can’t preview adjustments. Try a current version of Safari or Chrome.'), 400);
  const start = location.hash.slice(1); if (['library', 'edit', 'presets'].includes(start)) enter(start);
})();
