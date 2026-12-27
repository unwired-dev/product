# Agent guide

## Start here

The maintained clients are Expo in `apps/mobile` and React Native macOS in
`apps/macos`. Set up the mise-managed toolchain and the nearest `package.json`
package-manager version with the [setup instructions](README.md#local-development),
then follow [Expo setup](docs/expo-client.md) and [Mac setup](docs/macos-client.md).

Before editing, read the issue, the [documentation index](docs/README.md), the
relevant entries of the [domain index](GLOSSARY.md) and the nearest nested
`AGENTS.md`. Read the area's architecture notes and the relevant decisions
and amendments in the [ADR index](docs/adr/README.md).

Follow [model routing](docs/agents/implementation-review.md#model-routing) for all roles. Check
[capacity](docs/agents/implementation-review.md#capacity-and-handoff) before
delegating. Deliver with the global `full-stop` skill.

## Coding principles

- State the acceptance criteria and the checks that prove them before you start.
- Decide routine details directly. Escalate unresolved architecture questions
  under [Decisions](docs/agents/implementation-review.md#decisions).
- Deliver the requested outcome end to end, across packages and clients when
  needed. Use the [PR scope rule](docs/agents/implementation-review.md#pr-scope).
  Match existing style and preserve unrelated working-tree changes.
- Packages are deep modules: read [packages/README.md](packages/README.md) before
  adding a package, an entry point or a cross-package import.
- Before implementing or reviewing React, React Native or Expo code, load
  `vercel-react-native-skills` and `vercel-composition-patterns`.
- For React, React Native or Expo UI, use the provided component first; see
  [native component selection](docs/agents/native-components.md). Animation,
  gestures, press feedback and haptics load the
  [animation skills](docs/agents/native-components.md#animation-skills).
- Write TypeScript by the [Effect conventions](docs/agents/effect.md) and, for
  services, [Define Effect services](docs/agents/effect-services.md). Before
  writing Effect code, read `node_modules/effect/AGENTS.md` and the guides it links.
- Write and review Swift by the [Swift conventions](docs/agents/swift.md), and
  SwiftUI views also by the [SwiftUI conventions](docs/agents/swiftui.md).
- When changing product terminology or `GLOSSARY.md`, follow the
  [domain documentation policy](docs/agents/domain.md).
- Put temporary probes in `scratchpad/`, run TypeScript with plain Node 24,
  and remove them afterward.

## Design

[DESIGN.md](DESIGN.md) and the
[Unwired Mail — Design](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T)
Figma file define how the maintained clients look and behave.

- For every UI change, apply the [interaction defaults](docs/agents/implementation-review.md#interaction-defaults)
  during planning, implementation and review. Use optimistic UI for reversible
  actions, animate meaningful changes and debounce expensive work behind input.
- For design work, load the `apple-design` and `ui-ux-pro-max` skills. New
  visual design, in Figma or in code, also loads
  [`frontend-design`](https://github.com/anthropics/claude-plugins-official/blob/main/plugins/frontend-design/skills/frontend-design/SKILL.md),
  within DESIGN.md's direction.
- Before changing UI, read DESIGN.md and inspect the matching Light and Dark
  frames through the Figma MCP server. Each platform has a group of pages
  (`macOS · …`, `iPadOS · …` and `iOS · …`): one per product area, from
  Sign-in and accounts to System and navigation, and a Review page for
  proposals awaiting approval. On an area page the `Core · …` reference
  sections come first, then `Features · …`, then one section per issue, such as
  "#1673 Send and Archive · approved 2026-11-11".
- Use DESIGN.md's tokens and SF Symbols; reuse the shared tokens in
  `packages/mail-core/src/theme.ts` and add only the tokens the task needs.
- The approved frames are the source of truth, in look and in behavior. Where
  one differs from DESIGN.md, a product requirement or a feature guide, the
  frame wins: build what it shows, correct the document in the same PR and list
  the difference there.
- Three limits on that rule: for the frame sizes listed first under
  [Known frame differences](DESIGN.md#known-frame-differences) the system wins;
  a provided native component is customized to match the frame, and keeps the
  [small differences that cannot be changed](docs/agents/native-components.md#native-behavior-and-design);
  and a frame that would change a privacy guarantee or an accepted ADR waits
  for the owner's [decision](docs/agents/implementation-review.md#decisions).
- A request for visual design, or a big change the frames do not show yet (a
  new screen, flow or component, or a rearranged layout), starts in Figma and
  waits for the user's [design approval](docs/agents/implementation-review.md#design-approval).
  A small change needs neither: build it from DESIGN.md and the nearest approved
  frame. Differences the request asks for are intended.
- A UI change, or a request to align a screen with Figma, matches when the
  [design judge](docs/agents/design-judge.md) passes it, not when you have
  compared it yourself.

## Verify

Follow the [testing policy](docs/agents/testing.md) and
[validation commands](README.md#validation): prefer integration and E2E tests,
and add a test only for a named behavior or failure risk. For native builds and
interaction tests, follow the [native validation guide](docs/agents/native-validation.md).
The clients target iOS, iPadOS and macOS 27. Report a check you could not run
as deferred.

## Deliver

- Every PR carries proof: the checks you ran and what they showed, published as
  [PR delivery](docs/agents/pull-request-babysitting.md#implementer-pr-delivery) describes.
- Update the owning guide when behavior, limits or procedures change. Put
  routine test results in the PR, not a running log in the guide.
- Add a changeset for runtime behavior or exported API/type changes.
- Track work in [GitHub Issues](docs/agents/issue-tracker.md) with the
  [triage labels](docs/agents/issue-tracker.md#triage-labels).
- An implementation request authorizes commit, push, PR delivery and monitoring
  within its explicit limits. Follow the
  [repository policy](docs/agents/pull-request-babysitting.md) for PR delivery and babysitting.
