const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { layout, slug, readBoard, writeBoard } = require('../lib/format');

const tmp = t => { const d = fs.mkdtempSync(path.join(os.tmpdir(), 'rb-')); t.after(() => fs.rmSync(d, { recursive: true, force: true })); return d; };
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');
const item = (blob, left, top, o) => ({ blob, left, top, width: 100, height: 100, flipped: false, grayscale: false, ...o });
const camera = { zoom: 2, panX: 5, panY: 6 };

test('labels follow reading order, not layer order', () => {
  assert.deepEqual(layout([item(1, 200, 10), item(1, 0, 300), item(1, 0, 0)]).label, [2, 3, 1]);
});

test('slugs are safe file names', () => {
  assert.equal(slug('My Photo (1).JPG'), '-my-photo-1');
  assert.equal(slug('https://x.com/a/Big%20Wave.png?w=1'), '-big-wave');
  assert.equal(slug('..\\..\\evil:name?.png'), '-evil-name');
  assert.equal(slug(undefined), '');
});

test('a board survives save, autosave and reopening', async t => {
  const dir = path.join(tmp(t), 'My board.refb');
  const blobs = new Map([[7, { data: png, ext: 'png', source: 'a|b.png', width: 1, height: 1 }]]);
  const items = [item(7, -50, -20, { flipped: true }), item(7, 300, 0, { grayscale: true })];
  await writeBoard(dir, { items, camera }, blobs);
  items[0].left = -80;
  await writeBoard(dir, { items, camera }, blobs);
  const b = await readBoard(dir);
  assert.deepEqual(b.camera, camera);
  assert.equal(b.images.length, 1);
  assert.deepEqual(b.images[0].data, png);
  assert.deepEqual(b.items.map(i => [i.left, i.flipped, i.grayscale, i.label]), [[-80, true, false, 1], [300, false, true, 2]]);
  assert.match(fs.readFileSync(path.join(dir, 'README.md'), 'utf8'), /#1 = #2/);
  assert.deepEqual(fs.readdirSync(path.dirname(dir)), ['My board.refb'], 'no temporary folders left behind');
});

test('saving never replaces a folder that is not a board', async t => {
  const dir = path.join(tmp(t), 'x.refb');
  fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'thesis.txt'), 'important');
  await assert.rejects(writeBoard(dir, { items: [], camera }, new Map()), /left alone/);
  assert.equal(fs.readFileSync(path.join(dir, 'thesis.txt'), 'utf8'), 'important');
});

test('a shared board cannot pull in files from outside its folder', async t => {
  const root = tmp(t), dir = path.join(root, 'x.refb');
  await writeBoard(dir, { items: [item(1, 0, 0)], camera }, new Map([[1, { data: png, ext: 'png' }]]));
  fs.writeFileSync(path.join(root, 'secret.png'), png);
  const f = path.join(dir, 'board.json'), j = JSON.parse(fs.readFileSync(f));
  j.images[0].file = '../secret.png';
  fs.writeFileSync(f, JSON.stringify(j));
  await assert.rejects(readBoard(dir), /damaged/);
});
