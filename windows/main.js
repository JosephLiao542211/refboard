const { app, BrowserWindow, ClipboardItem, Menu, clipboard, dialog, ipcMain, net, protocol, screen } = require('electron');
const fs = require('node:fs/promises');
const { existsSync, readFileSync, statSync, writeFileSync } = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { describe, layout, readBoard, writeBoard } = require('./lib/format');
const web = require('./lib/web');

// Original image bytes live here, once each; the page shows them through refimg://blob/<id>.
let blobs = new Map();
let nextID = 1;
function addBlob(data, ext, source, extra) {
  const id = nextID++;
  blobs.set(id, { data, ext, source, ...extra });
  return { id, ext, source };
}
function addImage(data, source) {
  const ext = web.sniff(data);
  return ext && addBlob(data, ext, source);
}

const MIME = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', avif: 'image/avif', bmp: 'image/bmp', svg: 'image/svg+xml' };
protocol.registerSchemesAsPrivileged([{ scheme: 'refimg', privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true } }]);

let win, canClose = false, pending = null;
const send = (ch, ...a) => win?.webContents.send(ch, ...a);

/** A .refb folder, or a file inside one (double-clicked board.json, for example). */
function boardDir(p) {
  if (/\.refb$/i.test(p)) return p;
  const dir = path.dirname(p);
  return /\.refb$/i.test(dir) && path.basename(p) === 'board.json' ? dir : null;
}
const argPaths = (argv, cwd) => argv.slice(app.isPackaged ? 1 : 2).filter(a => !a.startsWith('-')).map(a => path.resolve(cwd, a)).filter(existsSync);

if (!app.requestSingleInstanceLock()) app.quit();
app.on('second-instance', (_, argv, cwd) => {
  if (win?.isMinimized()) win.restore();
  win?.focus();
  const paths = argPaths(argv, cwd);
  if (paths.length) send('open-paths', paths);
});

const boundsFile = () => path.join(app.getPath('userData'), 'window.json');
function savedBounds() {
  try {
    const b = JSON.parse(readFileSync(boundsFile(), 'utf8')), a = screen.getDisplayMatching(b).workArea;
    const visible = b.x < a.x + a.width - 40 && b.x + b.width > a.x + 40 && b.y >= a.y - 10 && b.y < a.y + a.height - 40;
    return visible ? b : {};
  } catch { return {}; }
}

function createWindow() {
  win = new BrowserWindow({
    width: 1100, height: 750, minWidth: 200, minHeight: 160, ...savedBounds(),
    backgroundColor: '#1c1c1c', title: 'RefBoard', icon: path.join(__dirname, 'icon.png'), autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'preload.js'), sandbox: true, contextIsolation: true, spellcheck: false },
  });
  win.webContents.on('will-navigate', e => e.preventDefault());
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.on('page-title-updated', e => e.preventDefault());
  win.on('close', e => {
    if (!canClose) { e.preventDefault(); send('command', 'close'); return; }
    try { writeFileSync(boundsFile(), JSON.stringify(win.getNormalBounds())); } catch { /* position just isn't remembered */ }
  });
  win.webContents.on('render-process-gone', () => { canClose = true; });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
}

function buildMenu() {
  // Keys are handled in the page, so the menu only displays them.
  const it = (label, command, accelerator) => ({ label, accelerator, registerAccelerator: false, click: () => send('command', command) });
  const sep = { type: 'separator' };
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: 'File', submenu: [
      it('New Board', 'new', 'Ctrl+N'), it('Open…', 'open', 'Ctrl+O'), sep, it('Save', 'save', 'Ctrl+S'), it('Save As…', 'saveAs', 'Ctrl+Shift+S'), sep,
      it('Export PDF for Claude…', 'exportPDF', 'Ctrl+E'), sep, { label: 'Exit', click: () => win.close() }] },
    { label: 'Edit', submenu: [
      it('Undo', 'undo', 'Ctrl+Z'), it('Redo', 'redo', 'Ctrl+Y'), sep, it('Copy Image', 'copy', 'Ctrl+C'),
      { label: 'Paste', accelerator: 'Ctrl+V', registerAccelerator: false, click: () => win.webContents.paste() },
      it('Duplicate', 'duplicate', 'Ctrl+D'), it('Delete', 'delete', 'Delete'), it('Select All', 'selectAll', 'Ctrl+A')] },
    { label: 'Image', submenu: [it('Flip Horizontal', 'flip', 'H'), it('Grayscale', 'gray', 'G'), it('Arrange', 'arrange', 'A')] },
    { label: 'View', submenu: [
      it('Fit All / Selection', 'fit', 'F'), it('Actual Size (100%)', 'actualSize', '1'), sep, it('Always on Top', 'onTop', 'T'),
      it('More Opaque', 'opacityUp', 'Ctrl+]'), it('More Transparent', 'opacityDown', 'Ctrl+[')] },
    { label: 'Window', submenu: [it('Snap Left Half', 'snapLeft', 'L'), it('Snap Right Half', 'snapRight', 'R'), it('Minimize', 'minimize', 'Ctrl+M')] },
  ]));
}

