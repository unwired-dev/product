import { v } from 'convex/values';

export const reportingStateValidator = v.union(
  v.object({ kind: v.literal('enabled') }),
  v.object({ kind: v.literal('disabled') }),
  // Absent on deletions requested before the grace window was recorded.
  v.object({ kind: v.literal('pending'), requestedAt: v.optional(v.number()) }),
  v.object({ kind: v.literal('verifying'), personUuid: v.string() }),
  v.object({ kind: v.literal('complete') }),
);
