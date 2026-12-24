'use strict';
const $ = id => document.getElementById(id);
const stage = $('stage'), world = $('world'), overlay = $('overlay'), marquee = $('marquee');

// Items: { blob, left, top, width, height, flipped, grayscale, el }. World space is y-down; items[0] is the bottom layer.
let items = [], selection = new Set();
let zoom = 1, pan = { x: 0, y: 0 };
let file = null, dirty = false, revision = 0, generation = 0;
let undoStack = [], redoStack = [];
let drag = null, spaceDown = false, mouse = null;

const size = () => ({ w: stage.clientWidth, h: stage.clientHeight });
const center = () => ({ x: size().w / 2, y: size().h / 2 });
const toWorld = p => ({ x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom });
const clampZoom = z => Math.min(Math.max(z, 0.005), 64);

// MARK: Drawing

function applyCamera() {
  world.style.transform = `translate(${pan.x}px, ${pan.y}px) scale(${zoom})`;
  drawOverlay();
}
function sync(it) {
  Object.assign(it.el.style, { left: it.left + 'px', top: it.top + 'px', width: it.width + 'px', height: it.height + 'px' });
  it.el.classList.toggle('flipped', it.flipped);
  it.el.classList.toggle('gray', it.grayscale);
}
function drawOverlay() {
  while (overlay.children.length > selection.size) overlay.lastChild.remove();
  while (overlay.children.length < selection.size) {
    const d = document.createElement('div');
    d.className = 'sel';
    d.innerHTML = '<i></i><i></i><i></i><i></i>';
    overlay.append(d);
  }
  let n = 0;
  for (const it of selection) {
    Object.assign(overlay.children[n++].style, {
      left: it.left * zoom + pan.x + 'px', top: it.top * zoom + pan.y + 'px', width: it.width * zoom + 'px', height: it.height * zoom + 'px',
    });
  }
  $('hint').hidden = items.length > 0;
}
/** Matches the page's stacking to `items`, touching only what moved. */
function restack() {
  const live = new Set(items.map(i => i.el));
  for (const el of [...world.children]) if (!live.has(el)) el.remove();
  items.forEach((it, i) => { if (world.children[i] !== it.el) world.insertBefore(it.el, world.children[i] || null); });
}
let toastTimer;
function toast(s) {
  if (!s) return;
  $('toast').textContent = s;
  $('toast').classList.add('on');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => $('toast').classList.remove('on'), 1200);
}

function zoomAt(p, f) {
  const w = toWorld(p);
  zoom = clampZoom(zoom * f);
  pan = { x: p.x - w.x * zoom, y: p.y - w.y * zoom };
  applyCamera();
}
function boundsOf(list) {
  const l = Math.min(...list.map(i => i.left)), t = Math.min(...list.map(i => i.top));
  return { left: l, top: t, width: Math.max(...list.map(i => i.left + i.width)) - l, height: Math.max(...list.map(i => i.top + i.height)) - t };
}
function fit(list) {
  if (!list.length) { zoom = 1; pan = { x: 0, y: 0 }; applyCamera(); return; }
  const b = boundsOf(list), s = size(), m = 40;
  zoom = clampZoom(Math.min((s.w - 2 * m) / b.width, (s.h - 2 * m) / b.height));
  pan = { x: s.w / 2 - (b.left + b.width / 2) * zoom, y: s.h / 2 - (b.top + b.height / 2) * zoom };
  applyCamera();
}

// MARK: Items

