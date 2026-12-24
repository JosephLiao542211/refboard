// .refb package format (v2), shared with the Mac app (Sources/BoardFile.swift).
// Canvas coordinates here are y-down, exactly as stored in board.json.
const fs = require('node:fs/promises');
const path = require('node:path');
const crypto = require('node:crypto');

const ABOUT = 'RefBoard reference board. See README.md for a readable summary. left/top are canvas coordinates with y '
  + "increasing down (README positions are relative to the board's top-left). items are listed bottom layer first; "
  + 'label is the number drawn on overview.jpg. Image files are unmodified originals; flipped/grayscale are display edits.';

/** Reading-order numbering (rows top to bottom, then left to right). */
function layout(items) {
  const x0 = Math.min(...items.map(i => i.left)), y0 = Math.min(...items.map(i => i.top));
  const x1 = Math.max(...items.map(i => i.left + i.width)), y1 = Math.max(...items.map(i => i.top + i.height));
  const bounds = items.length ? { left: x0, top: y0, width: x1 - x0, height: y1 - y0 } : { left: 0, top: 0, width: 0, height: 0 };
  const rows = [];
  for (const i of items.map((_, i) => i).sort((a, b) => items[a].top - items[b].top)) {
    const row = rows.at(-1), first = row && items[row[0]];
    if (first && items[i].top - first.top < Math.min(first.height, items[i].height) * 0.5) row.push(i);
    else rows.push([i]);
  }
  const order = rows.flatMap(r => r.sort((a, b) => items[a].left - items[b].left));
  const label = [];
  order.forEach((i, n) => { label[i] = n + 1; });
  return { bounds, order, label };
}

function region(it, b) {
  const fx = b.width > 0 ? (it.left + it.width / 2 - b.left) / b.width : 0.5;
  const fy = b.height > 0 ? (it.top + it.height / 2 - b.top) / b.height : 0.5;
  const v = fy < 1 / 3 ? 'top' : fy < 2 / 3 ? 'middle' : 'bottom';
  const h = fx < 1 / 3 ? 'left' : fx < 2 / 3 ? 'center' : 'right';
  if (v === 'middle') return h;
  return h === 'center' ? v : `${v}-${h}`;
}

function slug(source) {
  if (!source) return '';
  let last = source;
  if (/^https?:/i.test(source)) {
    try { last = decodeURIComponent(new URL(source).pathname.split('/').filter(Boolean).at(-1) || source); } catch { /* keep the raw source */ }
  }
  const s = last.replace(/\.[^./\\]*$/, '').toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean).join('-');
  return s ? '-' + [...s].slice(0, 40).join('') : '';
}

const edits = it => [it.flipped && 'flipped horizontally', it.grayscale && 'grayscale'].filter(Boolean).join(', ') || 'none';
const px = v => String(Math.round(v));

/** Unique images, numbered in the order they first appear when reading the board. `blobs` maps id -> blob. */
function catalog(items, order, blobs) {
  const ids = [...new Set(order.map(i => items[i].blob))];
  const imageID = new Map(ids.map((id, n) => [id, n + 1]));
  const images = ids.map((id, n) => {
    const b = blobs.get(id);
    const im = { id: n + 1, file: `images/${String(n + 1).padStart(3, '0')}${slug(b.source)}.${b.ext}` };
    if (b.source) im.source = b.source;
    if (b.width && b.height) { im.pixelWidth = b.width; im.pixelHeight = b.height; }
    return im;
  });
  return { ids, imageID, images };
}

/** Everything the README, PDF and board.json say about each item, in reading order. */
function describe(items, blobs) {
  const l = layout(items), c = catalog(items, l.order, blobs);
  const rows = l.order.map(i => {
    const it = items[i], img = c.images[c.imageID.get(it.blob) - 1];
    return {
      index: i, label: l.label[i], region: region(it, l.bounds), x: px(it.left - l.bounds.left), y: px(it.top - l.bounds.top),
      w: px(it.width), h: px(it.height), layer: i + 1, edits: edits(it), image: img,
      original: img.pixelWidth ? `${img.pixelWidth} × ${img.pixelHeight}` : '?', source: img.source || 'unknown',
      same: items.map((o, k) => (k !== i && o.blob === it.blob ? l.label[k] : 0)).filter(Boolean).sort((a, b) => a - b),
    };
  });
  return { ...l, ...c, rows };
}

function readme(name, items, d) {
  const now = new Date(), p = n => String(n).padStart(2, '0');
  const saved = `${now.getFullYear()}-${p(now.getMonth() + 1)}-${p(now.getDate())} ${p(now.getHours())}:${p(now.getMinutes())}`;
  let s = `# RefBoard board: ${name}

This folder is a **RefBoard reference board**: a mood/reference board of images arranged freely on a canvas, the way an artist or designer collects visual references. It is written to be read by people and AI assistants.

**How to read it**
1. Look at \`overview.jpg\` first. It shows the whole board as laid out; each image has a numbered pink label.
2. The table below lists every image by that number, in reading order (top to bottom, left to right).
3. Full-resolution originals are in \`images/\`. They are unmodified; "flipped" and "grayscale" are only how the image is shown on the board.
4. \`board.json\` is the exact app state, for tools. Edit it only if you keep its structure.

- Images on board: ${items.length} (${d.images.length} unique files)
- Board size: ${px(d.bounds.width)} × ${px(d.bounds.height)} px
- Saved: ${saved}
`;
  if (!items.length) return s + '\nThe board is empty.\n';
  s += `
## Images

Position is the image's top-left corner measured from the board's top-left, in board pixels. Size is how large it is displayed on the board, so larger images were given more space by the user. Layer 1 is the bottom; higher layers sit on top where images overlap.

| # | Region | Position (x, y) | Size on board | Layer | Edits | File | Original px | Source |
|---|---|---|---|---|---|---|---|---|
`;
  for (const r of d.rows) {
    s += `| ${r.label} | ${r.region} | ${r.x}, ${r.y} | ${r.w} × ${r.h} | ${r.layer} | ${r.edits} | \`${r.image.file}\` | ${r.original} | ${r.source.replaceAll('|', '%7C')} |\n`;
  }
  const groups = [...new Set(d.rows.filter(r => r.same.length).map(r => [r.label, ...r.same].sort((a, b) => a - b).map(n => '#' + n).join(' = ')))];
  if (groups.length) s += `\nThe same file is placed more than once: ${groups.join('; ')}.\n`;
  return s;
}

