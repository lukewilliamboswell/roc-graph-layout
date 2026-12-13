const arrowSize = 8;
const presets = __PRESETS__;
const $ = (id) => document.getElementById(id);
let emit,
  id = 0;
const config = {
  root: 0,
  node_gap: 52,
  layer_gap: 74,
  ring_gap: 60,
  start_angle: -1.5707963267948966,
  iterations: 300,
  tolerance: 0.01,
  repulsion: 1,
  gravity: 0.05,
  sweeps: 4,
  search: false,
  seed: 0,
  direction: innerWidth < 650 ? 'Down' : 'Right',
  clockwise: true,
  exact: true,
  orth: true,
  middle: false,
  flow: false,
};
const modes = {
  Layered: 'Layered flow',
  Tree: 'Tree',
  TreeRadial: 'Radial tree',
  Circular: 'Circular',
  Force: 'Force-directed',
  Radial: 'Radial network',
  Compound: 'Nested groups',
  Constrained: 'Constrained',
  Stress: 'Stress',
};
const info = [
  [
    'Layered',
    'build_pipeline',
    'Trace the long dependency from fetch to package. Compare the last bend before build.',
  ],
  [
    'Tree',
    'org_chart',
    'See how each reporting level lines up. Switch to radial tree to wrap levels around the CEO.',
  ],
  ['Circular', 'service_ring', 'Follow the shortcut from Gateway to Billing across the service ring.'],
  [
    'TreeRadial',
    'mind_map',
    'Explore the trip one branch at a time. Change the angle to rotate the map.',
  ],
  ['Force', 'collab_network', 'Change the seed to see another arrangement of the same teams.'],
  [
    'Radial',
    'incident_blast_radius',
    'Start at Payments, then change the center to see which services are furthest away.',
  ],
  [
    'Compound',
    'cloud_deployment',
    'Follow requests from the customer to the edge, application and data groups.',
  ],
  [
    'Constrained',
    'release_workflow',
    'Keep Brief and Plan aligned, then Build and Test, while the rest of the workflow settles.',
  ],
  ['Stress', 'transit_network', 'Compare exact distances with a smaller sample of stations.'],
];
const keys = Object.keys(presets),
  root = 'https://github.com/lukewilliamboswell/roc-graph-layout/tree/main/examples/';
const gallery = __GALLERY__;
const states = {};
let key,
  st,
  current,
  selected,
  scale = 1,
  pending,
  focusEdge;
const el = (tag, text, attrs = {}) =>
  Object.assign(document.createElement(tag), { textContent: text }, attrs);