const srcOf = blob => `refimg://blob/${blob}`;
function loadImage(src) {
  return new Promise((ok, no) => {
    const im = new Image();
    im.crossOrigin = 'anonymous';
    im.onload = () => ok(im);
    im.onerror = () => no(new Error('not an image'));
    im.src = src;
  });
}
function makeItem(o) {
  const el = new Image();
  el.crossOrigin = 'anonymous';
  el.draggable = false;
  el.decoding = 'async';
  el.onload = () => el.classList.add('ready');
  el.onerror = () => el.classList.add('failed');
  el.src = srcOf(o.blob);
  const it = { blob: o.blob, left: o.left, top: o.top, width: o.width, height: o.height, flipped: !!o.flipped, grayscale: !!o.grayscale, el };
  sync(it);
  return it;
}
function add(list) { items.push(...list); restack(); drawOverlay(); }
const selected = () => items.filter(i => selection.has(i));
const itemAt = p => { const w = toWorld(p); return items.findLast(i => w.x >= i.left && w.x <= i.left + i.width && w.y >= i.top && w.y <= i.top + i.height); };
function handleAt(p) {
  for (const it of selection) {
    for (const [sx, sy] of [[1, 1], [-1, 1], [1, -1], [-1, -1]]) {
      const x = (sx > 0 ? it.left + it.width : it.left) * zoom + pan.x, y = (sy > 0 ? it.top + it.height : it.top) * zoom + pan.y;
      if (Math.abs(p.x - x) <= 7 && Math.abs(p.y - y) <= 7) return { it, sx, sy };
    }
  }
  return null;
}

/** Rows of equal height, centered on `c`. */
function arrange(list, c) {
  if (list.length < 2) return;
  const h = list.map(i => i.height).sort((a, b) => a - b)[Math.floor(list.length / 2)];
  const ws = list.map(i => i.width * h / i.height), gap = h * 0.04;
  const rowW = Math.max(Math.sqrt(ws.reduce((a, b) => a + b, 0) * h * 1.6), ...ws);
  const rows = [[]];
  let cur = 0;
  ws.forEach((w, i) => {
    if (cur > 0 && cur + w > rowW) { rows.push([]); cur = 0; }
    rows.at(-1).push(i);
    cur += w + gap;
  });
  let y = c.y - (rows.length * h + (rows.length - 1) * gap) / 2;
  for (const row of rows) {
    let x = c.x - (row.reduce((s, i) => s + ws[i], 0) + gap * (row.length - 1)) / 2;
    for (const i of row) { Object.assign(list[i], { left: x, top: y, width: ws[i], height: h }); x += ws[i] + gap; }
    y += h + gap;
  }
}

// MARK: Undo

const snapshot = () => items.map(it => ({ it, left: it.left, top: it.top, width: it.width, height: it.height, flipped: it.flipped, grayscale: it.grayscale }));
function pushUndo() {
  undoStack.push(snapshot());
  if (undoStack.length > 200) undoStack.shift();
  redoStack = [];
}
function restore(snap) {
  items = snap.map(({ it, ...state }) => { Object.assign(it, state); sync(it); return it; });
  const live = new Set(items);
  selection = new Set([...selection].filter(i => live.has(i)));
  restack();
  drawOverlay();
  changed();
}

// MARK: Saving

let autosave;
function changed() {
  dirty = true;
  revision++;
  updateTitle();
  clearTimeout(autosave);
  // Boards that already have a file save themselves about a second after the last change.
  if (file) autosave = setTimeout(() => (drag ? changed() : save(true)), 1000);
}
const boardName = () => (file ? file.split(/[\\/]/).at(-1).replace(/\.refb$/i, '') : 'RefBoard');
function updateTitle() { host.title((dirty && !file ? '• ' : '') + boardName()); }

