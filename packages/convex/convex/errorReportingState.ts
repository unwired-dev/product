import type { Infer } from 'convex/values';

import { v } from 'convex/values';

import type { Doc, Id } from './_generated/dataModel.js';
import type { MutationCtx, QueryCtx } from './_generated/server.js';

import { internal } from './_generated/api.js';
import { internalMutation, internalQuery } from './_generated/server.js';
import { reportingStateValidator } from './errorReportingModel.js';

const proof = {
  installationId: v.string(),
  credentialDigest: v.string(),
  generation: v.number(),
};
const operation = v.union(
  v.literal('enable'),
  v.literal('revoke'),
  v.literal('delete'),
  v.literal('status'),
  v.literal('capture'),
);

// Both digests have a fixed length; do not return early for a differing byte.
function sameDigest(left: string, right: string): boolean {
  let difference = Math.abs(left.length - right.length);
  for (let index = 0; index < 64; index += 1) {
    difference += Math.abs(
      (left.codePointAt(index) ?? 0) - (right.codePointAt(index) ?? 0),
    );
  }
  return difference === 0;
}

async function installation(ctx: MutationCtx, installationId: string) {
  return ctx.db
    .query('errorReportingInstallations')
    .withIndex('by_installationId', (q) =>
      q.eq('installationId', installationId),
    )
    .unique();
}

// Longer than Convex's 30-minute action limit, so an expired lease's request has ended.
const leaseMs = 31 * 60_000;
const live = (lease: Doc<'errorReportingDeliveries'>, now: number) =>
  (lease.expiresAt ?? lease._creationTime + leaseMs) > now;

// A capture claims a lease only when none is live, so an installation has at most one.
function leases(ctx: QueryCtx, installationId: string) {
  return ctx.db
    .query('errorReportingDeliveries')
    .withIndex('by_installationId', (q) =>
      q.eq('installationId', installationId),
    )
    .take(10);
}

// Clears expired leases and reports whether a live one remains.
async function liveDelivery(ctx: MutationCtx, installationId: string) {
  const now = Date.now();
  const all = await leases(ctx, installationId);
  const expired = all.filter((lease) => !live(lease, now));
  await Promise.all(
    expired.map((lease) =>
      ctx.db.delete('errorReportingDeliveries', lease._id),
    ),
  );
  return expired.length < all.length;
}

async function claimCapture(
  ctx: MutationCtx,
  record: Doc<'errorReportingInstallations'>,
  generation: number,
) {
  if (record.state.kind !== 'enabled' || generation !== record.generation) {
    return { status: 409, state: record.state };
  }
  if (await liveDelivery(ctx, record.installationId)) {
    return { status: 429, state: record.state };
  }
  const leaseId = await ctx.db.insert('errorReportingDeliveries', {
    installationId: record.installationId,
    expiresAt: Date.now() + leaseMs,
  });
  await ctx.db.patch('errorReportingInstallations', record._id, {
    deliveryAttempted: true,
  });
  return { status: 200, state: record.state, leaseId };
}

function initialState(command: 'enable' | 'revoke' | 'delete') {
  if (command === 'enable') {
    return { kind: 'enabled' as const };
  }
  return command === 'delete'
    ? { kind: 'complete' as const }
    : { kind: 'disabled' as const };
}

interface ControlArgs {
  installationId: string;
  credentialDigest: string;
  generation: number;
  operation: Infer<typeof operation>;
}
type Installation = Doc<'errorReportingInstallations'>;
interface ControlResult {
  status: number;
  state: Installation['state'];
  leaseId?: Id<'errorReportingDeliveries'>;
}
interface ControlContext {
  ctx: MutationCtx;
  record: Installation;
  args: ControlArgs;
}
const deleting = (record: Installation) =>
  !['enabled', 'disabled'].includes(record.state.kind);

async function createInstallation(ctx: MutationCtx, args: ControlArgs) {
  if (args.operation === 'capture' || args.operation === 'status') {
    return null;
  }
  const id = await ctx.db.insert('errorReportingInstallations', {
    installationId: args.installationId,
    credentialDigest: args.credentialDigest,
    generation: args.generation,
    deliveryAttempted: false,
    state: initialState(args.operation),
  });
  return ctx.db.get('errorReportingInstallations', id);
}

function enableRefused(record: Installation, generation: number) {
  return (
    deleting(record) ||
    (record.state.kind === 'disabled' && generation === record.generation)
  );
}

async function enable({
  ctx,
  record,
  args,
}: ControlContext): Promise<ControlResult> {
  if (enableRefused(record, args.generation)) {
    return { status: 409, state: record.state };
  }
  await ctx.db.patch('errorReportingInstallations', record._id, {
    state: { kind: 'enabled' },
    generation: args.generation,
  });
  return { status: 200, state: { kind: 'enabled' } };
}

async function revoke({
  ctx,
  record,
  args,
}: ControlContext): Promise<ControlResult> {
  if (deleting(record)) {
    return { status: 200, state: record.state };
  }
  await ctx.db.patch('errorReportingInstallations', record._id, {
    generation: args.generation,
    state: { kind: 'disabled' },
  });
  return { status: 200, state: { kind: 'disabled' } };
}

async function deleteReports({
  ctx,
  record,
  args,
}: ControlContext): Promise<ControlResult> {
  if (deleting(record)) {
    return { status: 200, state: record.state };
  }
  const state = record.deliveryAttempted
    ? { kind: 'pending' as const }
    : { kind: 'complete' as const };
  await ctx.db.patch('errorReportingInstallations', record._id, {
    generation: args.generation,
    state,
  });
  if (state.kind === 'pending') {
    await ctx.scheduler.runAfter(5000, internal.errorReporting.pollDeletion, {
      installationId: args.installationId,
      verifying: false,
    });
  }
  return { status: 200, state };
}

