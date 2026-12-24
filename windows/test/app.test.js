// Drives the real app: open images, edit, save, reopen, export. Set SHOTS=dir to keep screenshots.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const os = require('node:os');
const path = require('node:path');
const zlib = require('node:zlib');
const { _electron } = require('playwright');

function png(w, h, [r, g, b]) {
  const crc = buf => { let c = ~0; for (const x of buf) { c ^= x; for (let k = 0; k < 8; k++) c = c & 1 ? (c >>> 1) ^ 0xedb88320 : c >>> 1; } return ~c >>> 0; };
  const chunk = (t, d) => { const b1 = Buffer.concat([Buffer.from(t), d]), l = Buffer.alloc(4), c = Buffer.alloc(4); l.writeUInt32BE(d.length); c.writeUInt32BE(crc(b1)); return Buffer.concat([l, b1, c]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  const row = Buffer.concat([Buffer.from([0]), ...Array(w).fill(Buffer.from([r, g, b]))]);
  return Buffer.concat([Buffer.from('\x89PNG\r\n\x1a\n', 'latin1'), chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(Buffer.concat(Array(h).fill(row)))), chunk('IEND', Buffer.alloc(0))]);
}

/** Stops the app and, on Windows, its helper processes, which otherwise outlive it. */
function kill(p) {
  if (process.platform === 'win32') spawnSync('taskkill', ['/pid', String(p.pid), '/T', '/F']);
  else p.kill('SIGKILL');
}

test('make, save, reopen and export a board', { timeout: 90000 }, async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rb-app-'));
  const pics = process.env.PICS || path.join(dir, 'pics'), board = path.join(dir, 'Demo.refb'), pdf = path.join(dir, 'Demo.pdf');
  if (!process.env.PICS) {
    fs.mkdirSync(pics);
    [[300, 200, [200, 60, 50]], [200, 300, [50, 160, 90]], [320, 180, [60, 90, 200]], [240, 240, [230, 180, 40]], [280, 200, [150, 70, 170]]]
      .forEach(([w, h, c], i) => fs.writeFileSync(path.join(pics, `pic ${i + 1}.png`), png(w, h, c)));
    fs.writeFileSync(path.join(pics, 'shape.svg'), '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="80"><circle cx="50" cy="40" r="40" fill="teal"/></svg>');
    fs.writeFileSync(path.join(pics, 'notes.txt'), 'not an image, so it should be skipped');
  }
  let count = fs.readdirSync(pics).filter(f => /\.(png|jpg|svg)$/.test(f)).length;
  const launch = (...args) => _electron.launch({
    ...(process.env.APP_EXE ? { executablePath: process.env.APP_EXE } : {}),
    args: [...(process.env.APP_EXE ? [] : [path.join(__dirname, '..')]), `--user-data-dir=${path.join(dir, 'profile')}`, ...args],
  });
  let app = await launch(pics);
  // Killed, not closed: closing a changed board waits on the save prompt.
  t.after(async () => { kill(app.process()); await new Promise(r => setTimeout(r, 500)); fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 }); });
  const shot = async (p, n) => { if (process.env.SHOTS) await p.screenshot({ path: path.join(process.env.SHOTS, n + '.png') }); };
  const errors = [];
  let page = await app.firstWindow();
  page.setDefaultTimeout(15000);
  page.on('pageerror', e => errors.push(e.message));
  page.on('console', m => { if (m.type() === 'error') errors.push(m.text()); });

  const loaded = n => page.waitForFunction(n => document.querySelectorAll('#world img.ready').length === n, n);
  await loaded(count);
  await page.keyboard.press('Escape');
  await page.keyboard.press('f');
  await shot(page, 'arranged');

  // Drag the first image, flip it, make it gray, duplicate, then undo the duplicate.
  const box = await page.locator('#world img').first().boundingBox();
  const at = { x: box.x + box.width / 2, y: box.y + box.height / 2 };
  await page.mouse.move(at.x, at.y);
  await page.mouse.down();
  await page.mouse.move(at.x - 60, at.y - 40, { steps: 4 });
  await page.mouse.up();
  const moved = await page.locator('#world img').last().boundingBox();   // dragging brings it to the front
  assert.ok(Math.abs(moved.x - (box.x - 60)) < 2 && Math.abs(moved.y - (box.y - 40)) < 2, 'image follows the mouse');
  await page.keyboard.press('h');
  await page.keyboard.press('g');
  await page.keyboard.press('Control+d');
  await loaded(count + 1);
  await page.keyboard.press('Control+z');
  await loaded(count);
  await shot(page, 'edited');

  // Zoom with a mouse wheel notch and resize from a corner.
  const zoomOf = () => page.evaluate(() => new DOMMatrix(getComputedStyle(document.getElementById('world')).transform).a);
  const z = await zoomOf();
  await page.mouse.wheel(0, -120);
  await page.waitForTimeout(100);
  assert.ok(await zoomOf() > z, 'mouse wheel zooms');
  await page.keyboard.press('f');
  const top = await page.locator('#world img').last().boundingBox();
  await page.mouse.click(top.x + top.width / 2, top.y + top.height / 2);
  const sel = await page.locator('.sel').boundingBox();
  await page.mouse.move(sel.x + sel.width, sel.y + sel.height);
  await page.mouse.down();
  await page.mouse.move(sel.x + sel.width + 50, sel.y + sel.height + 50, { steps: 3 });
  await page.mouse.up();
  const grown = await page.locator('.sel').boundingBox();
  assert.ok(grown.width > sel.width + 20, 'corner drag resizes');
  assert.ok(Math.abs(grown.width / grown.height - sel.width / sel.height) < 0.05, 'and keeps proportions');

  // Save, then let autosave pick up a nudge.
  await app.evaluate(({ dialog }, [b, p]) => {
    dialog.showSaveDialog = async (_, o) => ({ canceled: false, filePath: o.filters[0].extensions[0] === 'pdf' ? p : b });
    dialog.showMessageBox = async (_, o) => { throw new Error('unexpected dialog: ' + o.detail); };
  }, [board, pdf]);
  await page.keyboard.press('Control+s');
  await page.waitForFunction(() => /^Saved/.test(document.getElementById('toast').textContent));
  const read = () => JSON.parse(fs.readFileSync(path.join(board, 'board.json'), 'utf8'));
  const first = read();
  assert.equal(first.items.length, count);
  assert.ok(first.items.at(-1).flipped && first.items.at(-1).grayscale);
  assert.ok(first.images.every(i => i.pixelWidth > 0 && !i.file.endsWith('.svg')));
  assert.ok(fs.statSync(path.join(board, 'overview.jpg')).size > 5000);
  await page.keyboard.press('ArrowRight');
  await page.waitForTimeout(2000);
  assert.ok(read().items.at(-1).left > first.items.at(-1).left, 'autosave');

  await page.keyboard.press('Control+e');
  await page.waitForFunction(() => document.getElementById('toast').textContent === 'Exported PDF', null, { timeout: 30000 });
  const bytes = fs.readFileSync(pdf);
  assert.equal(bytes.toString('latin1', 0, 5), '%PDF-');
  assert.equal(bytes.toString('latin1').match(/\/Type\s*\/Page\b/g).length, count + 1, 'overview plus one page per image');
  if (process.env.SHOTS) { fs.copyFileSync(pdf, path.join(process.env.SHOTS, 'export.pdf')); fs.cpSync(board, path.join(process.env.SHOTS, 'Demo.refb'), { recursive: true }); }

  if (process.env.CI) {   // skipped on your own computer, where it would replace what you last copied
    await page.keyboard.press('Control+c');
    await page.waitForFunction(() => document.getElementById('toast').textContent === 'Copied image');
    assert.ok(await app.evaluate(({ clipboard }) => clipboard.has('image/png')), 'copy puts an image on the clipboard');
    await page.keyboard.press('Control+v');
    await loaded(count + 1);
    await page.waitForTimeout(2000);
    assert.equal(read().items.length, count + 1, 'paste adds it to the board');
    count++;
  }

  // Quit through the normal close path and open the saved board again.
  const before = read();
  await Promise.all([app.waitForEvent('close'), app.evaluate(({ BrowserWindow }) => { BrowserWindow.getAllWindows()[0].close(); })]);
  app = await launch(board);
  page = await app.firstWindow();
  page.on('pageerror', e => errors.push(e.message));
  await loaded(count);
  assert.equal(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getTitle()), 'Demo');
  assert.deepEqual(read().items, before.items, 'opening does not change the board');
  await shot(page, 'reopened');
  assert.deepEqual(errors, []);
});
