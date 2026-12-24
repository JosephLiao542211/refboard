const test = require('node:test');
const assert = require('node:assert/strict');
const web = require('../lib/web');

const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');

test('finds page images', () => {
  assert.deepEqual(web.metaImages('<meta property="og:image" content="/a.png?x=1&amp;y=2">', 'https://e.com/p'), ['https://e.com/a.png?x=1&y=2']);
  assert.deepEqual(web.imgSources('<img src="s.jpg" srcset="m.jpg 400w, l.jpg 1600w">', 'https://e.com/'), ['https://e.com/l.jpg', 'https://e.com/s.jpg']);
});

test('asks known sites for the original size', () => {
  assert.deepEqual(web.upgrades('https://i.pinimg.com/236x/aa/b.jpg'), ['https://i.pinimg.com/originals/aa/b.jpg']);
  assert.deepEqual(web.upgrades('https://pbs.twimg.com/media/A?format=jpg&name=small'), ['https://pbs.twimg.com/media/A?format=jpg&name=orig']);
  assert.deepEqual(web.upgrades('https://notpinimg.com/236x/a.jpg'), []);
});

test('follows a page to its image and gives up cleanly', async () => {
  const fetch = async u => u.endsWith('/page')
    ? new Response('<html><meta property="og:image" content="/a.png">', { headers: { 'content-type': 'text/html' } })
    : u.endsWith('/a.png') ? new Response(png) : new Response('', { status: 404 });
  assert.deepEqual(await web.resolveImage('https://e.com/page', fetch), png);
  assert.equal(await web.resolveImage('https://e.com/nope', fetch), null);
  assert.deepEqual(await web.resolveImage('data:image/png;base64,' + png.toString('base64'), fetch), png);
  assert.equal(web.sniff(Buffer.from('<html><svg></svg></html>')), null);
});
