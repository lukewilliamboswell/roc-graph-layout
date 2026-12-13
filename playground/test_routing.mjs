import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { createServer } from 'node:http';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

// Subtracting SVG coordinates can turn an exact six-unit gap into 5.999999999999993.
const tolerance = 1e-6;

// A small, independent check of the rendered polylines. Exhaustive segment
// pairs belong in this test only. A corner shared by two bends can produce
// four segment contacts but represents one ambiguous junction.
function inspectRoutes(seed, paths, minGap = 0) {
  assert.ok(paths.length, seed + ' has no edges');
  const segments = [];
  const parallel = [];
  const junctions = new Map();
  const crossingPairs = new Map();
  let crossings = 0;
  let bends = 0;
  let short = 0;
  for (const [edge, points] of paths.entries()) {
    const name = seed + ' edge ' + edge;
    assert.ok(points.length >= 2, name + ' has no segments');
    for (const { x, y } of points)
      assert.ok(Number.isFinite(x) && Number.isFinite(y), name + ' has a nonfinite point');
    for (let i = 1; i < points.length; i++) {
      const a = points[i - 1], b = points[i];
      assert.notEqual(a.x === b.x, a.y === b.y, name + ' has a zero or diagonal segment');
      const box = {
        edge,
        x1: Math.min(a.x, b.x),
        x2: Math.max(a.x, b.x),
        y1: Math.min(a.y, b.y),
        y2: Math.max(a.y, b.y),
      };
      if (i > 1 && (points[i - 2].x === a.x) !== (a.x === b.x)) {
        bends++;
        if (i === points.length - 1 && Math.hypot(b.x - a.x, b.y - a.y) <= 12) short++;
      }
      for (const s of segments) {
        if (s.edge === edge) continue;
        const x = Math.max(s.x1, box.x1), y = Math.max(s.y1, box.y1);
        const dx = Math.min(s.x2, box.x2) - x, dy = Math.min(s.y2, box.y2) - y;
        const pair = seed + ' edges ' + s.edge + ' and ' + edge;
        if (dx < 0 || dy < 0) {
          // Positive overlap on one axis and separation on the other
          // identify parallel segments. Ignore brief passes at corners.
          const overlap = Math.max(dx, dy), gap = -Math.min(dx, dy);
          if (overlap > 0) assert.ok(gap >= minGap - tolerance, pair + ' too close');
          if (overlap >= 2 - tolerance) parallel.push({ pair, gap, overlap });
          continue;
        }
        assert.ok(dx === 0 && dy === 0, pair + ' share a track');
        const [h, v] = s.y1 === s.y2 ? [s, box] : [box, s];
        if (h.x1 < x && x < h.x2 && v.y1 < y && y < v.y2) {
          crossings++;
          // Parallel edges can share both endpoints. The earlier edge
          // index always comes first, even when a path doubles back.
          if (!crossingPairs.has(pair)) crossingPairs.set(pair, []);
          crossingPairs.get(pair).push({ x, y });
        } else {
          junctions.set([s.edge, edge, x, y].join('/'), { seed, first: s.edge, second: edge, x, y });
        }
      }
      segments.push(box);
    }
  }
  const repeated = [...crossingPairs].filter(([, points]) => points.length > 1);
  return { crossings, bends, short, parallel, repeated, junctions: [...junctions.values()] };
}

// Measure every orthogonal leg against the input boxes. Counting
// crossings alone would accept a turn inside a node's clearance.
function checkClearance(label, scene, input, gap) {
  for (const [edge, route] of scene.routes.entries()) {
    const path = route.Polyline || route.Line;
    const { from, to } = input.edges[edge];
    for (const [node, { x, y }] of scene.positions.entries()) {
      if (node === from || node === to) continue;
      const { width, height } = input.nodes[node];
      for (let i = 1; i < path.length; i++) {
        const a = path[i - 1], b = path[i];
        const dx = Math.max(Math.min(a.x, b.x) - x, x - Math.max(a.x, b.x)) - width / 2;
        const dy = Math.max(Math.min(a.y, b.y) - y, y - Math.max(a.y, b.y)) - height / 2;
        assert.ok(
          Math.max(dx, dy) >= gap - tolerance,
          label + ' edge ' + edge + ' entered the clearance around ' + input.labels[node],
        );
      }
    }
  }
}