const plain = () => items.map(({ el, ...it }) => it);
const toBlob = (cv, type, q) => new Promise(r => cv.toBlob(r, type, q));
function drawItem(ctx, it, x, y, w, h) {
  ctx.save();
  if (it.grayscale) ctx.filter = 'grayscale(1)';
  if (it.flipped) { ctx.translate(2 * x + w, 0); ctx.scale(-1, 1); }
  if (it.el.complete && it.el.naturalWidth) ctx.drawImage(it.el, x, y, w, h);
  else { ctx.fillStyle = '#4d4d4d'; ctx.fillRect(x, y, w, h); }
  ctx.restore();
}
/** The whole board with numbered labels that match README.md and board.json. */
function renderOverview(labels) {
  const b = boundsOf(items), pad = Math.max(b.width, b.height) * 0.02;
  const k = Math.min(2048 / (Math.max(b.width, b.height) + 2 * pad), 4);
  const cv = document.createElement('canvas');
  cv.width = Math.max(1, Math.ceil((b.width + 2 * pad) * k));
  cv.height = Math.max(1, Math.ceil((b.height + 2 * pad) * k));
  const ctx = cv.getContext('2d');
  ctx.fillStyle = '#1c1c1c';
  ctx.fillRect(0, 0, cv.width, cv.height);
  ctx.imageSmoothingQuality = 'high';
  const at = it => [(it.left - b.left + pad) * k, (it.top - b.top + pad) * k];
  for (const it of items) drawItem(ctx, it, ...at(it), it.width * k, it.height * k);
  ctx.font = 'bold 26px "Segoe UI", system-ui, sans-serif';
  ctx.textBaseline = 'middle';
  items.forEach((it, i) => {
    const [x, y] = at(it), t = String(labels[i]), w = ctx.measureText(t).width + 16;
    ctx.fillStyle = 'rgb(217 26 77 / .95)';
    ctx.beginPath();
    ctx.roundRect(x + 8, y + 8, w, 38, 8);
    ctx.fill();
    ctx.fillStyle = '#fff';
    ctx.fillText(t, x + 16, y + 28);
  });
  return cv;
}
let saving = Promise.resolve(true);
function save(silent) {
  if (!file) return saveAs();
  clearTimeout(autosave);
  const target = file, gen = generation;
  saving = saving.then(async () => {
    if (gen !== generation) return true;
    const t = performance.now(), rev = revision;
    // Stored the way the Mac app does: pan measured from the bottom-left corner of the window.
    const doc = { items: plain(), camera: { zoom, panX: pan.x, panY: size().h - pan.y } };
    if (items.length) doc.overview = await (await toBlob(renderOverview(await host.labels(plain())), 'image/jpeg', 0.85)).arrayBuffer();
    const r = await host.writeBoard(target, doc);
    if (r.error) { await host.error(`Couldn't save the board.\n\n${r.error}`); return false; }
    if (rev === revision && gen === generation) { dirty = false; updateTitle(); }
    if (!silent) toast(`Saved in ${Math.round(performance.now() - t)} ms`);
    return true;
  });
  return saving;
}
async function saveAs() {
  const p = await host.pickSave(file);
  if (!p) return false;
  const before = file;
  file = p;
  const ok = await save(false);
  if (!ok) file = before;
  updateTitle();
  return ok;
}
async function confirmDiscard() {
  await saving;
  if (!dirty) return true;
  if (file) return save(true);
  if (!items.length) return true;
  const a = await host.askSave();
  return a === 'save' ? saveAs() : a === 'discard';
}
function reset() {
  generation++;
  clearTimeout(autosave);
  items = []; selection = new Set(); undoStack = []; redoStack = []; drag = null;
  zoom = 1; pan = { x: 0, y: 0 }; file = null; dirty = false;
  restack();
  applyCamera();
}
async function openBoard(p) {
  if (!await confirmDiscard()) return;
  const b = await host.readBoard(p);
  if (b.error) { await host.error(b.error); return; }
  reset();
  zoom = clampZoom(b.camera.zoom);
  pan = { x: b.camera.panX, y: size().h - b.camera.panY };
  file = b.path;
  add(b.items.map(makeItem));
  applyCamera();
  updateTitle();
  const s = size();
  const visible = items.some(i => i.left * zoom + pan.x < s.w && (i.left + i.width) * zoom + pan.x > 0 && i.top * zoom + pan.y < s.h && (i.top + i.height) * zoom + pan.y > 0);
  if (!visible) fit(items);
}
async function exportPDF() {
  if (!items.length) { toast('Nothing to export'); return; }
  const name = file ? boardName() : 'Board', p = await host.pickPdf(name);
  if (!p) return;
  toast('Exporting…');
  const previews = items.map(it => {
    const k = Math.min(1, 1280 / Math.max(it.el.naturalWidth, it.el.naturalHeight, 1)), cv = document.createElement('canvas');
    cv.width = Math.max(1, Math.round((it.el.naturalWidth || it.width) * k));
    cv.height = Math.max(1, Math.round((it.el.naturalHeight || it.height) * k));
    const ctx = cv.getContext('2d');
    ctx.fillStyle = '#fff';
    ctx.fillRect(0, 0, cv.width, cv.height);
    drawItem(ctx, it, 0, 0, cv.width, cv.height);
    return cv.toDataURL('image/jpeg', 0.8);
  });
  const r = await host.exportPdf(p, name, { items: plain(), previews, overview: renderOverview(await host.labels(plain())).toDataURL('image/jpeg', 0.85) });
  if (r.error) host.error(`Couldn't export the PDF.\n\n${r.error}`); else toast('Exported PDF');
}

