# Issue tracker: GitHub

Issues and PRDs live in GitHub Issues for `unwired-dev/product`; manage them with `gh`.

Put triage questions on the issue, not the PR.

When publishing tickets, use native GitHub blocking dependencies where available,
falling back to a "Blocked by" reference in the issue body.

Size tickets by [deliverable outcome](implementation-review.md#pr-scope).
Capture related failure cases as acceptance criteria, not one ticket per test.
For a mostly delivered parent, compare merged work and open PRs with the
remaining criteria. If only a device check or owner decision remains, name it
and update readiness rather than creating another synthetic test ticket.

## Triage labels

Use the repository's existing labels:

| GitHub label       | Meaning                                                         |
| ------------------ | --------------------------------------------------------------- |
| `ready-for-agent`  | Ready for an agent                                              |
| `ready-for-human`  | Ready for a human                                               |
| `ready-for-test`   | Merged; awaiting a person testing a released build              |
| `human needed`     | A person must act before the PR merges or the issue completes   |
| `priority: high`   | Work first: core mail reliability, safety, foundations, release |
| `priority: medium` | Planned feature or improvement                                  |
| `priority: low`    | Deferred expansion, optional experiment or maintenance          |
| `wontfix`          | Will not be actioned                                            |
| `in progress`      | Claimed by active work                                          |

When only human work remains, replace `ready-for-agent` with `ready-for-human`,
or with `ready-for-test` when only testing a released build, such as a TestFlight
one, remains. Comment what remains, including what to test.

Apply only labels `gh label list --repo unwired-dev/product` shows; explain
missing information or blockers in the issue.

## Ownership and closure

The claim script protects one issue number at a time. Claim every open
sub-issue whose work the PR implements, including nested work, even when the
request names only the parent. Also claim the parent if implementing criteria
of its own. Leave a tracking-only parent unclaimed; the script posts progress
there. Check ancestors for overlapping claims and open PRs before claiming
and again before editing. A sibling working on separate criteria can continue.

Claim an issue with `scripts/issue-claim claim <issue>` when implementation
starts, and release it with `scripts/issue-claim release <issue> --outcome <outcome>`
when that work ends, delivered or not. Skip issues claimed by other work unless
asked to take one over (`--takeover`). Of two claims made at once, the later
withdraws and fails unless it is `--parallel`; rerun a parallel claim with
`--parallel` too. Without `--takeover`, a claim retires an unlabelled earlier
claim only once that claim is 10 minutes old. A retirement or takeover names
the claim comment it read, so a claim its owner posts afterwards stays.

Use `Closes #<number>` for each issue fully resolved by the PR. Include
`Closes #<parent>` when the PR satisfies every remaining parent criterion,
explicitly closes every still-open child and has all required sign-offs
recorded. Otherwise use `Refs #<parent>`. Recheck before handoff: only closing
references keep the issue out of `scripts/next-issue` while the PR is open.
