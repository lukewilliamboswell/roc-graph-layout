// A v1 seed fixes everything the layout engine receives, even on mobile.
// Add a new version before changing the random stream or its consumers.
function graphV1(seed) {
  let state = seed;
  function pick(n) {
    state = (state + 0x9e3779b9) >>> 0;
    let x = Math.imul(state ^ (state >>> 16), 0x21f0aaad);
    x = Math.imul(x ^ (x >>> 15), 0x735a2d97);
    return Math.floor((((x ^ (x >>> 15)) >>> 0) * n) / 4294967296);
  }
  const choose = (xs) => xs[pick(xs.length)];
  const family = pick(8);
  const edges = [],
    nodes = [],
    labels = [];
  const add = () => {
    nodes.push({ width: choose([36, 48, 54, 64, 80]), height: choose([24, 28, 34, 40]) });
    labels.push(String.fromCharCode(64 + nodes.length));
    return nodes.length - 1;
  };
  const link = (from, to) => edges.push({ from, to });
  const name = [
    'Branches',
    'Stages',
    'Fan-in',
    'Fan-out',
    'Bypasses',
    'Feedback',
    'Parallel edges',
    'Layered DAG',
  ][family];
  const mode = family < 2 ? 'Compound' : 'Layered';
  // Centered elbows constrain both end orders. A cycle or a
  // parallel edge can require incompatible orders at those ports.
  const centered = mode === 'Layered' && pick(2) === 1 && family < 5;
  const c = {
    ...config,
    seed,
    node_gap: choose([14, 20, 24, 32, 40, 56]),
    layer_gap: choose([24, 32, 48, 60, 72, 88]),
    direction: mode === 'Compound' ? 'Down' : choose(['Right', 'Down', 'Left', 'Up']),
    routing: centered ? 'Centered' : 'Orthogonal',
  };
  add();
  if (family === 0) {
    const count = 2 + pick(3);
    for (let i = 0; i < count; i++) link(0, add());
    const more = 2 + pick(6);
    for (let i = 0; i < more; i++) link(1 + pick(nodes.length - 1), add());
  } else if (family === 2 || family === 3) {
    const count = 3 + pick(5);
    for (let i = 0; i < count; i++) {
      const v = add();
      if (family === 2) link(v, 0);
      else link(0, v);
      if (pick(3) === 0) {
        if (family === 2) link(add(), v);
        else link(v, add());
      }
    }
  } else {
    let prior = [0];
    const depth = 2 + pick(3);
    for (let i = 0; i < depth; i++) {
      const count = i === depth - 1 ? 1 : 2 + pick(2);
      const layer = Array.from({ length: count }, add);
      for (let j = 0; j < Math.max(count, prior.length); j++)
        link(prior[j % prior.length], layer[j % count]);
      if (family === 7)
        for (const a of prior)
          for (const b of layer)
            if (pick(3) === 0 && !edges.some((e) => e.from === a && e.to === b)) link(a, b);
      prior = layer;
    }
    const last = nodes.length - 1;
    if (family === 4 || family === 1 || family === 7) link(0, last);
    if (family === 4) link(1, last);
    if (family === 5) link(last, pick(last - 1));
    if (family === 6) {
      const pair = choose(edges);
      link(pair.from, pair.to);
      if (pick(2)) link(pair.from, pair.to);
    }
  }
  return { seed, title: 'Seed ' + seed, name, mode, c, doc: { labels, graph: { nodes, edges } } };
}