function checkRepeated({ repeated }, limit) {
  if (repeated.length > limit || repeated.some(([, points]) => points.length > 2))
    assert.fail('Repeated crossings exceed the limit of ' + limit + ' double crossings. ' + JSON.stringify(repeated));
}

// Count pairs of segments, including multiple runs between the same
// edges. The six-unit limit includes pairs below three units.
function checkParallel(label, parallel, underThree, underSix) {
  const counts = {};
  for (const [gap, limit] of [[3, underThree], [6, underSix]]) {
    const close = parallel.filter((p) => p.gap < gap - tolerance);
    counts[gap] = close.length;
    if (close.length > limit) {
      const examples = close.sort((a, b) => a.gap - b.gap).slice(0, 10);
      assert.fail(
        label + ' has ' + close.length + ' parallel pairs under ' + gap +
          ' units, limit ' + limit + '. Closest pairs ' + JSON.stringify(examples),
      );
    }
  }
  return counts;
}

const { chromium } = process.env.PLAYWRIGHT_MODULE
  ? await import(process.env.PLAYWRIGHT_MODULE)
  : createRequire(new URL('../examples/node_editor/package.json', import.meta.url))('playwright-core');
const siteRoot = process.env.PLAYGROUND_SITE_ROOT ?? fileURLToPath(new URL('./site/', import.meta.url));
const versions = await readdir(join(siteRoot, 'playground', 'assets'));
assert.equal(versions.length, 1, 'Expected one build of the hosted playground');
const server = createServer(async (req, res) => {
  const path = req.url.split('?')[0].replace(/\/$/, '/index.html');
  if (path !== '/roc-graph-layout/index.html' &&
      !/^\/roc-graph-layout\/_roc-docs\/fonts\/[\w-]+\.ttf$/.test(path) &&
      !/^\/roc-graph-layout\/playground\/(index\.html|assets\/[\w-]+\/[\w-]+\.(mjs|wasm))$/.test(path)) {
    res.writeHead(404);
    res.end();
    return;
  }
  try {
    const data = await readFile(join(siteRoot, path.slice('/roc-graph-layout/'.length)));
    const type = { wasm: 'application/wasm', mjs: 'text/javascript', ttf: 'font/ttf', html: 'text/html' }[
      path.split('.').at(-1)
    ];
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
    // A worker crash stops the queue without causing a page error.
    const fault = new Promise((resolve) => {
      page.on('console', (message) => {
        if (message.text().startsWith('roc engine fault')) {
          errors.push(message.text());
          resolve(message.text());
        }
      });
    });
    page.setDefaultTimeout(15000);
    const grid = base + '#routing/v1/1';
    const finished = async (n) => {
      const ready = page.waitForFunction(
        (count) => document.querySelectorAll('.tile[data-ready]').length === count,
        n,
        { timeout: 60000 },
      );
      const result = await Promise.race([ready, fault]);
      if (typeof result === 'string') {
        const seed = await page.locator('.tile:not([data-ready]) .preview').first().getAttribute('href');
        assert.fail(seed + ' ' + result);
      }
    };
    const drawing = () => page.locator('#output').textContent();
    if (base === site && process.env.PLAYGROUND_SITE_ROOT) {
      const guide = new URL('../', site).href;
      await page.goto(guide);
      await page.getByRole('link', { name: 'Open the playground', exact: true }).click();
      await page.waitForSelector('#graph');
      assert.equal(page.url(), site + 'index.html');
      await page.goto(guide);
      await page.getByRole('link', { name: 'Review routing', exact: true }).click();
      await page.waitForURL(site + 'index.html#routing/v1/1');
    } else {
      await page.goto(grid);
    }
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
        family: tile.querySelector('.caption span').textContent,
        crossings: Number(tile.dataset.crossings),
        shared: Number(tile.dataset.shared),
        bends: Number(tile.dataset.bends),
        paths: [...tile.querySelectorAll('svg path[marker-end]')].map((path) =>
          path.getAttribute('d').split(/[ML]/).slice(1).map((point) => {
            const [x, y] = point.split(',').map(Number);
            return { x, y };
          }),
        ),
      })),
    );
    for (const [i, card] of batch.entries()) assert.equal(card.seed, '#case/v1/' + (i + 1));
    const junctions = [];
    const parallel = [];
    // Keep improvements elsewhere in the batch from masking regressions
    // in the reported drawings. None of them needs a gap below three.
    const reportedUnderSix = new Map([
      [3, 3], [7, 0], [9, 0], [20, 10], [23, 0], [29, 1], [53, 0],
      [61, 3], [65, 1], [75, 0], [79, 4], [83, 3], [107, 0],
    ]);
    // Improvements on one drawing cannot pay for a new double crossing
    // elsewhere. Seed 471 has three different edges between A and B.
    const doubleCrossings = new Map([[471, 2]]);
    let short = 0;
    let repeated = 0;
    for (const [i, card] of batch.entries()) {
      const actual = inspectRoutes(card.seed, card.paths);
      checkRepeated(actual, doubleCrossings.get(i + 1) ?? 0);
      repeated += actual.repeated.length;
      assert.equal(actual.crossings, card.crossings, card.seed + ' crossing count');
      assert.equal(actual.bends, card.bends, card.seed + ' bend count');
      junctions.push(...actual.junctions);
      parallel.push(...actual.parallel);
      const limit = reportedUnderSix.get(i + 1);
      if (limit !== undefined) checkParallel(card.seed, actual.parallel, 0, limit);
      // On 261 edges 3 and 4 have room for a full six-unit gap.
      if (card.seed === '#case/v1/261') checkParallel(card.seed, actual.parallel, 1, 1);
      short += actual.short;
    }
    console.log('Routing v1 seeds 1–512 short approaches', short, 'junctions', junctions, 'repeated pairs', repeated);
    assert.ok(short <= 259, 'more short approaches across seeds 1–512');
    assert.deepEqual(junctions, []);
    const gaps = checkParallel('Routing v1 seeds 1–512', parallel, 44, 522);
    console.log('Routing v1 seeds 1–512 parallel pairs below each gap', gaps);
    // Allow improvements without updating a screenshot or blessing new totals.
    for (const [key, limit] of Object.entries({ crossings: 38, shared: 0, bends: 6721 })) {
      const total = batch.reduce((sum, card) => sum + card[key], 0);
      console.log('Routing v1 seeds 1–512', key, total);
      assert.ok(total <= limit, key + ' exceeded ' + limit + ' across seeds 1–512');
    }
    // The same totals can spread across more drawings. Check what a reviewer sees.
    const matches = {};
    const limits = { blocked: 0, cross: 22, shared: 0, tight: 115, risk: 127 };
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
    // The independent branches in these stage graphs fit side by side.
    const stages = batch.filter((card) => card.family === 'Stages');
    assert.ok(stages.length > 0);
    for (const card of stages) {
      assert.equal(card.crossings, 0, card.seed + ' crossed another branch');
      assert.equal(card.shared, 0, card.seed + ' shared a track');
    }
    // Crossing counts alone miss T-junctions and collinear overlaps.
    // Check every pair of segments in the reported graphs, fans and a feedback loop.
    const clearanceSeeds = [1984, 2460, 2474, 2938, 3649, 3882];
    const searchLimits = new Map([
      [83, 3], [107, 1], [375, 2], [1202, 0], [1302, 1], [2101, 0],
      [2862, 1], [3351, 1], [3688, 0], [3975, 1],
      ...clearanceSeeds.map((seed) => [seed, 0]),
    ]);
    for (const [seed, budget, maxCrossings = 0, minGap = 0] of [
      [3, 20],
      [7, 19],
      [9, 20],
      [20, 12],
      [22, 12],
      [23, 12],
      [29, 21, 0, 5],
      [53, 17, 0, 6],
      [61, 8, 0, 5],
      [65, 16, 0, 3],
      [75, 2],
      [79, 18, 0, 5],
      [83, 36, 4, 3],
      [107, 24, 1, 6],
      [39, 20],
      [51, 18],
      [144, 12],
      [146, 18],
      [203, 18],
      [402, 18],
      [163, 16],
      [185, 12],
      [206, 12],
      [223, 12],
      [257, 18, 2],
      [375, 20, 2],
      [416, 20, 1],
      [417, 16],
      [534, 12, 1],
      [1180, 23, 1],
      [1202, 18],
      [1302, 26, 2],
      [1984, 22],
      [2101, 21],
      [2460, 21],
      [2474, 14],
      [2938, 18],
      [3649, 22],
      [3882, 21],
      [2862, 28, 2],
      [3351, 33, 2],
      [3688, 20],
      [3975, 31, 2],
      [1494, 30, 3],
      [2373, 21, 1],
      [3570, 18, 1],
      [2137, 20],
      [4075, 26],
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
      assert.ok(+stats[0] <= maxCrossings, 'unexpected crossings on seed ' + seed);
      assert.ok(+stats[1] <= budget);
      assert.equal(stats[2], '0');
      const markers = await page.locator('#graph path[marker-end]').evaluateAll((paths) =>
        paths.map((path) => {
          const marker = document.getElementById(path.getAttribute('marker-end').slice(5, -1));
          return { depth: marker.markerWidth.baseVal.value, span: marker.markerHeight.baseVal.value };
        }),
      );
      assert.equal(markers.length, routes.length);
      const actual = inspectRoutes('#case/v1/' + seed, routes.map((r) => r.Polyline || r.Line), minGap);
      assert.deepEqual(actual.junctions, []);
      assert.equal(actual.crossings, +stats[0], 'crossing count on seed ' + seed);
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
      }
      if ([7, 22, 83, 534, 1180, 1302, 1494, 2373, 3570].includes(seed))
        assert.equal(actual.short, 0, 'seed ' + seed + ' has a short approach');
      if (searchLimits.has(seed)) {
        checkRepeated(actual, 0);
        const input = JSON.parse(await page.locator('#draft').inputValue());
        if (clearanceSeeds.includes(seed)) checkClearance(seed, JSON.parse(await drawing()), input, 8);
        await page.selectOption('#search', { label: 'Crossing search' });
        const proof = await Promise.race([
          page.waitForFunction(() => document.querySelector('#orderProof')?.textContent.startsWith('Minimum proved')),
          fault,
        ]);
        if (typeof proof === 'string') assert.fail('#case/v1/' + seed + ' Crossing search ' + proof);
        const searched = await page.locator('#stats b').allTextContents();
        const limit = searchLimits.get(seed);
        if (seed === 83 || seed === 107) assert.equal(+searched[0], limit);
        else assert.ok(+searched[0] <= limit, 'extra crossings with search on seed ' + seed);
        assert.equal(+searched[2], 0);
        const scene = JSON.parse(await drawing());
        if (clearanceSeeds.includes(seed)) checkClearance(seed, scene, input, 8);
        const ordered = scene.routes.map((r) => r.Polyline || r.Line);
        const checked = inspectRoutes('#case/v1/' + seed, ordered);
        checkRepeated(checked, 0);
        assert.deepEqual(checked.junctions, []);
        assert.equal(checked.crossings, +searched[0]);
        assert.equal(await page.locator('#sweeps').count(), 0);
        await page.selectOption('#search', { label: 'Sweeps' });
        await page.waitForFunction(
          (before) => document.querySelector('#sweeps') && document.querySelector('#stats b').textContent === before,
          stats[0],
        );
      }
    }
    // Three A–B turns share an opening with the A–C branch. The
    // crossing-free order needs ten more units of room beside C.
    await page.goto(base + '#case/v1/471');
    await page.waitForFunction(() =>
      document.querySelector('#title').textContent === 'Seed 471' && document.querySelector('#graph'),
    );
    const branch = JSON.parse(await page.locator('#draft').inputValue());
    for (const gap of [24, 32, 33, 34, 35, 36, 38]) {
      if (gap !== 24) {
        const prior = await drawing();
        await page.fill('#layer_gap', String(gap));
        await page.locator('#layer_gap').blur();
        await page.waitForFunction((old) => document.querySelector('#output').textContent !== old, prior);
      }
      const scene = JSON.parse(await drawing());
      const paths = scene.routes.map((r) => r.Polyline || r.Line);
      const actual = inspectRoutes('471 gap ' + gap, paths);
      assert.deepEqual(actual.junctions, []);
      assert.ok(actual.bends <= 12);
      if (gap >= 34) assert.equal(actual.crossings, 0, 'seed 471 at layer gap ' + gap);
      checkClearance('471 gap ' + gap, scene, branch, 8);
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
      const source = new URL(await page.locator('#source').getAttribute('href'));
      assert.ok(source.pathname.startsWith('/lukewilliamboswell/roc-graph-layout/tree/main/examples/'));
      if (key === 'Pipeline') {
        await page.click('#edit summary');
        const draft = page.locator('#draft');
        const original = await draft.inputValue();
        const before = await drawing();
        const graph = JSON.parse(original);
        graph.edges.push({ from: 0, to: graph.nodes.length });
        await draft.fill(JSON.stringify(graph));
        await page.click('#apply');
        assert.match(await page.innerText('#problem'), /valid node indices/);
        assert.equal(await drawing(), before);
        graph.edges.pop();
        graph.labels[0] = 'Edited';
        await draft.fill(JSON.stringify(graph));
        await page.click('#apply');
        await page.locator('#graph').getByText('Edited', { exact: true }).waitFor();
        assert.equal(await page.innerText('#problem'), '');
        await page.click('a[data-key="Org"]');
        await page.waitForSelector('a[data-key="Org"][aria-current]');
        await page.click('a[data-key="Pipeline"]');
        await page.locator('#graph').getByText('Edited', { exact: true }).waitFor();
        assert.equal(await draft.inputValue(), JSON.stringify(graph));
        // Each pair of destinations in K2,3 forces one crossing in this
        // strip. Sharing the middle track used to hide all three.
        await page.selectOption('#routing', 'Straight');
        await page.waitForFunction(() => document.querySelectorAll('#stats b').length === 2);
        await page.click('#edit summary');
        const labels = ['A', 'B', 'C', 'D', 'E'];
        await draft.fill(JSON.stringify({
          labels,
          nodes: labels.map(() => ({ width: 60, height: 28 })),
          edges: [0, 1].flatMap((from) => [2, 4, 3].map((to) => ({ from, to }))),
        }));
        await page.click('#apply');
        await page.locator('#graph').getByText('E', { exact: true }).waitFor();
        await page.selectOption('#routing', 'Centered');
        await page.waitForFunction(() => document.querySelectorAll('#stats b').length === 4);
        assert.deepEqual((await page.locator('#stats b').allTextContents()).slice(0, 3), ['3', '12', '0']);
        await page.click('#reset');
        await page.locator('#graph').getByText('fetch', { exact: true }).waitFor();
        assert.equal(await page.inputValue('#routing'), 'Orthogonal');
        assert.equal(await draft.inputValue(), original);
        assert.equal(await drawing(), before);
      }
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
