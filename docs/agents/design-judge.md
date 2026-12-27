# Design judge

The design judge decides whether the running app matches its approved Figma
frames. It is the last step of the [design review](implementation-review.md#design-review)
and answers any request to align a screen with Figma. The implementer prepares
**pairs** (a frame export and an app capture of the same state); an independent
[Astra reviewer](implementation-review.md#model-routing) judges them by
measurement. The implementer never grades their own
match: frame links, captions and code reading are not a verdict.

## 1. Plan the pairs

List one pair per changed state, per touched platform (iPhone, iPad, Mac) and
per appearance (Light, Dark). The list comes from the acceptance criteria's
states and their frames. Include the open and pressed states of menus, popovers
and sheets: their anchoring is where native controls drift from the frames.

A [small change](implementation-review.md#design-approval) without its own frame
is paired with the nearest approved frame. List the differences the request makes
as intended in `index.md`; everything else must still match.

## 2. Export the frames

Give the judge files and measurements so it can review without Figma access:

- **Image:** `get_screenshot` of the frame node, or an in-plugin
  `screenshot({ scale })` through `use_figma` for 2× and 3×. Take both images
  of a pixel comparison from the same source; they differ in rounded corners.
- **Values:** a read-only `use_figma` extract of every element the change
  touches that the frame shows (a requested addition goes in `index.md` as
  intended): position and size relative to the frame, resolved colours (variable
  name and sRGB value in the frame's mode), and text style, size, weight and
  line height. `get_metadata` gives geometry only.
- **Provenance:** file key, node id, frame name, export date, and the export
  scale (image pixels per frame point, checked against the image size).

The Figma seat allows about 200 calls a day, shared by every agent: put several
reads and up to five in-plugin screenshots into each `use_figma` call.

## 3. Capture the app

Capture each state with Mock Mail Sessions under
[native validation](native-validation.md), at the frame's device size and
appearance (record the capture's pixels per point), on iPhone and iPad Simulators and the Mac host. Convert Display P3
captures to sRGB before colour comparison: `bun run xcresult:attachments --xcresult <bundle> --out <dir>`
exports named attachments, converts PNGs to sRGB on macOS, and reports pixel
dimensions. Use `bun run design-judge:diff --frame <frame.png> --app <app.png> --out <dir>`
(with `--scale-frame`, `--scale-app`, and `--sample` / `--sample-pt`) to write
`side-by-side.png`, `overlay.png`, `diff.png`, tight diff bounds, and exact sRGB
hex samples without throwaway scripts. A capture you cannot take leaves its
pair **not compared**, never matching.

Store everything under `artifacts/design-judge/<issue>/`, named
`<state>-<frame node id>-frame.png`, `…-app.png` and `…-values.json`, with an
`index.md` holding one row per planned pair: state, platform, appearance,
viewport, node id, both scales, capture device or **not compared** with the
reason, and the differences that are intended for it: the
[Known frame differences](../../DESIGN.md#known-frame-differences) (with the
bounds to compare where the frame's size differs on purpose, such as the 912pt
iPad Settings frames) and owner decisions. Before the first round, look up each
system control a pair shows in
[What the system draws](native-components.md#what-the-system-draws), customize what
it says can be styled, and list what the
[native component rule](native-components.md#native-behavior-and-design) then keeps in
Known frame differences. The judge fails an unlisted difference.

## 4. Run the judge

Follow [model routing](implementation-review.md#model-routing). Start a fresh
Astra judge with `delegate_task`: `role: "review"`, `mode: "async"`, reasoning
effort `high`, a new `clientRequestId` each round. Brief:

```
Design judge. Review only: do not edit, commit, push, or start subagents.
Return any temporary paths you create; leave them for the parent to clean up.
Repo: <abs path> Pairs: <abs path>/index.md Change: <issue and intent>
For every pair, measure the app against the frame: position, size, spacing
and alignment of each element (tolerance 2pt at 1x), anchoring of menus,
popovers and sheets, colours in sRGB, type size, weight and line height,
SF Symbols, Liquid Glass and shadows, copy and truncation, and state
(empty, loading, error, disabled). Crop and overlay; read pixel values.
The differences listed as intended in index.md are not defects. Report every
other difference, marking ones outside the change pre-existing.
Reply with one result per index.md row, then the findings:
R1 <row>: PASS | FAIL | NOT COMPARED — measured: <key positions, sizes, colours, type>
VERDICT: PASS (every row PASS, or NOT COMPARED with owner acceptance in index.md) or FAIL
D1 <row> <element>: frame <value>, app <value>. [pre-existing] Fix: <suggestion>
```

Save each round's reply as `artifacts/design-judge/<issue>/round-<n>.md`.

## 5. Fix and judge again

Fix each confirmed difference in the change, recapture the affected pairs and
start a new round with the ledger (`fixed`, `disputed` with evidence, `open`).
Continue while each round lowers the open count; the Mac sweep in #1838 took six
rounds to reach zero. A small difference the
[native component rule](native-components.md#native-behavior-and-design) keeps needs
no owner decision: record it in Known frame differences. An obvious one goes to the
owner, as that rule says. A frame that is wrong in any other way goes to the owner through
[design approval](implementation-review.md#design-approval). Either way, add the
decision to the row in index.md; after a frame update, refresh the row's node id,
export and values first. Then judge again. File pre-existing differences as
issues; they do not block this change.

The judge passes when its verdict is PASS on the PR's head: every row compared
and passing apart from pre-existing findings. A row left not compared needs the
owner's acceptance in the PR. After a push or base sync that changes what a
pair shows, judge the affected rows again. The PR body carries the per-row
results, the rounds and the model; [PR media](pull-request-babysitting.md#implementer-pr-delivery)
shows the pairs.