const lab = { cards: [], start: null, next: 0, active: null, done: 0, scroll: 0, flags: new Set() };
const gridUrl = (n) => '#routing/v1/' + n;
const caseUrl = (n) => '#case/v1/' + n;
function flash(message) {
  $('toast').textContent = message;
  clearTimeout(lab.timer);
  lab.timer = setTimeout(() => ($('toast').textContent = ''), 2400);
}
async function copySeeds(seeds) {
  const text = 'Routing v1 · ' + seeds.map((n) => '#case/v1/' + n).join(' ');
  try {
    await navigator.clipboard.writeText(text);
    flash(seeds.length === 1 ? 'Seed copied' : seeds.length + ' seeds copied');
  } catch {
    window.prompt('Copy these replay codes', text);
  }
}
function flagButton(btn, n) {
  const on = lab.flags.has(n);
  btn.setAttribute('aria-pressed', on);
  btn.textContent = on ? '⚑ Flagged' : '⚐ Flag';
  btn.setAttribute('aria-label', (on ? 'Unflag' : 'Flag') + ' seed ' + n);
  btn.onclick = () => {
    if (lab.flags.has(n)) lab.flags.delete(n);
    else lab.flags.add(n);
    try {
      localStorage.setItem('routing.flags.v1', JSON.stringify([...lab.flags]));
    } catch {}
    if (btn === $('pinCase')) flagButton(btn, n);
    for (const item of lab.cards) if (item.seed === n) flagButton(item.flag, n);
    updateLab();
  };
}
function setupLab() {
  try {
    for (const n of JSON.parse(localStorage.getItem('routing.flags.v1') || '[]'))
      if (Number.isInteger(n) && n === n >>> 0) lab.flags.add(n);
  } catch {}
  $('seedForm').onsubmit = (e) => {
    e.preventDefault();
    const n = $('firstSeed').valueAsNumber;
    $('filter').value = 'all';
    if (lab.start === n) {
      updateLab();
      scrollTo(0, 0);
    } else location.hash = gridUrl(n);
  };
  $('filter').onchange = () => {
    if ($('filter').value === 'flag') {
      const present = new Set(lab.cards.map((c) => c.seed));
      addCards([...lab.flags].filter((n) => !present.has(n)));
    }
    updateLab();
    scrollTo(0, 0);
    pump();
  };
  $('density').onclick = () => {
    const large = $('tiles').classList.toggle('large');
    $('density').textContent = large ? 'Smaller graphs' : 'Larger graphs';
    $('density').setAttribute('aria-pressed', large);
  };
  $('copyFlags').onclick = () => copySeeds([...lab.flags]);
  $('shuffle').onclick = () => (location.hash = gridUrl(crypto.getRandomValues(new Uint32Array(1))[0]));
  $('nextBatch').onclick = () => (location.hash = gridUrl((lab.start + lab.size) >>> 0));
  $('append').onclick = () => {
    addBatch();
    pump();
  };
  history.scrollRestoration = 'manual';
}
function visitLab(dest, version, raw) {
  const grid = dest === 'routing',
    detail = dest === 'case';
  const valid = version === 'v1' && /^\d{1,10}$/.test(raw) && Number(raw) <= 4294967295;
  const n = valid ? Number(raw) : 1;
  if (key === 'routing') lab.scroll = scrollY;
  if (lab.active) {
    lab.next--;
    lab.active = null;
  }
  document.body.classList.toggle('browsing', grid);
  $('lab').hidden = !grid;
  $('caseBar').hidden = !detail;
  if (!grid) scrollTo(0, 0);
  if (!grid && !detail) return;
  if (!valid && version) flash('Unknown replay code. Showing seed 1.');
  if (detail) {
    $('returnLab').href = gridUrl(lab.start ?? n);
    $('prevCase').href = caseUrl((n - 1) >>> 0);
    $('nextCase').href = caseUrl((n + 1) >>> 0);
    $('copyCase').onclick = () => copySeeds([n]);
    $('copyLink').onclick = async () => {
      try {
        await navigator.clipboard.writeText(location.href);
        flash('Replay link copied');
      } catch {
        window.prompt('Copy this replay link', location.href);
      }
    };
    flagButton($('pinCase'), n);
    return graphV1(n);
  }
  key = 'routing';
  id++;
  document.body.classList.remove('gallery');
  document.title = 'Routing stress test · Roc playground';
  document.querySelectorAll('nav [aria-current]').forEach((a) => a.removeAttribute('aria-current'));
  $('labLink').setAttribute('aria-current', 'page');
  $('labLink').href = gridUrl(n);
  if (n !== lab.start) {
    Object.assign(lab, { cards: [], start: n, size: 0, next: 0, done: 0, scroll: 0 });
    $('tiles').replaceChildren();
    $('filter').value = 'all';
    $('firstSeed').value = n;
    addBatch();
  }
  updateLab();
  scrollTo(0, lab.scroll);
  pump();
  return 'grid';
}
function addBatch() {
  const existing = new Set(lab.cards.map((c) => c.seed));
  const seeds = Array.from({ length: 256 }, (_, i) => (lab.start + lab.size + i) >>> 0);
  lab.size += 256;
  addCards(seeds.filter((n) => !existing.has(n)));
}
function addCards(seeds) {
  const nodes = document.createDocumentFragment();
  for (const seed of seeds) {
    const entry = graphV1(seed);
    const tile = el('article', '', { className: 'tile' });
    const open = el('a', '', { href: caseUrl(seed), className: 'preview' });
    const box = el('div', '', { className: 'mini' });
    const flag = el('button', '');
    flagButton(flag, seed);
    const head = el('div', '', { className: 'tileHead' });
    head.append(el('a', entry.title, { href: open.href }), flag);
    const caption = el('div', '', { className: 'caption' });
    const metric = el('span', '');
    caption.append(el('span', entry.name), metric);
    open.setAttribute('aria-label', 'Inspect ' + entry.title + ', ' + entry.name);
    open.append(box, caption);
    tile.append(head, open);
    nodes.append(tile);
    lab.cards.push({ seed, entry, tile, box, flag, metric });
  }
  $('tiles').append(nodes);
  updateLab();
}
// The Roc subscription delivers only the latest request. Wait for its
// answer before sending the next one. Ignore replies after navigation.
function pump() {
  if (!emit || key !== 'routing' || lab.active || lab.next >= lab.cards.length) return;
  const card = lab.cards[lab.next++];
  const { mode, doc, c } = card.entry;
  lab.active = card;
  emit({ id: ++id, mode: mode + 'Mode', doc, config: c });
}
// V1 generates small orthogonal drawings. Test open interiors so a
// segment that only touches a boundary does not count as a collision.
function throughNode({ nodes, edges }, { positions, routes }) {
  return routes.some((route, edge) => {
    const { from, to } = edges[edge];
    const points = route.Polyline || route.Line || [];
    for (let i = 1; i < points.length; i++) {
      const a = points[i - 1],
        b = points[i];
      for (let j = 0; j < nodes.length; j++) {
        if (j === from || j === to) continue;
        const { x, y } = positions[j];
        const { width, height } = nodes[j];
        if (
          Math.max(a.x, b.x) > x - width / 2 &&
          Math.min(a.x, b.x) < x + width / 2 &&
          Math.max(a.y, b.y) > y - height / 2 &&
          Math.min(a.y, b.y) < y + height / 2
        )
          return true;
      }
    }
    return false;
  });
}
function receiveTile(reply, result) {
  const card = lab.active;
  if (!card || (reply && reply !== id)) return;
  lab.active = null;
  const { entry, box, metric } = card;
  if (result.Err) {
    box.textContent = result.Err.join(' ');
    metric.textContent = 'Layout error';
    card.risk = true;
  } else {
    const { drawing: d, crossings, bends } = result.Ok;
    paint(box, { d, edges: entry.doc.graph.edges }, entry.mode, entry.title, 's' + entry.seed + '-');
    const count = sharedTracks(d.routes);
    // A card can have several problems even when its caption shows only one.
    Object.assign(card.tile.dataset, { crossings, bends, shared: count });
    card.shared = count > 0;
    card.cross = Number(crossings) > 0;
    card.tight = d.routes.some(({ Polyline: p }) => {
      if (!p || p.length < 3) return false;
      const [a, b, c] = p.slice(-3);
      return (
        (b.x - a.x) * (c.y - b.y) !== (b.y - a.y) * (c.x - b.x) && Math.hypot(c.x - b.x, c.y - b.y) <= 12
      );
    });
    card.blocked = throughNode(entry.doc.graph, d);
    card.risk = card.blocked || card.cross || card.shared || card.tight;
    metric.title = [
      card.blocked ? 'Route through another node' : null,
      card.shared ? 'Shared tracks' : null,
      card.tight ? '12 units or less after the last bend' : null,
      card.cross ? crossings + ' crossings' : null,
    ]
      .filter(Boolean)
      .join(' · ');
    metric.textContent = card.shared
      ? 'Shared track'
      : card.tight
        ? 'Short approach'
        : card.cross
          ? crossings + ' crossing' + (Number(crossings) === 1 ? '' : 's')
          : entry.mode === 'Compound'
            ? 'Nested'
            : entry.c.routing === 'Centered'
              ? 'Centered'
              : 'Orthogonal';
    if (card.blocked) metric.textContent = 'Through node';
  }
  card.tile.classList.toggle('risk', card.risk);
  card.tile.dataset.ready = 'true';
  lab.done++;
  if (lab.done % 4 === 0 || lab.done === lab.cards.length) updateLab();
  // Give input and painting a turn even if the port replies synchronously.
  setTimeout(pump, 0);
}
function updateLab() {
  const filter = $('filter').value;
  let shown = 0,
    risks = 0;
  for (const item of lab.cards) {
    const visible =
      filter === 'all' ||
      filter === item.entry.mode ||
      (filter === 'flag' ? lab.flags.has(item.seed) : item[filter]);
    item.tile.hidden = !visible;
    if (visible) shown++;
    if (item.risk) risks++;
  }
  $('done').textContent = lab.done + ' / ' + lab.cards.length + ' rendered';
  $('found').textContent = shown + ' shown · ' + risks + ' worth a look';
  $('progress').style.width = (100 * lab.done) / lab.cards.length + '%';
  $('copyFlags').textContent = 'Copy flags (' + lab.flags.size + ')';
  $('copyFlags').disabled = !lab.flags.size;
  $('append').hidden = filter === 'flag';
  $('noMatch').hidden = !!shown;
  $('noMatch').textContent =
    lab.done < lab.cards.length ? 'Checking routes…' : 'No matches in this batch.';
}
