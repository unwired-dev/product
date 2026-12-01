# Figma frame lint

A frame drawn with raw colours, loose text, detached component copies, unbound
radii or gaps, raw drop shadows or scaled instances disagrees with the file's
own tokens, so the app cannot match it and stay on DESIGN.md. Run this lint on
every frame you add or change before you ask for
[design approval](implementation-review.md#design-approval), and fix what it
reports.

Put the ids of the changed frames or sections in `ROOT_IDS` and run the script
read-only through `use_figma` (file `d1mHEaUNmnF7YUw6QwIs0T`); load the
`figma-use` skill first. Ids on different pages go in separate parallel calls.
The script returns:

- `missing`: requested ids that did not resolve. Fix the ids and run again.
- `rawPaints`: solid fills and strokes with no colour variable, text ranges
  included, grouped by hex with up to five sample node ids each.
- `looseText`: text, or a range of it, without a text style.
- `possibleDetachedCopies`: frames named like a component on the Components
  page but not an instance of it. Confirm each one by eye.
- `unboundRadii`: non-zero corner radii (`topLeftRadius`…`bottomRightRadius`)
  not bound to a `radius/*` variable, grouped by numeric value.
- `unboundGaps`: positive Auto Layout `itemSpacing` and wrap
  `counterAxisSpacing` values (excluding `SPACE_BETWEEN`) not bound to a
  `space/*` variable, grouped by value.
- `unboundShadows`: visible `DROP_SHADOW` or `INNER_SHADOW` effects not linked
  to a local effect style and not fully variable-bound, grouped by shadow
  signature.
- `scaledInstances`: component instances with `scaleFactor !== 1` (such as
  legacy `1.15×` iPad scaling or scaled icons), grouped by instance name and
  scale factor.

Inside an instance only overridden fields count; lint a component's own layers
by passing its id.

A frame is clean when all eight lists are empty. A finding that is deliberate
(for example, a system popover material or a colour no variable carries yet)
goes in the approval request with its reason.

```js
const ROOT_IDS = ['1312:96205'];
const MAX_SAMPLES = 5;

const componentsPage = figma.root.children.find((p) => p.name === 'Components');
await componentsPage.loadAsync();
const componentNames = new Set(
  componentsPage
    .findAllWithCriteria({ types: ['COMPONENT', 'COMPONENT_SET'] })
    .map((c) => c.name),
);
const localVarNames = new Map(
  (await figma.variables.getLocalVariablesAsync()).map((v) => [v.id, v.name]),
);
const localEffectStyleIds = new Set(
  (await figma.getLocalEffectStylesAsync()).map((s) => s.id),
);
const hasVarPrefix = (alias, prefix) =>
  Boolean(alias?.id && localVarNames.get(alias.id)?.startsWith(prefix));

const round = (n) => Math.round(n * 1000) / 1000;
const hex = (c) =>
  '#' +
  [c.r, c.g, c.b]
    .map((v) =>
      Math.round(v * 255)
        .toString(16)
        .padStart(2, '0'),
    )
    .join('');

const record = (map, key, nodeId) => {
  const entry = map.get(key) ?? { count: 0, samples: [] };
  entry.count += 1;
  if (entry.samples.length < MAX_SAMPLES && !entry.samples.includes(nodeId)) {
    entry.samples.push(nodeId);
  }
  map.set(key, entry);
};
const sortedMap = (map) =>
  Object.fromEntries([...map].sort((a, b) => b[1].count - a[1].count));

const rawPaints = new Map();
const looseText = [];
const possibleDetachedCopies = [];
const unboundRadii = new Map();
const unboundGaps = new Map();
const unboundShadows = new Map();
const scaledInstances = new Map();
const missing = [];

const CORNERS = [
  'topLeftRadius',
  'topRightRadius',
  'bottomLeftRadius',
  'bottomRightRadius',
];

const checkPaints = (node, kind, paints) => {
  for (const paint of paints) {
    if (paint.type !== 'SOLID' || paint.visible === false) continue;
    if (paint.boundVariables?.color) continue;
    const alpha =
      paint.opacity < 1 ? ` @${Math.round(paint.opacity * 100)}%` : '';
    record(rawPaints, `${kind} ${hex(paint.color)}${alpha}`, node.id);
  }
};

// Inside an instance, only overrides belong to the frame; the rest is the component's.
const overrides = new Map();
const owns = (node, ...fields) =>
  !node.id.startsWith('I') ||
  fields.some((f) => overrides.get(node.id)?.has(f));

const checkRadii = (node) => {
  if (node.type === 'SECTION' || !('topLeftRadius' in node)) return;
  const seen = new Set();
  for (const corner of CORNERS) {
    const value = node[corner];
    if (typeof value !== 'number' || value <= 0) continue;
    if (!owns(node, 'cornerRadius', corner)) continue;
    if (
      hasVarPrefix(node.boundVariables?.[corner], 'radius/') ||
      hasVarPrefix(node.boundVariables?.cornerRadius, 'radius/')
    ) {
      continue;
    }
    const key = `radius ${round(value)}`;
    if (seen.has(key)) continue;
    seen.add(key);
    record(unboundRadii, key, node.id);
  }
};

const checkGaps = (node) => {
  if (
    !('layoutMode' in node) ||
    (node.layoutMode !== 'HORIZONTAL' && node.layoutMode !== 'VERTICAL')
  ) {
    return;
  }
  if (
    node.primaryAxisAlignItems !== 'SPACE_BETWEEN' &&
    typeof node.itemSpacing === 'number' &&
    node.itemSpacing > 0 &&
    owns(node, 'itemSpacing') &&
    !hasVarPrefix(node.boundVariables?.itemSpacing, 'space/')
  ) {
    record(unboundGaps, `gap ${round(node.itemSpacing)}`, node.id);
  }
  if (
    node.layoutWrap === 'WRAP' &&
    node.counterAxisAlignContent !== 'SPACE_BETWEEN' &&
    typeof node.counterAxisSpacing === 'number' &&
    node.counterAxisSpacing > 0 &&
    owns(node, 'counterAxisSpacing') &&
    !hasVarPrefix(node.boundVariables?.counterAxisSpacing, 'space/')
  ) {
    record(unboundGaps, `wrapGap ${round(node.counterAxisSpacing)}`, node.id);
  }
};

const isBoundShadow = (e) => {
  const bv = e.boundVariables;
  if (!bv?.color) return false;
  if (e.radius !== 0 && !bv.radius) return false;
  if ((e.spread ?? 0) !== 0 && !bv.spread) return false;
  if (e.offset.x !== 0 && !bv.offsetX) return false;
  if (e.offset.y !== 0 && !bv.offsetY) return false;
  return true;
};

const checkShadows = (node) => {
  if (!('effects' in node) || !Array.isArray(node.effects)) return;
  const shadows = node.effects.filter(
    (e) =>
      (e.type === 'DROP_SHADOW' || e.type === 'INNER_SHADOW') &&
      e.visible !== false,
  );
  if (shadows.length === 0) return;
  if (!owns(node, 'effects', 'effectStyleId')) return;
  if (node.effectStyleId && localEffectStyleIds.has(node.effectStyleId)) return;
  const unbound = shadows.filter((e) => !isBoundShadow(e));
  if (unbound.length === 0) return;
  const sig = unbound
    .map(
      (e) =>
        `${e.type} r${round(e.radius)} s${round(e.spread ?? 0)} x${round(e.offset.x)} y${round(e.offset.y)} ${hex(e.color)}@${Math.round(e.color.a * 100)}%`,
    )
    .join(' + ');
  record(unboundShadows, sig, node.id);
};

const checkScale = (node) => {
  if (node.type !== 'INSTANCE') return;
  if (typeof node.scaleFactor !== 'number') return;
  if (Math.abs(node.scaleFactor - 1) <= 0.001) return;
  if (!owns(node, 'scaleFactor')) return;
  record(scaledInstances, `${node.name} @${round(node.scaleFactor)}x`, node.id);
};

const visit = (node) => {
  if (node.visible === false) return;
  if (node.type === 'INSTANCE') {
    for (const o of node.overrides) {
      const fields = overrides.get(o.id) ?? new Set();
      for (const f of o.overriddenFields) fields.add(f);
      overrides.set(o.id, fields);
    }
    checkScale(node);
  }
  if (node.type === 'TEXT') {
    const segments = node.getStyledTextSegments(['textStyleId', 'fills']);
    if (owns(node, 'fills')) {
      for (const s of segments) checkPaints(node, 'text', s.fills);
    }
    if (owns(node, 'textStyleId', 'fontSize', 'fontName')) {
      for (const s of segments.filter((s) => !s.textStyleId)) {
        looseText.push({ id: node.id, text: s.characters.slice(0, 40) });
      }
    }
  }
  // A text node's fills were read per range above.
  for (const kind of node.type === 'TEXT'
    ? ['strokes']
    : ['fills', 'strokes']) {
    if (Array.isArray(node[kind]) && owns(node, kind))
      checkPaints(node, kind, node[kind]);
  }
  checkRadii(node);
  checkGaps(node);
  checkShadows(node);
  if (node.type === 'FRAME' && componentNames.has(node.name)) {
    possibleDetachedCopies.push({ id: node.id, name: node.name });
  }
  if ('children' in node) node.children.forEach(visit);
};

for (const id of ROOT_IDS) {
  const root = await figma.getNodeByIdAsync(id);
  if (root) visit(root);
  else missing.push(id);
}

return {
  missing,
  rawPaints: sortedMap(rawPaints),
  looseText: looseText.slice(0, 50),
  looseTextCount: looseText.length,
  possibleDetachedCopies: possibleDetachedCopies.slice(0, 50),
  possibleDetachedCopyCount: possibleDetachedCopies.length,
  unboundRadii: sortedMap(unboundRadii),
  unboundGaps: sortedMap(unboundGaps),
  unboundShadows: sortedMap(unboundShadows),
  scaledInstances: sortedMap(scaledInstances),
};
```
