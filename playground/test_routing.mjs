import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';

const { chromium } = await import(process.env.PLAYWRIGHT_MODULE ?? 'playwright-core');
const server = createServer(async (req, res) => {
  const path = req.url.split('?')[0].replace(/\/$/, '/index.html');
  if (!/^\/roc-graph-layout\/playground\/(index\.html|assets\/[\w-]+\/[\w-]+\.(mjs|wasm))$/.test(path)) {
    res.writeHead(404);
    res.end();
    return;
  }
  try {
    const data = await readFile(
      new URL('./site/' + path.slice('/roc-graph-layout/'.length), import.meta.url),
    );
    const type = path.endsWith('.wasm')
      ? 'application/wasm'
      : path.endsWith('.mjs')
        ? 'text/javascript'
        : 'text/html';
    res.writeHead(200, { 'content-type': type });
    res.end(data);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM });
try {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const file = new URL('./dist/index.html', import.meta.url).href;
  const site = 'http://127.0.0.1:' + server.address().port + '/roc-graph-layout/playground/';
  let reference;
  for (const base of [file, site]) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    const errors = [];
    page.on('pageerror', (e) => errors.push(e.message));
    page.on('requestfailed', (r) => errors.push(r.url().slice(0, 120)));
    page.setDefaultTimeout(15000);
    const grid = base + '#routing/v1/1';
    const finished = (n) =>
      page.waitForFunction(
        (count) => document.querySelectorAll('.tile[data-ready]').length === count,
        n,
        { timeout: 60000 },
      );
    const drawing = () => page.locator('#output').textContent();
    await page.goto(grid);
    await finished(256);
    assert.equal(await page.locator('.mini svg').count(), 256);
    assert.equal(
      await page
        .locator('#tiles')
        .evaluate((el) => getComputedStyle(el).gridTemplateColumns.split(' ').length),
      4,
    );
    await page.click('#append');
    await finished(512);
    assert.equal(await page.locator('.mini svg').count(), 512);
    const batch = await page.locator('.tile').evaluateAll((tiles) =>
      tiles.map((tile) => ({
        seed: tile.querySelector('.preview').hash,
        crossings: Number(tile.dataset.crossings),
        shared: Number(tile.dataset.shared),
        bends: Number(tile.dataset.bends),
      })),
    );
    for (const [i, card] of batch.entries()) assert.equal(card.seed, '#case/v1/' + (i + 1));
    // Allow improvements without updating a screenshot or blessing new totals.
    for (const [key, limit] of Object.entries({ crossings: 72, shared: 21, bends: 6867 })) {
      const total = batch.reduce((sum, card) => sum + card[key], 0);
      console.log('Routing v1 seeds 1–512', key, total);
      assert.ok(total <= limit, key + ' exceeded ' + limit + ' across seeds 1–512');
    }
    // The same totals can spread across more drawings. Check what a reviewer sees.
    const matches = {};
    const limits = { cross: 42, shared: 19, tight: 225, risk: 246 };
    for (const [filter, limit] of Object.entries(limits)) {
      await page.selectOption('#filter', filter);
      matches[filter] = await page
        .locator('.tile:visible .preview')
        .evaluateAll((links) => links.map((link) => link.hash));
      console.log('Routing v1 drawings 1–512', filter, matches[filter].length);
      assert.ok(matches[filter].length <= limit, filter + ' flagged more than ' + limit + ' drawings');
    }
    for (const [filter, key] of [
      ['cross', 'crossings'],
      ['shared', 'shared'],
    ]) {
      assert.deepEqual(matches[filter], batch.filter((card) => card[key] > 0).map((card) => card.seed));
    }
    assert.deepEqual(
      new Set(matches.risk),
      new Set([...matches.cross, ...matches.shared, ...matches.tight]),
    );
    await page.selectOption('#filter', 'all');
    // A fixed group crossing can remain even after the three final
    // approaches separate. Guard each drawing independently.
    for (const [seed, crossings, bends, shared] of [
      [39, 0, 20, 0],
      [51, 0, 22, 0],
      [146, 1, 18, 1],
      [203, 1, 18, 1],
      [402, 1, 18, 1],
    ]) {
      const card = batch[seed - 1];
      assert.ok(card.crossings <= crossings, 'seed ' + seed + ' gained crossings');
      assert.ok(card.bends <= bends, 'seed ' + seed + ' gained bends');
      assert.ok(card.shared <= shared, 'seed ' + seed + ' gained shared tracks');
    }
    // Crossing counts alone miss T-junctions and collinear overlaps.
    // Check every pair of segments in the reported graphs, fans and a feedback loop.
    for (const [seed, budget] of [
      [3, 20],
      [7, 19],
      [9, 20],
      [20, 12],
      [22, 12],
      [23, 12],
      [144, 12],
      [163, 16],
      [185, 12],
      [206, 12],
      [223, 12],
    ]) {
      await page.goto(base + '#case/v1/' + seed);
      await page.waitForFunction(
        (n) =>
          document.querySelector('#title').textContent === 'Seed ' + n &&
          document.querySelector('#graph'),
        seed,
      );
      const { routes } = JSON.parse(await drawing());
      const stats = await page.locator('#stats b').allTextContents();
      assert.equal(stats[0], '0');
      assert.ok(+stats[1] <= budget);
      assert.equal(stats[2], '0');
      const markers = await page.locator('#graph path[marker-end]').evaluateAll((paths) =>
        paths.map((path) => {
          const marker = document.getElementById(path.getAttribute('marker-end').slice(5, -1));
          return { depth: marker.markerWidth.baseVal.value, span: marker.markerHeight.baseVal.value };
        }),
      );
      assert.equal(markers.length, routes.length);
      const segments = [];
      const tips = [];
      for (const [edge, route] of routes.entries()) {
        const points = route.Polyline || route.Line;
        const tip = points.at(-1),
          prev = points.at(-2);
        assert.ok(markers[edge].depth < Math.hypot(tip.x - prev.x, tip.y - prev.y));
        for (const other of tips)
          assert.ok(
            Math.hypot(other.x - tip.x, other.y - tip.y) > (other.span + markers[edge].span) / 2,
          );
        tips.push({ ...tip, span: markers[edge].span });
        for (let j = 1; j < points.length; j++) {
          const a = points[j - 1],
            b = points[j];
          assert.notEqual(a.x === b.x, a.y === b.y);
          const box = {
            edge,
            x1: Math.min(a.x, b.x),
            x2: Math.max(a.x, b.x),
            y1: Math.min(a.y, b.y),
            y2: Math.max(a.y, b.y),
          };
          for (const s of segments)
            if (s.edge !== edge)
              assert.ok(
                s.x2 < box.x1 || s.x1 > box.x2 || s.y2 < box.y1 || s.y1 > box.y2,
                'seed ' + seed + ' routes ' + s.edge + ' and ' + edge + ' touch',
              );
          segments.push(box);
        }
      }
    }
    // Moving a fan can introduce crossings with an unrelated edge.
    for (const [seed, limit] of [[2285, 4], [2816, 5]]) {
      await page.goto(base + '#case/v1/' + seed);
      await page.waitForFunction(
        (n) =>
          document.querySelector('#title').textContent === 'Seed ' + n &&
          document.querySelector('#graph'),
        seed,
      );
      const count = await page.locator('#stats b').first().textContent();
      assert.ok(Number(count) <= limit, 'seed ' + seed + ' gained crossings');
    }
    await page.goto(grid);
    const target = page.locator('.tile').nth(121);
    await target.locator('button').click();
    await page.click('#filter');
    await page.selectOption('#filter', 'flag');
    assert.equal(await page.locator('.tile:visible').count(), 1);
    await target.locator('.preview').click();
    await page.waitForSelector('#graph');
    assert.equal(page.url(), base + '#case/v1/122');
    const expected = await drawing();
    if (reference) assert.equal(expected, reference);
    reference = expected;
    await page.setViewportSize({ width: 390, height: 844 });
    await page.reload();
    await page.waitForSelector('#graph');
    assert.equal(await drawing(), expected);
    assert.equal(await page.getAttribute('#pinCase', 'aria-pressed'), 'true');
    await page.click('#returnLab');
    await page.waitForSelector('.mini svg');
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    // Leave the grid mid-batch, then resume. Stale replies must never
    // replace the detail view or leave a hole in the gallery.
    await page.goto(base + '#case/v1/122');
    await page.waitForSelector('#graph');
    assert.equal(await drawing(), expected);
    await page.click('#returnLab');
    await finished(256);
    await page.fill('#firstSeed', '4294967295');
    await page.press('#firstSeed', 'Enter');
    await page.waitForSelector('a[href="#case/v1/4294967295"]');
    await finished(256);
    assert.equal(await page.locator('.mini svg').count(), 256);
    assert.equal(await page.locator('.tileHead a').nth(1).innerText(), 'Seed 0');
    await page.setViewportSize({ width: 1440, height: 900 });
    const keys = await page
      .locator('#examples a,#gallery a')
      .evaluateAll((nodes) => nodes.map((n) => n.dataset.key));
    assert.equal(keys.length, 16);
    for (const key of keys) {
      await page.click('a[data-key="' + key + '"]');
      await page.waitForFunction(
        (k) =>
          document.querySelector('nav [aria-current]')?.dataset.key === k &&
          (document.querySelector('#canvas img')?.naturalWidth || document.querySelector('#graph')),
        key,
      );
      assert.equal(await page.innerText('#error'), '');
    }
    await page.goto(base + '#Org/Compound');
    await page.waitForFunction(
      () =>
        document.querySelector('#kind').textContent === 'Nested groups' &&
        document.querySelector('#graph'),
    );
    const path = JSON.parse(await drawing()).routes[0].Polyline;
    assert.equal(path.at(-3).x, path.at(-2).x);
    assert.equal(path.at(-2).x, path.at(-1).x);
    assert.deepEqual(errors, []);
    console.log(base, 'passed');
    await page.close();
  }
} finally {
  await browser.close();
  server.close();
}