// MARK: Bringing images in

async function imagesFromPaths(paths) {
  const files = [];
  for (const p of paths) {
    if (statSync(p, { throwIfNoEntry: false })?.isDirectory()) {
      const kids = (await fs.readdir(p, { withFileTypes: true })).filter(k => k.isFile() && !k.name.startsWith('.'));
      files.push(...kids.map(k => path.join(p, k.name)).sort((a, b) => a.localeCompare(b, undefined, { numeric: true })));
    } else files.push(p);
  }
  const out = [];
  for (const f of files) {
    const data = await fs.readFile(f).catch(() => null);
    if (!data) continue;
    const link = /\.url$/i.test(f) && data.toString().match(/^URL=(.+)$/m)?.[1].trim();   // a link dragged out of a browser
    out.push(link ? await firstImage([link]) : addImage(data, path.basename(f)));
  }
  return out.filter(Boolean);
}

/** Tries each URL in order; the first one that yields an image wins. */
async function firstImage(urls) {
  if (urls.length) send('toast', 'Downloading…');
  for (const u of new Set(urls)) {
    const data = await web.resolveImage(u, (...a) => net.fetch(...a));
    const img = data && addImage(data, /^data:/i.test(u) ? undefined : u);
    if (img) return img;
  }
  return null;
}

/** One drop or paste: files, image bytes, HTML and text, best source first. */
ipcMain.handle('ingest', async (_, { paths = [], bytes = [], html = '', text = '' }) => {
  const board = paths.map(boardDir).find(Boolean);
  if (board) return { board };
  if (paths.length) return { images: await imagesFromPaths(paths) };
  const urls = [...web.imgSources(html), ...web.metaImages(html), ...text.split(/\s+/)].filter(u => /^(https?:|data:)/i.test(u));
  // A known CDN with a full-size original available (Pinterest, X) beats the bytes the browser handed over.
  const better = bytes.length ? await firstImage(urls.filter(u => web.upgrades(u).length)) : null;
  if (better) return { images: [better] };
  const local = bytes.map(b => addImage(Buffer.from(b.data), b.name || 'pasted from clipboard')).filter(Boolean);
  if (local.length) return { images: local };
  const img = await firstImage(urls);
  return { images: img ? [img] : [], nothing: !urls.length && !bytes.length };
});
ipcMain.handle('add-bytes', (_, data, source) => addImage(Buffer.from(data), source));
ipcMain.handle('image-size', (_, id, width, height) => { Object.assign(blobs.get(id) || {}, { width, height }); });
ipcMain.handle('drop-blob', (_, id) => { blobs.delete(id); });

// MARK: Boards

ipcMain.handle('clear', () => { blobs = new Map(); });
ipcMain.handle('read-board', async (_, dir) => {
  try {
    const b = await readBoard(dir);
    blobs = new Map();
    const ids = new Map(b.images.map(im => [im.id, addBlob(im.data, im.ext, im.source, { width: im.width, height: im.height, saved: { dir, rel: im.rel } }).id]));
    return { path: dir, name: path.basename(dir).replace(/\.refb$/i, ''), camera: b.camera, items: b.items.map(it => ({ ...it, blob: ids.get(it.image) })) };
  } catch (e) { return { error: e.message }; }
});
ipcMain.handle('write-board', async (_, dir, doc) => {
  try {
    await writeBoard(dir, { ...doc, overview: doc.overview && Buffer.from(doc.overview) }, blobs);
    return {};
  } catch (e) { return { error: e.message }; }
});

ipcMain.handle('labels', (_, items) => layout(items).label);