const commands = {
  enable,
  revoke,
  delete: deleteReports,
  capture: ({ ctx, record, args }: ControlContext) =>
    claimCapture(ctx, record, args.generation),
  status: ({ record }: ControlContext): ControlResult => ({
    status: 200,
    state: record.state,
  }),
};

function authenticated(
  record: Installation | null,
  digest: string,
): record is Installation {
  return record !== null && sameDigest(record.credentialDigest, digest);
}

export const control = internalMutation({
  args: { ...proof, operation },
  returns: v.object({
    status: v.number(),
    state: reportingStateValidator,
    leaseId: v.optional(v.id('errorReportingDeliveries')),
  }),
  handler: async (ctx, args): Promise<ControlResult> => {
    const record =
      (await installation(ctx, args.installationId)) ??
      (await createInstallation(ctx, args));
    if (!authenticated(record, args.credentialDigest)) {
      return { status: 403, state: { kind: 'disabled' } };
    }
    if (args.generation < record.generation) {
      return { status: 409, state: record.state };
    }
    return commands[args.operation]({ ctx, record, args });
  },
});

export const releaseDelivery = internalMutation({
  args: { leaseId: v.id('errorReportingDeliveries') },
  returns: v.null(),
  handler: async (ctx, args) => {
    // Gone when it expired and a later capture or deletion poll cleared it.
    if ((await ctx.db.get('errorReportingDeliveries', args.leaseId)) !== null) {
      await ctx.db.delete('errorReportingDeliveries', args.leaseId);
    }
    return null;
  },
});

export const deletionState = internalQuery({
  args: { installationId: v.string(), now: v.number() },
  returns: v.object({ state: reportingStateValidator, active: v.boolean() }),
  handler: async (ctx, args) => {
    const record = await ctx.db
      .query('errorReportingInstallations')
      .withIndex('by_installationId', (q) =>
        q.eq('installationId', args.installationId),
      )
      .unique();
    const all = await leases(ctx, args.installationId);
    return {
      state: record?.state ?? { kind: 'disabled' as const },
      active: all.some((lease) => live(lease, args.now)),
    };
  },
});

interface DeletionUpdate {
  personUuid?: string;
  complete?: boolean;
}
const deletionTransitions: Partial<
  Record<
    Installation['state']['kind'],
    (update: DeletionUpdate) => Installation['state'] | undefined
  >
> = {
  verifying: (update) =>
    update.complete === true ? { kind: 'complete' } : undefined,
  pending: (update) =>
    update.personUuid === undefined
      ? undefined
      : { kind: 'verifying', personUuid: update.personUuid },
};

export const advanceDeletion = internalMutation({
  args: {
    installationId: v.string(),
    personUuid: v.optional(v.string()),
    complete: v.optional(v.boolean()),
  },
  returns: v.null(),
  handler: async (ctx, args) => {
    const record = await installation(ctx, args.installationId);
    if (record === null) {
      return null;
    }
    const state = deletionTransitions[record.state.kind]?.(args);
    if (state !== undefined) {
      await ctx.db.patch('errorReportingInstallations', record._id, { state });
    }
    // Verification runs in the background even when a status request found the
    // profile after pending polls stopped.
    if (state?.kind === 'verifying') {
      await ctx.scheduler.runAfter(
        60_000,
        internal.errorReporting.pollDeletion,
        { installationId: args.installationId, verifying: true },
      );
    }
    return null;
  },
});

// Polls back off from a minute to an hour. Without a vendor profile, background
// polling stops after about a day; deletion stays pending and status requests
// still advance it, because an absent profile never proves reports were deleted.
const pendingPolls = 30;

// The pending chain ends when deletion leaves pending: advanceDeletion starts
// the verifying chain. A chain scheduled before chains were marked continues.
function continues(
  kind: Installation['state']['kind'] | undefined,
  verifying: boolean | undefined,
  attempt: number,
) {
  if (kind === 'verifying') {
    return verifying !== false;
  }
  return kind === 'pending' && verifying !== true && attempt < pendingPolls;
}

export const rescheduleDeletion = internalMutation({
  args: {
    installationId: v.string(),
    attempt: v.optional(v.number()),
    verifying: v.optional(v.boolean()),
  },
  returns: v.null(),
  handler: async (ctx, args) => {
    const record = await installation(ctx, args.installationId);
    await liveDelivery(ctx, args.installationId);
    const attempt = args.attempt ?? 0;
    const kind = record?.state.kind;
    if (continues(kind, args.verifying, attempt)) {
      await ctx.scheduler.runAfter(
        Math.min(60_000 * 2 ** attempt, 3_600_000),
        internal.errorReporting.pollDeletion,
        {
          installationId: args.installationId,
          attempt: attempt + 1,
          verifying: kind === 'verifying',
        },
      );
    }
    return null;
  },
});

// One project-wide health attempt per hour, including failed vendor requests.
export const scheduleServiceHealth = internalMutation({
  args: {},
  returns: v.null(),
  handler: async (ctx) => {
    const now = Date.now();
    const previous = await ctx.db.query('errorReportingServiceHealth').unique();
    if (previous !== null && now - previous.scheduledAt < 3_600_000) {
      return null;
    }
    await (previous === null
      ? ctx.db.insert('errorReportingServiceHealth', { scheduledAt: now })
      : ctx.db.patch('errorReportingServiceHealth', previous._id, {
          scheduledAt: now,
        }));
    await ctx.scheduler.runAfter(
      0,
      internal.errorReporting.captureServiceHealth,
      {},
    );
    return null;
  },
});