// MARK: Bringing images in

async function ingest(source, at) {
  const gen = generation, r = await host.ingest(source);
  if (r.board) { await openBoard(r.board); return; }
  if (gen !== generation) return;
  const ready = [];
  for (let img of r.images) {
    try {
      let el = await loadImage(srcOf(img.id));
      if (img.ext === 'svg') {   // stored as PNG so the Mac app can show it too
        const w = el.naturalWidth || 1024, h = el.naturalHeight || 1024, k = 2048 / Math.max(w, h), cv = document.createElement('canvas');
        cv.width = Math.max(1, Math.round(w * k)); cv.height = Math.max(1, Math.round(h * k));
        cv.getContext('2d').drawImage(el, 0, 0, cv.width, cv.height);
        const png = await (await toBlob(cv, 'image/png')).arrayBuffer();
        host.dropBlob(img.id);
        img = await host.addBytes(png, img.source);
        el = await loadImage(srcOf(img.id));
      }
      await host.imageSize(img.id, el.naturalWidth, el.naturalHeight);
      ready.push({ blob: img.id, w: el.naturalWidth, h: el.naturalHeight });
    } catch { host.dropBlob(img.id); }
  }
  if (gen !== generation) return;
  if (!ready.length) { toast(r.nothing ? 'Nothing to paste' : 'No images found'); return; }
  place(ready, at);
}
function place(list, at) {
  pushUndo();
  const c = toWorld(at), s = size(), gap = 10 / zoom;
  const sizes = list.map(({ w, h }) => { const k = Math.min(1, s.w * 0.8 / zoom / w, s.h * 0.8 / zoom / h); return { w: w * k, h: h * k }; });
  let x = c.x - (sizes.reduce((t, z) => t + z.w, 0) + gap * (sizes.length - 1)) / 2;
  const made = list.map((o, i) => {
    const it = makeItem({ blob: o.blob, left: x, top: c.y - sizes[i].h / 2, width: sizes[i].w, height: sizes[i].h });
    x += sizes[i].w + gap;
    return it;
  });
  if (made.length > 3) { arrange(made, c); made.forEach(sync); }
  selection = new Set(made);
  add(made);
  changed();
  if (made.length > 1) toast(`Added ${made.length} images`);
}
/** Reads a drop or paste. Everything on it must be collected before the event ends. */
async function readTransfer(dt, at) {
  const files = [...dt.files], html = dt.getData('text/html');
  const text = [dt.getData('text/uri-list'), dt.getData('text/plain')].join('\n');
  const paths = files.map(f => host.pathOf(f)).filter(Boolean);
  // Browser drags also come as files (temporary ones), but carry the page's HTML; keep their URLs in play.
  const web = html || /^https?:/im.test(text);
  const bytes = web || !paths.length ? await Promise.all(files.map(async f => ({ data: await f.arrayBuffer().catch(() => new ArrayBuffer(0)), name: paths.length ? f.name : '' }))) : [];
  await ingest({ paths: web ? [] : paths, bytes, html, text }, at);
}
addEventListener('dragover', e => { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; });
addEventListener('drop', e => { e.preventDefault(); readTransfer(e.dataTransfer, { x: e.clientX, y: e.clientY }); });
addEventListener('paste', e => { e.preventDefault(); readTransfer(e.clipboardData, mouse || center()); });

// MARK: Mouse