// Windows briefly locks folders that Explorer, antivirus or the indexer are looking at.
async function rename(from, to) {
  for (let i = 0; ; i++) {
    try { return await fs.rename(from, to); } catch (e) {
      if (i >= 12 || !['EPERM', 'EACCES', 'EBUSY'].includes(e.code)) throw e;
      await new Promise(r => setTimeout(r, 40 * (i + 1)));
    }
  }
}

const exists = p => fs.stat(p).then(() => true, () => false);

/** Writes the package next to its destination, swapping it into place only once complete. */
async function writeBoard(dir, { items, camera, overview }, blobs) {
  if (await exists(dir) && (await fs.readdir(dir)).length && !await exists(path.join(dir, 'board.json'))) {
    throw new Error(`"${path.basename(dir)}" already exists and isn't a RefBoard board, so it was left alone.`);
  }
  const d = describe(items, blobs);
  const tmp = path.join(path.dirname(dir), `.${path.basename(dir)}.${crypto.randomUUID()}.tmp`);
  const saved = [];
  try {
    await fs.mkdir(path.join(tmp, 'images'), { recursive: true });
    for (const [n, id] of d.ids.entries()) {
      const b = blobs.get(id), rel = d.images[n].file, dst = path.join(tmp, rel);
      // Autosave: link the file from the previous save of this board instead of rewriting its bytes.
      const linked = b.saved?.dir === dir && await fs.link(path.join(dir, b.saved.rel), dst).then(() => true, () => false);
      if (!linked) await fs.writeFile(dst, b.data);
      saved.push([b, rel]);
    }
    const json = {
      about: ABOUT, camera, format: 'refboard-board', images: d.images,
      items: items.map((it, i) => ({
        flipped: it.flipped, grayscale: it.grayscale, height: it.height, image: d.imageID.get(it.blob),
        label: d.label[i], left: it.left, top: it.top, width: it.width,
      })),
      version: 2,
    };
    await fs.writeFile(path.join(tmp, 'board.json'), JSON.stringify(json, null, 2));
    if (overview) await fs.writeFile(path.join(tmp, 'overview.jpg'), overview);
    await fs.writeFile(path.join(tmp, 'README.md'), readme(path.basename(dir).replace(/\.refb$/i, ''), items, d));
    if (await exists(dir)) {
      const old = tmp + '.old';
      await rename(dir, old);
      try { await rename(tmp, dir); } catch (e) { await rename(old, dir); throw e; }
      await fs.rm(old, { recursive: true, force: true, maxRetries: 5 }).catch(() => {});
    } else {
      await rename(tmp, dir);
    }
  } catch (e) {
    await fs.rm(tmp, { recursive: true, force: true }).catch(() => {});
    throw e;
  }
  for (const [b, rel] of saved) b.saved = { dir, rel };
}

/** Reads a package. Returned images carry their bytes; items refer to them by image id. */
async function readBoard(dir) {
  let j;
  try { j = JSON.parse(await fs.readFile(path.join(dir, 'board.json'), 'utf8')); } catch { /* reported below */ }
  if (j?.format !== 'refboard-board' || !Array.isArray(j.images) || !Array.isArray(j.items)) throw new Error("This isn't a RefBoard board.");
  if (j.version !== 2) throw new Error('This board was made by a different version of RefBoard.');
  const root = await fs.realpath(dir);
  const images = await Promise.all(j.images.map(async im => {
    // Boards get shared, so never follow a path that leads outside the board's own folder.
    const file = await fs.realpath(path.join(root, String(im.file))).catch(() => null);
    if (!file || !file.startsWith(root + path.sep)) throw new Error(`This board is damaged: ${im.file} is missing.`);
    return { id: im.id, rel: im.file, data: await fs.readFile(file), source: im.source, ext: path.extname(file).slice(1) || 'img', width: im.pixelWidth, height: im.pixelHeight };
  }));
  const ids = new Set(images.map(i => i.id));
  for (const it of j.items) {
    if (!ids.has(it.image) || ![it.left, it.top, it.width, it.height].every(Number.isFinite)) throw new Error('This board is damaged.');
  }
  const c = j.camera || {};
  return { images, items: j.items, camera: { zoom: c.zoom > 0 ? c.zoom : 1, panX: c.panX || 0, panY: c.panY || 0 } };
}

module.exports = { layout, region, slug, describe, readme, writeBoard, readBoard };