function init(k) {
  const i = keys.indexOf(k),
    p = presets[k],
    m = info[i][0],
    doc = p.doc;
  const config2 = {
    ...config,
    root: k === 'Incident' ? 1 : 0,
    ...(i
      ? {
          node_gap: k === 'Cloud' ? 40 : 24,
          direction: 'Down',
          layer_gap: 70,
          flow: false,
          middle: false,
        }
      : {}),
  };
  return { doc, mode: m, c: config2, draft: serialize(doc) };
}
function serialize(d) {
  return JSON.stringify(
    { labels: d.labels, nodes: d.graph.nodes, edges: d.graph.edges },
    null,
    2,
  ).replace(
    /\{\s+"(from|width)": (\d+(?:\.\d+)?),\s+"(to|height)": (\d+(?:\.\d+)?)\s+\}/g,
    '{ "$1": $2, "$3": $4 }',
  );
}
function link(k, name, box) {
  const a = el('a', name, { href: '#' + k });
  a.dataset.key = k;
  $(box).append(a);
}
keys.forEach((k, i) => link(k, presets[k].title, 'examples'));
Object.entries(gallery).forEach(([k, v]) => link(k, v.title, 'gallery'));
Object.entries(modes).forEach(([k, v]) => $('mode').add(new Option(v, k)));
function visit() {
  const [dest, mode, routing] = location.hash.slice(1).split('/');
  const test = visitLab(dest, mode, routing);
  if (test === 'grid') return;
  key = test ? 'case' : Object.hasOwn(gallery, dest) || keys.includes(dest) ? dest : keys[0];
  document.querySelectorAll('nav [data-key]').forEach((a) => {
    if (a.dataset.key === (test ? 'routing' : key)) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  });
  const saved = Object.hasOwn(gallery, key),
    meta = test || (saved ? gallery[key] : presets[key]),
    i = keys.indexOf(key);
  $('title').textContent = meta.title;
  document.title = meta.title + ' · Roc playground';
  $('category').textContent = test
    ? 'Routing lab · ' + test.name + ' · v1'
    : saved
      ? 'Example gallery · SVG'
      : 'Live example   /   ' + String(i + 1).padStart(2, '0') + ' of 09';
  $('intro').textContent = test
    ? ''
    : saved
      ? 'Rendered by the Roc example. Open the source to see its diagram and settings.'
      : info[i][2];
  $('source').hidden = !!test;
  if (!test) $('source').href = root + (saved ? key : info[i][1]);
  document.body.classList.toggle('gallery', saved);
  $('error').textContent = $('problem').textContent = '';
  $('edit').open = $('geometry').open = false;
  scale = 1;
  selected = null;
  current = null;
  focusEdge = key === 'Pipeline' ? 8 : null;
  $('canvas').replaceChildren();
  $('stats').replaceChildren();
  $('approach').replaceChildren();
  $('inspect').textContent = '';
  $('count').textContent = '';
  $('output').textContent = '';
  $('save').disabled = true;
  id++;
  zoom(0);
  if (saved) {
    const img = el('img', '', { src: meta.src, alt: meta.title });
    $('canvas').append(img);
    $('kind').textContent = 'Saved drawing';
    $('save').disabled = false;
    return;
  }
  st = test ? { ...test, draft: serialize(test.doc) } : (states[key] ??= init(key));
  if (key === dest && Object.hasOwn(modes, mode)) {
    st.mode = mode;
    if (mode === 'Layered' && routing === 'centered') st.c.orth = st.c.middle = st.c.flow = true;
  }
  $('draft').value = st.draft;
  $('mode').value = st.mode;
  controls();
  run();
}
function controls() {
  const box = $('controls');
  box.replaceChildren();
  const m = st.mode,
    c = st.c,
    cloud = serialize(st.doc) === serialize(presets.Cloud.doc);
  function select(field, label, options) {
    let wrap = el('label', label),
      sel = el('select', '', { id: field });
    options.forEach(([v, l]) => sel.add(new Option(l, v, false, v === c[field])));
    sel.onchange = () => {
      c[field] = options[sel.selectedIndex][0];
      if (field === 'search') controls();
      run();
    };
    wrap.append(sel);
    box.append(wrap);
  }
  function number(field, label, min, max, step = 1) {
    const wrap = el('label', label, { className: 'num' }),
      inp = el('input', '', {
        id: field,
        type: 'number',
        min,
        max,
        step,
        value: c[field],
        required: true,
      });
    inp.onchange = () => {
      if (!inp.reportValidity()) return;
      c[field] = inp.valueAsNumber;
      run();
    };
    wrap.append(inp);
    box.append(wrap);
  }
  if (['Layered', 'Tree'].includes(m))
    select('direction', 'Direction', [
      ['Right', 'Right →'],
      ['Down', 'Down ↓'],
      ['Left', 'Left ←'],
      ['Up', 'Up ↑'],
    ]);
  if (m === 'Layered') {
    const wrap = el('label', 'Routing'),
      s = el('select', '', { id: 'routing' });
    [
      ['Default orthogonal', '1'],
      ['Centered elbows', '0'],
      ['Straight', '2'],
    ].forEach(([label, value]) => s.add(new Option(label, value)));
    s.value = c.orth ? (c.middle ? '0' : '1') : '2';
    s.onchange = () => {
      c.orth = s.value !== '2';
      c.middle = c.flow = s.value === '0';
      run();
    };
    wrap.append(s);
    box.append(wrap);
  }
  if (!['Tree', 'TreeRadial'].includes(m))
    number('node_gap', 'Node gap', m === 'Compound' && cloud ? 18 : 0, 300);
  if (['Layered', 'Tree'].includes(m) || m === 'Compound')
    number('layer_gap', m === 'Compound' ? 'Group gap' : 'Layer gap', 16, 400);
  if (m === 'Layered') {
    select('search', 'Layer order', [
      [false, 'Sweeps'],
      [true, 'Crossing search'],
    ]);
    if (c.search) {
      box.append(el('p', 'Search up to 100,000 choices. The proof covers the order between layers. The drawing counts crossings along the final routes.', { id: 'orderProof' }));
    } else number('sweeps', 'Sweeps', 0, 50);
  }
  if (['TreeRadial', 'Radial'].includes(m)) number('ring_gap', 'Ring gap', 1, 300);
  if (m === 'Radial') {
    select('root', 'Center', [
      [0, 'Automatic'],
      ...st.doc.labels.map((name, index) => [index + 1, name]),
    ]);
    box.append(
      el(
        'p',
        'Each ring is one more hop from the center. Automatic chooses the most connected node in each component.',
      ),
    );
  }
  if (['TreeRadial', 'Radial', 'Circular'].includes(m)) {
    select('clockwise', 'Winding', [
      [true, 'Clockwise'],
      [false, 'Counterclockwise'],
    ]);
    number('start_angle', 'Angle (rad)', -20, 20, 'any');
  }
  if (m === 'Force') {
    number('repulsion', 'Repulsion', 0.01, 20, 'any');
    number('gravity', 'Gravity', 0, 10, 'any');
  }
  if (m === 'Stress')
    select('exact', 'Distances', [
      [true, 'All pairs'],
      [false, '8 pivots'],
    ]);
  if (['Force', 'Stress', 'Constrained'].includes(m)) {
    number('iterations', 'Iterations', 1, 1000);
    number('tolerance', 'Tolerance', 0, 1, 'any');
    number('seed', 'Seed', 0, 4294967295);
  }
  if (['Tree', 'TreeRadial'].includes(m))
    box.append(
      el('p', 'Each child uses its first earlier parent or the root. Extra links stay visible.'),
    );
  if (m === 'Compound') box.append(el('p', '', { id: 'group_info' }));
  if (m === 'Constrained')
    box.append(el('p', 'The first two pairs of nodes each share a row. Use four or more nodes.'));
}
function run() {
  if (!emit) return;
  if (key === 'routing') {
    pump();
    return;
  }
  if (!keys.includes(key) && key !== 'case') return;
  $('error').textContent = $('problem').textContent = '';
  $('intro').textContent =
    key === 'case'
      ? 'Inspect a route or adjust the settings. Reset restores the seeded graph.'
      : st.mode === 'Compound'
        ? 'Trace a connection across the dashed group boundary. Select a node to highlight its edges.'
        : st.mode === info[keys.indexOf(key)][0]
          ? info[keys.indexOf(key)][2]
          : 'Select a node to highlight its edges. Use the layout controls to compare arrangements.';
  const req = { id: ++id, mode: st.mode + 'Mode', doc: st.doc, config: st.c };
  pending = structuredClone(req);
  emit(req);
}
function checkApproach(routes) {
  const hint = $('approach');
  hint.replaceChildren();
  const groups = st.mode === 'Compound';
  if (!groups && (st.mode !== 'Layered' || !st.c.orth)) return;
  const count = routes.filter(({ Polyline: p }) => {
    if (!p || p.length < 3) return false;
    const [a, b, c] = p.slice(-3);
    const turn = (b.x - a.x) * (c.y - b.y) !== (b.y - a.y) * (c.x - b.x);
    return turn && Math.hypot(c.x - b.x, c.y - b.y) <= (groups ? 1.5 : 1) * arrowSize;
  }).length;
  if (!count) return;
  if (groups) {
    hint.append(
      count === 1
        ? 'One arrow has little room after its last turn.'
        : count + ' arrows have little room after the last turn.',
    );
    if (st.c.layer_gap < 52 && !$('layer_gap').closest('label').hidden) {
      hint.append(
        el('button', 'Widen group gap to 52', {
          type: 'button',
          onclick: () => {
            const field = $('layer_gap');
            field.value = '52';
            field.focus();
            field.dispatchEvent(new Event('change'));
          },
        }),
      );
    } else hint.append(' Try increasing the node gap.');
    return;
  }
  hint.append(
    count === 1
      ? 'One arrow has little room after its last turn.'
      : count + ' arrows have little room after the last turn.',
  );
  if (st.c.layer_gap < 32) {
    hint.append(
      el('button', 'Widen layer gap to 32', {
        type: 'button',
        onclick: () => {
          const field = $('layer_gap');
          field.value = '32';
          field.focus();
          field.dispatchEvent(new Event('change'));
        },
      }),
    );
  } else if (!st.c.middle) {
    hint.append(
      el('button', 'Try centered elbows', {
        type: 'button',
        onclick: () => {
          const field = $('routing');
          field.value = '0';
          field.focus();
          field.dispatchEvent(new Event('change'));
        },
      }),
    );
  } else hint.append('Try more space between nodes or layers.');
}
// Count occupied lines that contain at least one positive-length overlap.
// Meeting at an elbow alone does not create a shared track.
function sharedTracks(routes) {
  const lines = new Map();
  for (const r of routes) {
    const points = r.Polyline || r.Line || [];
    for (let i = 1; i < points.length; i++) {
      const a = points[i - 1],
        b = points[i],
        horizontal = a.y === b.y;
      if (!horizontal && a.x !== b.x) continue;
      const [line, l, h] = horizontal ? ['h' + a.y, a.x, b.x] : ['v' + a.x, a.y, b.y];
      if (l === h) continue;
      if (!lines.has(line)) lines.set(line, []);
      lines.get(line).push([Math.min(l, h), Math.max(l, h)]);
    }
  }
  let n = 0;
  for (const spans of lines.values()) {
    spans.sort((a, b) => a[0] - b[0]);
    if (spans.some(([start], i) => i > 0 && start < spans[i - 1][1])) n++;
  }
  return n;
}
function show({ id: reply, result }) {
  if (reply && reply !== id) return;
  if (key === 'routing') {
    receiveTile(reply, result);
    return;
  }
  if (result.Err) {
    $('approach').replaceChildren();
    $('error').textContent =
      result.Err.join(' ') + (current ? ' Showing the last successful layout.' : '');
    return;
  }
  const { drawing: d, crossings, bends } = result.Ok;
  if (d.ordering && $('orderProof')) {
    const status = d.ordering === 'proved'
      ? 'Minimum proved for the layer order.'
      : 'Search stopped after 100,000 choices. The minimum is unknown.';
    $('orderProof').textContent = status + ' The final routes can have a different crossing count.';
  }
  d.rings = d.rings.map(Number);
  d.components = d.components.map(Number);
  current = { d, edges: pending.doc.graph.edges };
  $('save').disabled = false;
  $('kind').textContent = modes[st.mode];
  $('count').textContent = d.nodes.length + ' nodes · ' + d.routes.length + ' edges';
  const { positions, routes, groups, bounds } = d;
  if (st.mode === 'Compound') {
    $('layer_gap').closest('label').hidden = !groups.length;
    $('layer_gap').closest('label').style.display = groups.length ? '' : 'none';
    $('group_info').textContent = !groups.length
      ? 'This graph uses a row. Try a rooted tree to see each branch in its own group.'
      : serialize(st.doc) === serialize(presets.Cloud.doc)
        ? 'Group gap separates the edge, application and data services.'
        : d.routes.length >= d.nodes.length
          ? 'Tasks at the same dependency depth share a column. Group gap separates the stages.'
          : 'Each branch below the root has its own group. Group gap sets the vertical distance between levels.';
  }
  $('output').textContent = JSON.stringify(
    {
      positions,
      routes,
      groups,
      bounds,
      ...(d.rings.length ? { rings: d.rings, components: d.components } : {}),
    },
    null,
    2,
  );
  const metric = (value, label) => {
    let x = el('span', '');
    x.append(el('b', value), ' ' + label);
    return x;
  };
  const ends = routes
    .map((r) => r.Line || r.Polyline)
    .filter((p) => p && p.length >= 2)
    .map((p) => Math.hypot(p.at(-1).x - p.at(-2).x, p.at(-1).y - p.at(-2).y));
  $('stats').replaceChildren(metric(crossings, 'crossings'), metric(bends, 'bends'));
  if (st.mode === 'Layered' && st.c.orth && ends.length)
    $('stats').append(metric(+Math.min(...ends).toFixed(1), 'min. final leg (units)'));
  if (st.mode === 'Compound' || (st.mode === 'Layered' && st.c.orth)) {
    const count = sharedTracks(routes);
    const item = metric(count, count === 1 ? 'shared track' : 'shared tracks');
    item.title = 'Lines where straight segments overlap for part of their length';
    $('stats').children[1].after(item);
  }
  checkApproach(routes);
  draw();
}
const ns = 'http://www.w3.org/2000/svg';
function svg(tag, attrs, parent) {
  let e = document.createElementNS(ns, tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v);
  parent.append(e);
  return e;
}
// Keep the arrow inside the final leg. For adjacent arrivals at one
// face, reserve a visible gap between the bases of the arrowheads.
function arrowSizes(routes, edges) {
  const faces = new Map();
  const sizes = routes.map((r, i) => {
    const p = r.Polyline || r.Line;
    if (!p || p.length < 2) return { depth: arrowSize, span: arrowSize };
    const [b, c] = p.slice(-2);
    const dx = c.x - b.x,
      dy = c.y - b.y;
    if ((dx === 0) !== (dy === 0)) {
      const face = [edges[i].to, Math.sign(dx), Math.sign(dy)].join('/');
      if (!faces.has(face)) faces.set(face, []);
      faces.get(face).push({ i, at: dx === 0 ? c.x : c.y });
    }
    const a = p.at(-3);
    const turn = !a || (b.x - a.x) * dy !== (b.y - a.y) * dx;
    const length = Math.hypot(dx, dy);
    const depth = turn && length > 0 ? Math.min(arrowSize, length * 0.75) : arrowSize;
    return { depth, span: depth };
  });
  for (const ends of faces.values()) {
    ends.sort((a, b) => a.at - b.at);
    for (let i = 1; i < ends.length; i++) {
      const a = ends[i - 1],
        b = ends[i],
        gap = b.at - a.at;
      if (gap <= 0) continue;
      const size = Math.max(3, gap * 0.78);
      sizes[a.i].span = Math.min(sizes[a.i].span, size);
      sizes[b.i].span = Math.min(sizes[b.i].span, size);
    }
  }
  return sizes;
}
function paint(
  box,
  drawing,
  mode,
  title,
  prefix = '',
  selected = null,
  focusEdge = null,
  choose = null,
  focus = false,
) {
  const { d, edges } = drawing,
    b = d.bounds,
    teal = '#02786b',
    ink = '#203d47';
  box.replaceChildren();
  const g = svg(
    'svg',
    {
      id: prefix + 'graph',
      viewBox: [b.x - 22, b.y - 22, b.width + 44, b.height + 44].join(' '),
      'aria-label': title,
      role: 'group',
    },
    box,
  );
  const defs = svg('defs', {}, g);
  const colors = ['#65858e', teal, '#bccdd1'];
  const directed = ['Layered', 'Tree', 'TreeRadial', 'Constrained', 'Compound'].includes(mode);
  colors.forEach((fill, i) => {
    let marker = svg(
      'marker',
      {
        id: prefix + 'arrow' + i,
        refX: arrowSize,
        refY: 4,
        markerWidth: arrowSize,
        markerHeight: 8,
        orient: 'auto',
        markerUnits: 'userSpaceOnUse',
      },
      defs,
    );
    svg('path', { d: 'M0 0 L8 4 L0 8 Z', fill }, marker);
  });
  d.groups.forEach((rect) =>
    svg('rect', { ...rect, rx: 10, fill: '#e4f3f2', stroke: '#93bdb8', 'stroke-dasharray': '5 3' }, g),
  );
  const roots = new Map();
  d.rings.forEach((r, i) => {
    if (r === 0) roots.set(d.components[i], i);
  });
  if (roots.size === 1) {
    const center = d.positions[roots.values().next().value],
      shown = new Set([0]);
    d.rings.forEach((ring, i) => {
      if (shown.has(ring)) return;
      shown.add(ring);
      const p = d.positions[i],
        radius = Math.hypot(p.x - center.x, p.y - center.y);
      svg(
        'circle',
        {
          cx: center.x,
          cy: center.y,
          r: radius,
          fill: 'none',
          stroke: '#abcac8',
          'stroke-width': 1.2,
          'stroke-dasharray': '5 6',
          'pointer-events': 'none',
        },
        g,
      );
    });
  }
  const sizes = directed ? arrowSizes(d.routes, edges) : [];
  const affected = new Set();
  const pt = (p) => p.x + ',' + p.y;
  d.routes.forEach((route, i) => {
    const e = edges[i],
      lit = selected === null ? i === focusEdge : e.from === selected || e.to === selected;
    if (lit) {
      affected.add(e.from);
      affected.add(e.to);
    }
    const color = lit ? 1 : selected === null ? 0 : 2;
    const path = route.Curves
      ? 'M' +
        pt(route.Curves[0].from) +
        route.Curves.map((c) => ' C' + pt(c.ctl_a) + ' ' + pt(c.ctl_b) + ' ' + pt(c.to)).join('')
      : 'M' + (route.Line || route.Polyline).map(pt).join(' L');
    const attrs = {
      d: path,
      fill: 'none',
      stroke: colors[color],
      'stroke-width': lit ? 2.25 : 1.55,
      'stroke-linejoin': 'round',
      'stroke-linecap': 'butt',
    };
    if (directed) {
      let id = prefix + 'arrow' + color;
      const { depth, span } = sizes[i];
      if (span < arrowSize) {
        id = prefix + 'short-arrow-' + i;
        const marker = svg(
          'marker',
          {
            id,
            refX: 8,
            refY: 4,
            viewBox: '0 0 8 8',
            markerWidth: Math.min(depth, span * 1.65),
            markerHeight: span,
            preserveAspectRatio: 'none',
            orient: 'auto',
            markerUnits: 'userSpaceOnUse',
          },
          defs,
        );
        svg('path', { d: 'M0 0 L8 4 L0 8 Z', fill: colors[color] }, marker);
      }
      attrs['marker-end'] = 'url(#' + id + ')';
    }
    svg('path', attrs, g);
  });

  d.positions.forEach(({ x, y }, i) => {
    const { width: w, height: h } = d.nodes[i],
      lit = affected.has(i) || (selected === null && d.rings[i] === 0),
      name = d.labels[i],
      active = i === selected;
    const group = svg(
      'g',
      {
        transform: 'translate(' + x + ' ' + y + ')',
        ...(choose ? { role: 'button', tabindex: 0, 'aria-pressed': active } : {}),
        'aria-label': name,
      },
      g,
    );
    svg(
      'rect',
      {
        x: -w / 2,
        y: -h / 2,
        width: w,
        height: h,
        rx: Math.min(h / 4, 8),
        stroke: active || lit ? teal : '#597983',
        'stroke-width': 1.5,
        fill: active ? teal : lit ? '#d6f3eb' : '#fff',
      },
      group,
    );
    svg(
      'text',
      {
        'text-anchor': 'middle',
        'dominant-baseline': 'central',
        fill: active ? 'white' : ink,
        'font-family': 'system-ui,sans-serif',
        'font-size': Math.min(13, h * 0.5, (w - 9) / (0.59 * Math.max(name.length, 1))),
        'font-weight': 600,
      },
      group,
    ).textContent = name;
    svg('title', {}, group).textContent =
      name + ' · node ' + i + (d.rings.length ? ' · ' + d.rings[i] + ' hops from center' : '');
    if (!choose) return;
    group.onclick = () => choose(i);
    group.onkeydown = (e) => {
      if (['Enter', ' '].includes(e.key)) {
        e.preventDefault();
        choose(i);
      }
    };
    if (focus && active) group.focus({ preventScroll: true });
  });
}
function draw(focus = false) {
  if (!current) return;
  const { d, edges } = current;
  function choose(i) {
    selected = i === selected ? null : i;
    focusEdge = null;
    draw(true);
  }
  paint($('canvas'), current, st.mode, $('title').textContent, '', selected, focusEdge, choose, focus);
  zoom(1);
  const area = $('inspect');
  area.replaceChildren();
  if (!d.nodes.length) {
    area.textContent = 'Empty graph. Add a node in Edit graph.';
    return;
  }
  if (selected !== null) {
    area.append(el('strong', d.labels[selected]));
    if (d.rings.length) {
      const hops = d.rings[selected],
        root = roots.get(d.components[selected]);
      area.append(
        el(
          'span',
          hops ? hops + (hops === 1 ? ' hop from ' : ' hops from ') + d.labels[root] : 'Center',
        ),
      );
      if (hops) {
        const button = el('button', 'Center here');
        button.onclick = () => {
          st.c.root = selected + 1;
          selected = null;
          controls();
          run();
        };
        area.append(button);
      }
    }
    const incoming = edges.filter((e) => e.to === selected).map((e) => e.from),
      outgoing = edges.filter((e) => e.from === selected).map((e) => e.to);
    for (const [label, ids] of [
      ['From', incoming],
      ['To', outgoing],
    ])
      if (ids.length) {
        area.append(el('small', label));
        ids.forEach((j) => {
          const button = el('button', d.labels[j]);
          button.onclick = () => choose(j);
          area.append(button);
        });
      }
    const clear = el('button', 'Clear', { className: 'clear' });
    clear.onclick = () => choose(selected);
    area.append(clear);
  } else {
    if (focusEdge !== null && edges[focusEdge])
      area.append(el('strong', d.labels[edges[focusEdge].from] + ' → ' + d.labels[edges[focusEdge].to]));
    area.append('Select a node to trace its connections.');
  }
}
function zoom(f) {
  scale = f ? Math.max(1, Math.min(5, scale * f)) : 1;
  const item = $('canvas').firstElementChild;
  if (item) {
    item.style.width = item.style.height = scale * 100 + '%';
    $('fit').textContent = scale === 1 ? 'Fit' : Math.round(scale * 100) + '% · Fit';
  }
}
$('plus').onclick = () => zoom(1.3);
$('minus').onclick = () => zoom(1 / 1.3);
$('fit').onclick = () => zoom(0);
$('mode').onchange = () => {
  st.mode = $('mode').value;
  controls();
  run();
};
$('reset').onclick = () => {
  delete states[key];
  visit();
};
$('draft').oninput = () => {
  st.draft = $('draft').value;
};
$('apply').onclick = () => {
  try {
    const { labels, nodes, edges } = JSON.parse(st.draft);
    if (![labels, nodes, edges].every(Array.isArray))
      throw Error('Supply labels, nodes and edges as lists.');
    if (nodes.length > 100 || edges.length > 300)
      throw Error('Use at most 100 nodes and 300 edges in this preview.');
    if (
      labels.length !== nodes.length ||
      !labels.every((l) => typeof l === 'string' && l.trim() && l.length < 100)
    )
      throw Error('Give each node a label with 1 to 99 characters.');
    if (
      !nodes.every(
        (n) => n && [n.width, n.height].every((v) => Number.isFinite(v) && v >= 10 && v <= 1000),
      )
    )
      throw Error('Node widths and heights must be numbers from 10 to 1,000.');
    const bad = edges.findIndex(
      (e) => !e || ![e.from, e.to].every((v) => Number.isInteger(v) && v >= 0 && v < nodes.length),
    );
    if (bad !== -1) throw Error('Edge ' + bad + ' needs valid node indices starting at zero.');
    st.doc = { labels, graph: { nodes, edges } };
    if (st.c.root > nodes.length) st.c.root = 0;
    selected = focusEdge = null;
    scale = 1;
    controls();
    run();
  } catch (e) {
    $('problem').textContent = e.message;
  }
};
$('save').onclick = () => {
  const a = el('a', '', { download: (key === 'case' ? 'routing-v1-' + st.seed : key) + '.svg' });
  if (!current) a.href = gallery[key].src;
  else {
    const g = $('graph').cloneNode(true),
      v = g.viewBox.baseVal;
    g.removeAttribute('style');
    g.setAttribute('width', v.width);
    g.setAttribute('height', v.height);
    g.querySelectorAll('[role=button]').forEach((node) =>
      ['tabindex', 'role', 'aria-pressed'].forEach((k) => node.removeAttribute(k)),
    );
    a.href = URL.createObjectURL(
      new Blob([new XMLSerializer().serializeToString(g)], { type: 'image/svg+xml' }),
    );
  }
  a.click();
  if (a.href.startsWith('blob:')) setTimeout(() => URL.revokeObjectURL(a.href), 1000);
};
setupLab();
addEventListener('hashchange', visit);
visit();