stage.addEventListener('mousedown', e => { if (e.button === 1) e.preventDefault(); });   // no autoscroll
addEventListener('contextmenu', e => e.preventDefault());
stage.addEventListener('pointerdown', e => {
  if (drag) return;
  stage.setPointerCapture(e.pointerId);
  const p = { x: e.clientX, y: e.clientY };
  if (e.button !== 0 || spaceDown) { drag = { kind: 'pan', last: p }; stage.classList.add('panning'); return; }
  const h = handleAt(p);
  if (h) {
    const { it, sx, sy } = h;
    drag = { kind: 'resize', it, sx, sy, ax: sx > 0 ? it.left : it.left + it.width, ay: sy > 0 ? it.top : it.top + it.height, aspect: it.width / it.height, undo: true };
    return;
  }
  const it = itemAt(p);
  if (it) {
    if (e.shiftKey && selection.has(it)) { selection.delete(it); drawOverlay(); return; }
    if (e.shiftKey) selection.add(it); else if (!selection.has(it)) selection = new Set([it]);
    drag = { kind: 'move', last: p, undo: true };
    if (e.altKey) {   // Alt-drag duplicates
      pushUndo();
      const copies = selected().map(makeItem);
      selection = new Set(copies);
      add(copies);
      drag.undo = false;
      changed();
    }
    items = [...items.filter(i => !selection.has(i)), ...selected()];
    restack();
  } else {
    if (!e.shiftKey) selection = new Set();
    drag = { kind: 'marquee', start: p, base: new Set(selection) };
  }
  drawOverlay();
});
stage.addEventListener('pointermove', e => {
  const p = mouse = { x: e.clientX, y: e.clientY };
  if (!drag) return;
  if (drag.kind === 'pan') {
    pan.x += p.x - drag.last.x; pan.y += p.y - drag.last.y;
    applyCamera();
  } else if (drag.kind === 'marquee') {
    const l = Math.min(p.x, drag.start.x), t = Math.min(p.y, drag.start.y), w = Math.abs(p.x - drag.start.x), h = Math.abs(p.y - drag.start.y);
    const a = toWorld({ x: l, y: t }), b = toWorld({ x: l + w, y: t + h });
    selection = new Set([...drag.base, ...items.filter(i => i.left < b.x && i.left + i.width > a.x && i.top < b.y && i.top + i.height > a.y)]);
    Object.assign(marquee.style, { left: l + 'px', top: t + 'px', width: w + 'px', height: h + 'px' });
    marquee.hidden = false;
    drawOverlay();
  } else {
    if (drag.kind === 'move' && p.x === drag.last.x && p.y === drag.last.y) return;
    if (drag.undo) { pushUndo(); drag.undo = false; }
    if (drag.kind === 'move') {
      for (const it of selection) { it.left += (p.x - drag.last.x) / zoom; it.top += (p.y - drag.last.y) / zoom; sync(it); }
    } else {
      const { it, sx, sy, ax, ay, aspect } = drag, c = toWorld(p);
      const w = Math.max(Math.abs(c.x - ax), Math.abs(c.y - ay) * aspect, 8 / zoom), h = w / aspect;
      Object.assign(it, { left: sx > 0 ? ax : ax - w, top: sy > 0 ? ay : ay - h, width: w, height: h });
      sync(it);
    }
    drawOverlay();
    changed();
  }
  drag.last = p;
});
function endDrag() { drag = null; marquee.hidden = true; stage.classList.remove('panning'); }
stage.addEventListener('pointerup', endDrag);
stage.addEventListener('pointercancel', endDrag);
stage.addEventListener('dblclick', e => { const it = itemAt({ x: e.clientX, y: e.clientY }); fit(it ? [it] : items); });

let lastPan = 0;
stage.addEventListener('wheel', e => {
  e.preventDefault();
  const p = { x: e.clientX, y: e.clientY };
  // A mouse wheel turns in whole notches of 120; touchpads scroll in small uneven steps.
  const wheel = e.deltaX === 0 && e.wheelDeltaY !== 0 && e.wheelDeltaY % 120 === 0 && e.timeStamp - lastPan > 300;
  if (wheel) zoomAt(p, Math.exp(e.wheelDeltaY / 120 * 0.15));
  else if (e.ctrlKey || e.metaKey) zoomAt(p, Math.exp(-e.deltaY * 0.01));   // touchpad pinch arrives as Ctrl+wheel
  else { lastPan = e.timeStamp; pan.x -= e.deltaX; pan.y -= e.deltaY; applyCamera(); }
}, { passive: false });
addEventListener('resize', drawOverlay);

// MARK: Commands and keyboard