const esc = s => String(s).replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`);
/** Page 1: whole board. Then one captioned page per image (four per page past 99 images). */
ipcMain.handle('export-pdf', async (_, file, name, { items, overview, previews }) => {
  const d = describe(items, blobs), many = items.length > 99, n = items.length;
  const cell = r => `<section><h2>Image #${r.label} of ${n}: ${r.region} of the board</h2>
    <p>Top-left at x ${r.x}, y ${r.y} from the board's top-left · shown at ${r.w} × ${r.h} · layer ${r.layer} of ${n} (1 = bottom)<br>
    Edits shown here: ${r.edits} · original ${r.original} px · ${esc(r.image.file)}<br>Source: ${esc(r.source.slice(0, 300))}
    ${r.same.length ? `<br>Same image also placed as ${r.same.map(s => '#' + s).join(', ')}` : ''}</p>
    <div style="background-image:url(${previews[r.index]})"></div></section>`;
  const pages = [];
  for (let i = 0; i < d.rows.length; i += many ? 4 : 1) pages.push(`<article class="${many ? 'four' : ''}">${d.rows.slice(i, i + (many ? 4 : 1)).map(cell).join('')}</article>`);
  const html = `<!doctype html><meta charset="utf-8"><title>RefBoard board: ${esc(name)}</title><style>
    @page{size:11in 8.5in;margin:0}*{box-sizing:border-box;margin:0}body{font:9.5pt "Segoe UI",system-ui,sans-serif;-webkit-print-color-adjust:exact}
    article{width:11in;height:8.5in;padding:.5in;break-after:page;display:grid;gap:.2in;overflow:hidden}article:last-child{break-after:auto}
    .four{grid-template:repeat(2,minmax(0,1fr))/repeat(2,minmax(0,1fr));font-size:7.5pt}section{display:flex;flex-direction:column;min-height:0;min-width:0;overflow-wrap:anywhere}
    h1{font-size:18pt}h2{font-size:14pt}.four h2{font-size:10pt}div{flex:1;min-height:0;margin-top:8pt;background:center top/contain no-repeat}</style>
    <article><section><h1>RefBoard board: ${esc(name)}</h1><p>A reference/mood board of ${n} image${n === 1 ? '' : 's'} arranged on a canvas. This page shows the whole board as laid out; the pink numbers match the pages that follow, which show each image larger with its position, size, layer and edits. Larger images were given more space by the user.</p>
    <div style="background-image:url(${overview})"></div></section></article>${pages.join('')}`;
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'refboard-'));
  const w = new BrowserWindow({ show: false, webPreferences: { sandbox: true, javascript: false } });
  try {
    await fs.writeFile(path.join(dir, 'board.html'), html);
    await w.loadFile(path.join(dir, 'board.html'));
    await fs.writeFile(file, await w.webContents.printToPDF({ preferCSSPageSize: true, printBackground: true }));
    return {};
  } catch (e) { return { error: e.message }; } finally {
    w.destroy();
    await fs.rm(dir, { recursive: true, force: true }).catch(() => {});
  }
});

// MARK: Dialogs and window

ipcMain.handle('pick-open', async () => {
  const r = await dialog.showOpenDialog(win, { title: 'Open a board (choose its .refb folder)', buttonLabel: 'Open Board', properties: ['openDirectory'] });
  return r.canceled ? null : boardDir(r.filePaths[0]) || r.filePaths[0];
});
ipcMain.handle('pick-save', async (_, current) => {
  const r = await dialog.showSaveDialog(win, { title: 'Save board', defaultPath: current || path.join(app.getPath('documents'), 'Board.refb'), filters: [{ name: 'RefBoard Board', extensions: ['refb'] }] });
  return r.canceled || !r.filePath ? null : /\.refb$/i.test(r.filePath) ? r.filePath : r.filePath + '.refb';
});
ipcMain.handle('pick-pdf', async (_, name) => {
  const r = await dialog.showSaveDialog(win, { title: 'Export PDF', defaultPath: path.join(app.getPath('documents'), `${name}.pdf`), filters: [{ name: 'PDF', extensions: ['pdf'] }] });
  return r.canceled ? null : r.filePath;
});
ipcMain.handle('ask-save', async () => {
  const r = await dialog.showMessageBox(win, {
    type: 'question', message: 'Save this board before closing?', detail: "It hasn't been saved yet. Your images will be lost if you don't save.",
    buttons: ['Save', "Don't Save", 'Cancel'], defaultId: 0, cancelId: 2, noLink: true,
  });
  return ['save', 'discard', 'cancel'][r.response];
});
ipcMain.handle('error', (_, message) => dialog.showMessageBox(win, { type: 'error', message: 'RefBoard', detail: message, buttons: ['OK'] }));
ipcMain.handle('title', (_, t) => win.setTitle(t));
ipcMain.handle('copy-png', (_, png) => clipboard.write([new ClipboardItem({ 'image/png': new Blob([png], { type: 'image/png' }) })]));
ipcMain.handle('startup-paths', () => { const p = pending; pending = null; return p || []; });
ipcMain.handle('window', (_, cmd) => {
  if (cmd === 'close') { canClose = true; win.close(); }
  if (cmd === 'minimize') win.minimize();
  if (cmd === 'onTop') { win.setAlwaysOnTop(!win.isAlwaysOnTop()); return `Always on top: ${win.isAlwaysOnTop() ? 'ON' : 'OFF'}`; }
  if (cmd === 'opacityUp' || cmd === 'opacityDown') {
    win.setOpacity(Math.min(1, Math.max(0.15, win.getOpacity() + (cmd === 'opacityUp' ? 0.1 : -0.1))));
    return `Opacity ${Math.round(win.getOpacity() * 100)}%`;
  }
  if (cmd === 'snapLeft' || cmd === 'snapRight') {
    const a = screen.getDisplayMatching(win.getBounds()).workArea, w = Math.round(a.width / 2);
    if (win.isMaximized()) win.unmaximize();
    win.setBounds({ x: cmd === 'snapLeft' ? a.x : a.x + a.width - w, y: a.y, width: w, height: a.height });
  }
});

app.whenReady().then(() => {
  protocol.handle('refimg', req => {
    const b = blobs.get(Number(new URL(req.url).pathname.slice(1)));
    if (!b) return new Response(null, { status: 404 });
    return new Response(b.data, { headers: { 'Content-Type': MIME[b.ext.toLowerCase()] || 'application/octet-stream', 'Access-Control-Allow-Origin': '*' } });
  });
  pending = argPaths(process.argv, process.cwd());
  buildMenu();
  createWindow();
});
app.on('window-all-closed', () => app.quit());
