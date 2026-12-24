// Turns whatever a browser puts on the clipboard or a drag into image bytes. Port of the Mac app's web fetching.
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';

/** File extension for image bytes Chromium can show, or null. */
function sniff(b) {
  const a = (s, e) => b.toString('latin1', s, e);
  if (b.length < 12) return null;
  if (a(0, 8) === '\x89PNG\r\n\x1a\n') return 'png';
  if (a(0, 3) === '\xff\xd8\xff') return 'jpg';
  if (/^GIF8[79]a/.test(a(0, 6))) return 'gif';
  if (a(0, 4) === 'RIFF' && a(8, 12) === 'WEBP') return 'webp';
  if (a(4, 8) === 'ftyp' && /avi[fs]/.test(a(8, 32))) return 'avif';
  if (a(0, 2) === 'BM') return 'bmp';
  const head = b.toString('utf8', 0, 4096).toLowerCase();
  return head.includes('<svg') && !head.includes('<html') ? 'svg' : null;
}

const unescape = s => s.replaceAll('\\u002F', '/').replaceAll('\\/', '/').replaceAll('&quot;', '')
  .replace(/&#(x?)([0-9a-f]+);/gi, (m, x, n) => { try { return String.fromCodePoint(parseInt(n, x ? 16 : 10)); } catch { return m; } })
  .replaceAll('&amp;', '&');
const abs = (s, base) => { try { return new URL(unescape(s), base || undefined).href; } catch { return null; } };

/** The page's main image: og:image / twitter:image / image_src. */
function metaImages(html, base) {
  const out = [];
  for (const key of ['og:image:secure_url', 'og:image:url', 'og:image', 'twitter:image:src', 'twitter:image']) {
    for (const pat of [`<meta[^>]*?(?:property|name|itemprop)=["']${key}["'][^>]*?content=["']([^"']+)["']`,
      `<meta[^>]*?content=["']([^"']+)["'][^>]*?(?:property|name|itemprop)=["']${key}["']`]) {
      const m = html.match(new RegExp(pat, 'is'));
      if (m) out.push(abs(m[1], base));
    }
  }
  const m = html.match(/<link[^>]*?rel=["']image_src["'][^>]*?href=["']([^"']+)["']/is);
  if (m) out.push(abs(m[1], base));
  return out.filter(Boolean);
}

/** <img> sources, picking the largest srcset candidate first. */
function imgSources(html, base) {
  const out = [];
  for (const [tag] of [...html.matchAll(/<img\b[^>]*>/gi)].slice(0, 40)) {
    for (const attr of ['srcset', 'data-srcset']) {
      const set = tag.match(new RegExp(`\\s${attr}=["']([^"']+)["']`, 'i'))?.[1];
      const best = set?.split(/,\s+/).map(p => p.trim().split(/\s+/)).map(([u, w]) => [u, parseFloat(w) || 1]).sort((a, b) => b[1] - a[1])[0];
      if (best?.[0]) out.push(abs(best[0], base));
    }
    for (const attr of ['data-src', 'data-original', 'src']) {
      const v = tag.match(new RegExp(`\\s${attr}=["']([^"']+)["']`, 'i'))?.[1];
      if (v) out.push(abs(v, base));
    }
  }
  return out.filter(Boolean);
}

/** Higher-resolution versions of known CDN images. */
function upgrades(s) {
  let u;
  try { u = new URL(s); } catch { return []; }
  if (/(^|\.)pinimg\.com$/.test(u.hostname)) {
    const o = s.replace(/\/[0-9]+x[0-9]*\//, '/originals/');
    return o === s ? [] : [o];
  }
  if (u.hostname === 'pbs.twimg.com' && u.searchParams.get('name') !== 'orig') {
    u.searchParams.set('name', 'orig');
    return [u.href];
  }
  return [];
}

/** Redirect wrappers (Google Images, Bing, Facebook, etc.) carry the real URL in a query parameter. */
function unwrap(s) {
  let q;
  try { q = new URL(s).searchParams; } catch { return []; }
  return ['imgurl', 'mediaurl', 'image_url', 'img_url', 'imgrefurl', 'u', 'url'].map(k => q.get(k)).filter(v => /^https?:\/\//i.test(v || ''));
}

async function get(u, fetch) {
  if (/^data:/i.test(u)) {
    const m = u.match(/^data:[^,]*?(;base64)?,(.*)$/is);
    if (!m) return null;
    return { data: m[1] ? Buffer.from(m[2], 'base64') : Buffer.from(decodeURIComponent(m[2])), type: '' };
  }
  const r = await fetch(u, {
    headers: { 'User-Agent': UA, Referer: new URL('/', u).href, Accept: 'image/avif,image/webp,image/apng,image/*,text/html;q=0.9,*/*;q=0.8' },
    signal: AbortSignal.timeout(20000),
  });
  return r.ok ? { data: Buffer.from(await r.arrayBuffer()), type: r.headers.get('content-type') || '' } : null;
}

/** Resolves any URL (image, page, wrapper) to image bytes, or null. */
async function resolveImage(u, fetch = globalThis.fetch, depth = 0) {
  const candidates = /^data:/i.test(u) ? [u] : [...unwrap(u), ...upgrades(u), u];
  for (const c of candidates) {
    const r = await get(c, fetch).catch(() => null);
    if (!r) continue;
    if (sniff(r.data)) return r.data;
    const html = r.data.toString('utf8', 0, 4_000_000);
    if (depth < 1 && (/html/i.test(r.type) || /<!doctype html|<html|<head/i.test(html.slice(0, 1024)))) {
      for (const f of [...metaImages(html, c), ...imgSources(html, c).slice(0, 3)]) {
        const d = await resolveImage(f, fetch, depth + 1);
        if (d) return d;
      }
    }
  }
  return null;
}

module.exports = { sniff, metaImages, imgSources, upgrades, unwrap, resolveImage };