function edit(f) {
  if (!selection.size) return;
  pushUndo();
  for (const it of selection) { f(it); sync(it); }
  changed();
  drawOverlay();
}
const windowCommand = c => async () => toast(await host.window(c));
const commands = {
  async new() { if (await confirmDiscard()) { reset(); await host.clear(); updateTitle(); } },
  async open() { const p = await host.pickOpen(); if (p) await openBoard(p); },
  save: () => save(false),
  saveAs, exportPDF,
  undo() { if (undoStack.length) { const s = undoStack.pop(); redoStack.push(snapshot()); restore(s); } },
  redo() { if (redoStack.length) { const s = redoStack.pop(); undoStack.push(snapshot()); restore(s); } },
  async copy() {
    const it = selected().at(-1);
    if (!it?.el.naturalWidth) return;
    const cv = document.createElement('canvas');
    cv.width = it.el.naturalWidth; cv.height = it.el.naturalHeight;
    cv.getContext('2d').drawImage(it.el, 0, 0);
    await host.copyPng(await (await toBlob(cv, 'image/png')).arrayBuffer());
    toast('Copied image');
  },
  duplicate() {
    if (!selection.size) return;
    pushUndo();
    const copies = selected().map(it => makeItem({ ...it, left: it.left + 20 / zoom, top: it.top + 20 / zoom }));
    selection = new Set(copies);
    add(copies);
    changed();
  },
  delete() {
    if (!selection.size) return;
    pushUndo();
    items = items.filter(i => !selection.has(i));
    selection = new Set();
    restack(); drawOverlay(); changed();
  },
  selectAll() { selection = new Set(items); drawOverlay(); },
  deselect() { selection = new Set(); drawOverlay(); },
  flip: () => edit(it => { it.flipped = !it.flipped; }),
  gray: () => edit(it => { it.grayscale = !it.grayscale; }),
  arrange() {
    const list = selection.size ? selected() : items;
    if (list.length < 2) return;
    pushUndo();
    const b = boundsOf(list);
    arrange(list, { x: b.left + b.width / 2, y: b.top + b.height / 2 });
    list.forEach(sync); drawOverlay(); changed();
  },
  fit: () => fit(selection.size ? selected() : items),
  actualSize() { zoomAt(center(), 1 / zoom); toast('100%'); },
  async close() { if (await confirmDiscard()) host.window('close'); },
};
for (const c of ['onTop', 'opacityUp', 'opacityDown', 'snapLeft', 'snapRight', 'minimize']) commands[c] = windowCommand(c);

const plainKeys = { h: 'flip', g: 'gray', a: 'arrange', f: 'fit', 1: 'actualSize', t: 'onTop', l: 'snapLeft', r: 'snapRight', delete: 'delete', backspace: 'delete', escape: 'deselect' };
const ctrlKeys = { n: 'new', o: 'open', s: 'save', e: 'exportPDF', z: 'undo', y: 'redo', c: 'copy', d: 'duplicate', a: 'selectAll', m: 'minimize', ']': 'opacityUp', '[': 'opacityDown' };
const nudges = { arrowleft: [-1, 0], arrowright: [1, 0], arrowup: [0, -1], arrowdown: [0, 1] };
addEventListener('keydown', e => {
  const k = e.key.toLowerCase(), ctrl = e.ctrlKey || e.metaKey;
  if (k === ' ') { spaceDown = true; stage.classList.add('space'); e.preventDefault(); return; }
  if (nudges[k] && !ctrl && !e.altKey) {
    if (!selection.size) return;
    if (!e.repeat) pushUndo();
    const s = (e.shiftKey ? 10 : 1) / zoom;
    for (const it of selection) { it.left += nudges[k][0] * s; it.top += nudges[k][1] * s; sync(it); }
    drawOverlay(); changed();
    return;
  }
  const c = ctrl ? (e.shiftKey ? { s: 'saveAs', z: 'redo' }[k] : ctrlKeys[k]) : e.altKey ? null : plainKeys[k];
  if (!c) return;
  e.preventDefault();
  if (!e.repeat || /undo|redo|opacity/.test(c)) commands[c]();
});
addEventListener('keyup', e => { if (e.key === ' ') { spaceDown = false; stage.classList.remove('space'); } });
addEventListener('blur', () => { spaceDown = false; stage.classList.remove('space'); });

host.on('command', c => commands[c]?.());
host.on('toast', toast);
host.on('open-paths', paths => ingest({ paths }, center()));
applyCamera();
host.startupPaths().then(paths => { if (paths.length) ingest({ paths }, center()); });
