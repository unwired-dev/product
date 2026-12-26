/// <reference types="vite/client" />

import { generateKeyPairSync } from 'node:crypto';

import { convexTest } from 'convex-test';

import type { Doc, Id } from '../convex/_generated/dataModel.js';
import type { WriterCtx } from './devices.js';

import { api, internal } from '../convex/_generated/api.js';
import schema from '../convex/schema.js';
import {
  apnsToken,
  appleIdentity,
  connectTrusted,
  deviceEncryptionPublicKey,
  encryptedPayload,
  fakeTimers,
  recoveryVerifier,
  storeRevocation,
  stubEnvs,
} from './devices.js';

const modules = import.meta.glob('../convex/**/*.ts');
const apnsPrivateKeyPem = generateKeyPairSync('ec', { namedCurve: 'P-256' })
  .privateKey.export({ format: 'pem', type: 'pkcs8' })
  .toString();

const apnsResponse = vi.hoisted(() => ({ body: '', status: 500 }));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- This partial transport fake exercises an individual APNs rejection.
vi.mock('node:http2', async () => {
  const { EventEmitter } = await import('node:events');

  return {
    connect: () =>
      // oxlint-disable-next-line unicorn/prefer-event-target -- the production client is an EventEmitter.
      Object.assign(new EventEmitter(), {
        close() {
          return undefined;
        },
        request() {
          // oxlint-disable-next-line unicorn/prefer-event-target -- node:events.once requires EventEmitter semantics.
          const request = Object.assign(new EventEmitter(), {
            close() {
              return undefined;
            },
            end() {
              queueMicrotask(() => {
                request.emit('response', { ':status': apnsResponse.status });
                setImmediate(() => {
                  if (apnsResponse.body.length > 0) {
                    request.emit('data', apnsResponse.body);
                  }
                  request.emit('end');
                });
              });
            },
            setEncoding() {
              return undefined;
            },
          });
          return request;
        },
      }),
  };
});

function requireValue<Value>(value: Value | null | undefined): Value {
  if (value === null || value === undefined) {
    throw new Error('Scheduled Send fixture missing');
  }
  return value;
}

function claimedGeneration(
  claim: Readonly<{ generation?: number; status: string }>,
): number {
  if (claim.status !== 'claimed' || claim.generation === undefined) {
    throw new Error('Scheduled Send claim missing');
  }
  return claim.generation;
}

function claimedExpiry(
  claim: Readonly<{ expiresAt?: number; status: string }>,
): number {
  if (claim.status !== 'claimed' || claim.expiresAt === undefined) {
    throw new Error('Scheduled Send claim expiry missing');
  }
  return claim.expiresAt;
}

function acquiredEditGeneration(
  edit: Readonly<{ generation?: number; status: string }>,
): number {
  if (edit.status !== 'acquired' || edit.generation === undefined) {
    throw new Error('Scheduled Send edit lease missing');
  }
  return edit.generation;
}

async function fixture() {
  const t = convexTest(schema, modules);
  const asUser = t.withIdentity(appleIdentity);
  const device = await connectTrusted(t, asUser, {
    deviceIdentifier: 'origin-device',
    platform: 'ios',
  });
  await asUser.mutation(api.productSync.initialize, {
    deviceEncryptionPublicKey: deviceEncryptionPublicKey('initializing-device'),
    recoveryVerifier,
    encryptedPayload: { ...encryptedPayload, schemaVersion: 3 },
    trustedDeviceId: device.trustedDeviceId,
  });
  const payload = await asUser.mutation(
    api.productSync.putEncryptedPayloadIfUnchanged,
    {
      encryptedPayload,
      expectedUpdatedAt: undefined,
      payloadIdentifier: 'scheduled-send.v1.schedule-001',
      trustedDeviceId: device.trustedDeviceId,
    },
  );
  return { asUser, device, payload, t };
}

const minute = 60 * 1000;
const day = 24 * 60 * minute;

// Admits a Scheduled Send, then reschedules the same payload to each further due time.
async function admitAndReschedule([firstDueIn, ...dueIns]: readonly number[]) {
  const { asUser, device, payload, t } = await fixture();
  const { trustedDeviceId } = device;
  const schedule = { scheduleId: 'schedule-001', trustedDeviceId };
  const admission = (dueIn: number, revision: number) => ({
    ...schedule,
    deadlineAt: Date.now() + dueIn + day,
    dueAt: Date.now() + dueIn,
    encryptedPayloadIdentifier: payload.payloadIdentifier,
    encryptedPayloadUpdatedAt: payload.updatedAt,
    revision,
  });
  const admissions = [admission(requireValue(firstDueIn), 1)];
  await asUser.mutation(api.scheduledSend.admit, admissions[0]!);
  for (const dueIn of dueIns) {
    const expectedRevision = admissions.length;
    const edit = await asUser.mutation(api.scheduledSend.beginEdit, {
      ...schedule,
      revision: expectedRevision,
    });
    const next = admission(dueIn, expectedRevision + 1);
    await asUser.mutation(api.scheduledSend.reschedule, {
      ...next,
      editGeneration: acquiredEditGeneration(edit),
      expectedRevision,
    });
    admissions.push(next);
  }
  return {
    admissions,
    asUser,
    cancel: async () =>
      asUser.mutation(api.scheduledSend.cancel, {
        ...schedule,
        revision: admissions.length,
      }),
    t,
  };
}

async function claimFixture() {
  const base = await fixture();
  const secondDevice = await connectTrusted(base.t, base.asUser, {
    deviceIdentifier: 'second-device',
    platform: 'macos',
  });
  const originAuthorization = await base.asUser.mutation(
    api.scheduledSend.registerDeliveryCapability,
    {
      capabilityVersion: 1,
      trustedDeviceId: base.device.trustedDeviceId,
    },
  );
  const secondAuthorization = await base.asUser.mutation(
    api.scheduledSend.registerDeliveryCapability,
    {
      capabilityVersion: 1,
      trustedDeviceId: secondDevice.trustedDeviceId,
    },
  );
  const dueAt = Date.now() + 2 * 60 * 1000;
  await base.asUser.mutation(api.scheduledSend.admit, {
    deadlineAt: dueAt + 24 * 60 * 60 * 1000,
    dueAt,
    encryptedPayloadIdentifier: base.payload.payloadIdentifier,
    encryptedPayloadUpdatedAt: base.payload.updatedAt,
    revision: 1,
    scheduleId: 'schedule-001',
    trustedDeviceId: base.device.trustedDeviceId,
  });
  const schedule = await base.t.run(async (ctx) => {
    const stored = await ctx.db
      .query('scheduledSends')
      .withIndex('by_productAccountId_and_scheduleId', (q) =>
        q
          .eq('productAccountId', base.device.productAccountId)
          .eq('scheduleId', 'schedule-001'),
      )
      .unique();
    const schedule = requireValue(stored);
    await ctx.db.patch('scheduledSends', schedule._id, {
      deadlineAt: Date.now() + 24 * 60 * 60 * 1000,
      dueAt: Date.now() - 1,
    });
    return schedule;
  });
  return {
    ...base,
    originAuthorization,
    originClaim: claimArgs(
      originAuthorization.authorization,
      base.device.trustedDeviceId,
    ),
    schedule,
    secondClaim: claimArgs(
      secondAuthorization.authorization,
      secondDevice.trustedDeviceId,
    ),
    secondDevice,
  };
}

function stubApnsEnvironment(privateKey = apnsPrivateKeyPem): void {
  stubEnvs({
    APNS_KEY_ID: 'key-id',
    APNS_TEAM_ID: 'team-id',
    APNS_PRIVATE_KEY: privateKey,
    APNS_TOPIC: 'dev.unwired.mail',
  });
}

async function makeDue(
  fixture: Awaited<ReturnType<typeof claimFixture>>,
): Promise<void> {
  await fixture.t.run(async (ctx) => {
    await ctx.db.patch('scheduledSends', fixture.schedule._id, {
      dueAt: Date.now() - 1,
    });
  });
}

// The second device edits the schedule and replaces its encrypted payload.
async function editWithReplacementPayload(
  fixture: Awaited<ReturnType<typeof claimFixture>>,
) {
  const { trustedDeviceId } = fixture.secondDevice;
  const edit = await fixture.asUser.mutation(api.scheduledSend.beginEdit, {
    revision: 1,
    scheduleId: 'schedule-001',
    trustedDeviceId,
  });
  const replacementPayload = await fixture.asUser.mutation(
    api.productSync.putEncryptedPayloadIfUnchanged,
    {
      encryptedPayload: {
        ...encryptedPayload,
        ciphertextBase64: 'cmVwbGFjZWQ',
      },
      expectedUpdatedAt: fixture.payload.updatedAt,
      payloadIdentifier: fixture.payload.payloadIdentifier,
      trustedDeviceId,
    },
  );
  return { editGeneration: acquiredEditGeneration(edit), replacementPayload };
}

function claimArgs(
  authorization: string,
  trustedDeviceId: Id<'trustedDevices'>,
) {
  return {
    revision: 1,
    scheduleId: 'schedule-001',
    scheduledDeliveryAuthorization: authorization,
    trustedDeviceId,
  };
}

describe('scheduled Send admission', () => {
  it('admits only after the exact encrypted payload revision exists', async () => {
    expect.assertions(4);
    const { asUser, device, payload, t } = await fixture();
    const dueAt = Date.now() + 2 * 60 * 1000;

    const admission = await asUser.mutation(api.scheduledSend.admit, {
      deadlineAt: dueAt + 24 * 60 * 60 * 1000,
      dueAt,
      encryptedPayloadIdentifier: payload.payloadIdentifier,
      encryptedPayloadUpdatedAt: payload.updatedAt,
      revision: 1,
      scheduleId: 'schedule-001',
      trustedDeviceId: device.trustedDeviceId,
    });
    const stored = await t.run(async (ctx) =>
      ctx.db
        .query('scheduledSends')
        .withIndex('by_productAccountId_and_scheduleId', (q) =>
          q
            .eq('productAccountId', device.productAccountId)
            .eq('scheduleId', 'schedule-001'),
        )
        .unique(),
    );

    expect(admission).toMatchObject({
      encryptedPayloadUpdatedAt: payload.updatedAt,
      revision: 1,
      scheduleId: 'schedule-001',
    });
    expect(stored?.state).toBe('active');
    expect(stored?.trustedDeviceId).toBe(device.trustedDeviceId);
    expect(Object.keys(stored!).toSorted()).toStrictEqual([
      '_creationTime',
      '_id',
      'deadlineAt',
      'dueAt',
      'encryptedPayloadIdentifier',
      'encryptedPayloadUpdatedAt',
      'latestDueAt',
      'productAccountId',
      'revision',
      'scheduleId',
      'scheduledFunctionId',
      'state',
      'trustedDeviceId',
      'updatedAt',
    ]);
  });

  it('rejects a payload revision the backend did not acknowledge', async () => {
    expect.assertions(1);
    const { asUser, device, payload } = await fixture();
    const dueAt = Date.now() + 2 * 60 * 1000;

    await expect(
      asUser.mutation(api.scheduledSend.admit, {
        deadlineAt: dueAt + 24 * 60 * 60 * 1000,
        dueAt,
        encryptedPayloadIdentifier: payload.payloadIdentifier,
        encryptedPayloadUpdatedAt: payload.updatedAt + 1,
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).rejects.toThrow('Exact encrypted Scheduled Send payload required');
  });

  it('is idempotent for one opaque identity and revision', async () => {
    expect.assertions(1);
    const { asUser, device, payload } = await fixture();
    const dueAt = Date.now() + 2 * 60 * 1000;
    const args = {
      deadlineAt: dueAt + 24 * 60 * 60 * 1000,
      dueAt,
      encryptedPayloadIdentifier: payload.payloadIdentifier,
      encryptedPayloadUpdatedAt: payload.updatedAt,
      revision: 1,
      scheduleId: 'schedule-001',
      trustedDeviceId: device.trustedDeviceId,
    };

    const first = await asUser.mutation(api.scheduledSend.admit, args);
    const repeated = await asUser.mutation(api.scheduledSend.admit, args);

    expect(repeated).toStrictEqual(first);
  });

  it.each([
    ['at its first due time', [2 * day]],
    ['rescheduled earlier', [10 * day, 10 * minute]],
    [
      'rescheduled later and earlier again',
      [2 * day, 10 * day, 3 * day, 10 * minute],
    ],
  ])(
    'refuses every repeated admission of a Scheduled Send cancelled %s and then deletes the record',
    async (_case, dueIns) => {
      expect.hasAssertions();
      fakeTimers();
      const { admissions, asUser, cancel, t } =
        await admitAndReschedule(dueIns);
      await expect(cancel()).resolves.toBe(true);

      const lastDueAt = Math.max(...admissions.map(({ dueAt }) => dueAt));
      for (const now of [Date.now() + day + minute, lastDueAt - 2 * minute]) {
        vi.advanceTimersByTime(now - Date.now());
        await t.finishInProgressScheduledFunctions();
        for (const admission of admissions) {
          await expect(
            asUser.mutation(api.scheduledSend.admit, admission),
          ).rejects.toThrow('Scheduled Send admission');
        }
      }
      await t.finishAllScheduledFunctions(vi.runAllTimers);
      await expect(
        t.run((ctx) => ctx.db.query('scheduledSends').collect()),
      ).resolves.toStrictEqual([]);
      // By then the due times themselves refuse the repeated admissions.
      for (const admission of admissions) {
        await expect(
          asUser.mutation(api.scheduledSend.admit, admission),
        ).rejects.toThrow('Invalid Scheduled Send admission');
      }
    },
  );

  it.each([
    [
      'never rescheduled',
      [2 * day],
      ({ dueAt }: Doc<'scheduledSends'>) => dueAt,
    ],
    // Its earlier due times are unknown, and none can be more than a year ahead.
    [
      'rescheduled',
      [10 * day, 10 * minute],
      ({ updatedAt }: Doc<'scheduledSends'>) => updatedAt + 365 * day,
    ],
  ] as const)(
    'keeps a cancelled record stored without its latest due time and %s until no admission is valid',
    async (_case, dueIns, keptUntil) => {
      expect.assertions(1);
      fakeTimers();
      const { cancel, t } = await admitAndReschedule(dueIns);
      const stored = await t.run(async (ctx) => {
        const schedule = requireValue(
          await ctx.db.query('scheduledSends').unique(),
        );
        await ctx.db.patch('scheduledSends', schedule._id, {
          latestDueAt: undefined,
        });
        return schedule;
      });
      await cancel();

      const deletions = await t.run(async (ctx) => {
        const jobs = await ctx.db.system
          .query('_scheduled_functions')
          .collect();
        return jobs
          .filter(({ name }) => name === 'scheduledSend:deleteCancelled')
          .map(({ scheduledTime }) => scheduledTime);
      });
      expect(deletions).toStrictEqual([keptUntil(stored)]);
    },
  );

  it('moves a delivery that missed the 24-hour start deadline to Needs Attention', async () => {
    expect.assertions(2);
    const { asUser, device, schedule, t } = await claimFixture();
    await t.run(async (ctx) => {
      await ctx.db.patch('scheduledSends', schedule._id, {
        deadlineAt: Date.now() - 1,
        dueAt: Date.now() - 2,
      });
    });

    const recipient = await t.mutation(internal.scheduledSend.claimWakeup, {
      cursor: null,
      remainingDeviceCount: 100,
      revision: 1,
      scheduleDocumentId: schedule._id,
    });
    const status = await asUser.query(api.scheduledSend.status, {
      scheduleId: 'schedule-001',
      trustedDeviceId: device.trustedDeviceId,
    });

    expect(recipient).toStrictEqual({
      inspectedDeviceCount: 0,
      nextCursor: null,
      recipients: [],
    });
    expect(status?.state).toBe('needs-attention');
  });

  it('persists a retry after a batch-level wakeup failure', async () => {
    expect.assertions(3);
    const { asUser, device, schedule, t } = await claimFixture();
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('scheduled-send-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    stubApnsEnvironment('invalid-private-key');
    await t.action(internal.apns.deliverScheduledSendWakeup, {
      revision: 1,
      scheduleDocumentId: schedule._id,
    });
    const retried = await t.run(async (ctx) =>
      ctx.db.get('scheduledSends', schedule._id),
    );

    expect(retried?.state).toBe('active');
    expect(retried?.scheduledFunctionId).toBeDefined();
    expect(retried?.scheduledFunctionId).not.toBe(schedule.scheduledFunctionId);
  });

  it('persists a retry and reports at error level when every APNs delivery rejects', async () => {
    expect.assertions(4);
    // Convex records console.error output at error level, which alerts depend on.
    const errors = vi.spyOn(console, 'error').mockReturnValue();
    const { asUser, device, schedule, t } = await claimFixture();
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('scheduled-send-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    stubApnsEnvironment();
    try {
      await t.action(internal.apns.deliverScheduledSendWakeup, {
        revision: 1,
        scheduleDocumentId: schedule._id,
      });
      const retried = await t.run(async (ctx) =>
        ctx.db.get('scheduledSends', schedule._id),
      );

      expect(retried?.state).toBe('active');
      expect(retried?.scheduledFunctionId).toBeDefined();
      expect(retried?.scheduledFunctionId).not.toBe(
        schedule.scheduledFunctionId,
      );
      expect(errors.mock.calls.flat()).toContain(
        'APNs wakeup delivery failed:',
      );
    } finally {
      errors.mockRestore();
    }
  });

  it.each([
    {
      apnsToken: undefined,
      reason: 'BadDeviceToken',
      retried: false,
    },
    {
      apnsToken: apnsToken('scheduled-send-token'),
      reason: 'IdleTimeout',
      retried: true,
    },
  ])(
    'retries a wakeup refused with APNs 400 $reason only while the token may still be valid',
    async (rejection) => {
      expect.assertions(3);
      const errors = vi.spyOn(console, 'error').mockReturnValue();
      const { asUser, device, schedule, t } = await claimFixture();
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('scheduled-send-token'),
        trustedDeviceId: device.trustedDeviceId,
      });
      stubApnsEnvironment();
      apnsResponse.body = JSON.stringify({ reason: rejection.reason });
      apnsResponse.status = 400;
      try {
        await t.action(internal.apns.deliverScheduledSendWakeup, {
          revision: 1,
          scheduleDocumentId: schedule._id,
        });
        const [attempted, rejectedDevice] = await t.run(async (ctx) =>
          Promise.all([
            ctx.db.get('scheduledSends', schedule._id),
            ctx.db.get('trustedDevices', device.trustedDeviceId),
          ]),
        );

        expect(attempted?.state).toBe('active');
        expect(attempted?.scheduledFunctionId !== undefined).toBe(
          rejection.retried,
        );
        expect(rejectedDevice?.apnsToken).toBe(rejection.apnsToken);
      } finally {
        apnsResponse.body = '';
        apnsResponse.status = 500;
        errors.mockRestore();
      }
    },
  );

  it('stops wakeup pagination at the requested device limit', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    await fixture.asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('origin-token'),
      trustedDeviceId: fixture.device.trustedDeviceId,
    });
    await fixture.asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('second-token'),
      trustedDeviceId: fixture.secondDevice.trustedDeviceId,
    });

    const page = await fixture.t.mutation(internal.scheduledSend.claimWakeup, {
      cursor: null,
      remainingDeviceCount: 1,
      revision: 1,
      scheduleDocumentId: fixture.schedule._id,
    });

    expect(page.inspectedDeviceCount).toBe(1);
    expect(page.nextCursor).toBeNull();
    expect(page.recipients).toHaveLength(1);
  });

  it('uses the deadline for a retry during the final minute', async () => {
    expect.assertions(3);
    const { schedule, t } = await claimFixture();
    const deadlineAt = Date.now() + 30_000;
    await t.run(async (ctx) => {
      await ctx.db.patch('scheduledSends', schedule._id, {
        deadlineAt,
        scheduledFunctionId: undefined,
      });
    });

    const persisted = await t.mutation(internal.scheduledSend.retryWakeup, {
      revision: 1,
      scheduleDocumentId: schedule._id,
    });
    const { retried, retry } = await t.run(async (ctx) => {
      const retried = requireValue(
        await ctx.db.get('scheduledSends', schedule._id),
      );
      return {
        retried,
        retry: await ctx.db.system.get(
          '_scheduled_functions',
          retried.scheduledFunctionId!,
        ),
      };
    });

    expect(persisted).toBe(true);
    expect(retried.state).toBe('active');
    expect(retry?.scheduledTime).toBe(deadlineAt);
  });
});

describe('scheduled Send cross-device claims', () => {
  it('allows exactly one compatible device to claim the current due revision', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();

    const claims = await Promise.all([
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ]);
    const winners = claims.filter((claim) => claim.status === 'claimed');
    const losers = claims.filter((claim) => claim.status === 'unavailable');

    expect(winners).toHaveLength(1);
    expect(losers).toHaveLength(1);
    expect(winners[0]).toMatchObject({ generation: 1, phase: 'pre-handoff' });
  });

  it('rejects early and stale-revision claims using backend time', async () => {
    expect.assertions(2);
    const fixture = await claimFixture();
    await fixture.t.run(async (ctx) => {
      await ctx.db.patch('scheduledSends', fixture.schedule._id, {
        dueAt: Date.now() + 60_000,
      });
    });

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await makeDue(fixture);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, {
        ...fixture.originClaim,
        revision: 2,
      }),
    ).resolves.toStrictEqual({ status: 'unavailable' });
  });

  it('refuses a claim after the delivery deadline', async () => {
    expect.assertions(2);
    const fixture = await claimFixture();
    await fixture.t.run(async (ctx) => {
      await ctx.db.patch('scheduledSends', fixture.schedule._id, {
        deadlineAt: Date.now() - 1,
      });
    });

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.asUser.query(api.scheduledSend.status, {
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).resolves.toMatchObject({ state: 'needs-attention' });
  });

  it('invalidates a pre-handoff claim when its authorization rotates and permits failover', async () => {
    expect.assertions(4);
    const fixture = await claimFixture();
    const firstClaim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );
    const rotated = await fixture.asUser.mutation(
      api.scheduledSend.registerDeliveryCapability,
      {
        capabilityVersion: 1,
        trustedDeviceId: fixture.device.trustedDeviceId,
      },
    );

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).rejects.toThrow('Scheduled Delivery Authorization required');
    expect(rotated.generation).toBe(fixture.originAuthorization.generation + 1);
    const failover = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.secondClaim,
    );
    expect(firstClaim).toMatchObject({ generation: 1, status: 'claimed' });
    expect(failover).toMatchObject({ generation: 2, status: 'claimed' });
  });

  it('revalidates a pre-handoff claim as unavailable once it expires', async () => {
    expect.assertions(2);
    fakeTimers();
    const fixture = await claimFixture();
    const claim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );
    const revalidation = {
      ...fixture.originClaim,
      claimGeneration: claimedGeneration(claim),
    };

    await expect(
      fixture.t.mutation(api.scheduledSend.revalidateClaim, revalidation),
    ).resolves.toMatchObject({ phase: 'pre-handoff', status: 'claimed' });
    vi.setSystemTime(claimedExpiry(claim));
    await expect(
      fixture.t.mutation(api.scheduledSend.revalidateClaim, revalidation),
    ).resolves.toStrictEqual({ status: 'unavailable' });
  });

  it('lets another device take over a pre-handoff claim once it expires', async () => {
    expect.assertions(2);
    fakeTimers();
    const fixture = await claimFixture();
    const claim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    vi.setSystemTime(claimedExpiry(claim));
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toMatchObject({ generation: 2, status: 'claimed' });
  });

  it('keeps provider handoff fenced across rotation, cancellation, and takeover', async () => {
    expect.assertions(5);
    const fixture = await claimFixture();
    const claim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );
    const generation = claimedGeneration(claim);
    const advanced = await fixture.asUser.mutation(
      api.scheduledSend.advanceClaimToHandoff,
      {
        ...fixture.originClaim,
        claimGeneration: generation,
      },
    );
    await fixture.asUser.mutation(
      api.scheduledSend.registerDeliveryCapability,
      {
        capabilityVersion: 1,
        trustedDeviceId: fixture.device.trustedDeviceId,
      },
    );

    expect(advanced).toBe(true);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.cancel, {
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.releaseClaim, {
        ...fixture.secondClaim,
        claimGeneration: generation,
      }),
    ).resolves.toBe(false);
    const status = await fixture.asUser.query(api.scheduledSend.status, {
      scheduleId: 'schedule-001',
      trustedDeviceId: fixture.secondDevice.trustedDeviceId,
    });
    expect(status?.claimPhase).toBe('handing-off');
  });

  it('lets revision-fenced cancellation win before provider handoff', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    await fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim);

    await expect(
      fixture.asUser.mutation(api.scheduledSend.cancel, {
        revision: 2,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.cancel, {
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toBe(true);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
  });

  it('reschedules only from the current pre-handoff revision', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    await fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim);
    const { editGeneration, replacementPayload } =
      await editWithReplacementPayload(fixture);
    const dueAt = Date.now() + 3 * 60 * 1000;
    const reschedule = {
      deadlineAt: dueAt + 24 * 60 * 60 * 1000,
      dueAt,
      encryptedPayloadIdentifier: replacementPayload.payloadIdentifier,
      encryptedPayloadUpdatedAt: replacementPayload.updatedAt,
      editGeneration,
      expectedRevision: 1,
      revision: 2,
      scheduleId: 'schedule-001',
      trustedDeviceId: fixture.secondDevice.trustedDeviceId,
    };

    await expect(
      fixture.asUser.mutation(api.scheduledSend.reschedule, reschedule),
    ).resolves.toMatchObject({ revision: 2, scheduleId: 'schedule-001' });
    await makeDue(fixture);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.reschedule, reschedule),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
  });

  it('fences concurrent editors and blocks delivery claims while editing', async () => {
    expect.assertions(4);
    const fixture = await claimFixture();
    const edit = await fixture.asUser.mutation(api.scheduledSend.beginEdit, {
      revision: 1,
      scheduleId: 'schedule-001',
      trustedDeviceId: fixture.device.trustedDeviceId,
    });

    expect(edit).toMatchObject({ generation: 1, status: 'acquired' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.beginEdit, {
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.releaseEdit, {
        editGeneration: acquiredEditGeneration(edit),
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).resolves.toBe(true);
  });

  it('refuses a late release of an earlier edit by the same device', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    const editArgs = {
      revision: 1,
      scheduleId: 'schedule-001',
      trustedDeviceId: fixture.device.trustedDeviceId,
    };
    const releaseFirst = {
      ...editArgs,
      editGeneration: acquiredEditGeneration(
        await fixture.asUser.mutation(api.scheduledSend.beginEdit, editArgs),
      ),
    };
    await expect(
      fixture.asUser.mutation(api.scheduledSend.releaseEdit, releaseFirst),
    ).resolves.toBe(true);
    await fixture.asUser.mutation(api.scheduledSend.beginEdit, editArgs);

    await expect(
      fixture.asUser.mutation(api.scheduledSend.releaseEdit, releaseFirst),
    ).resolves.toBe(false);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
  });

  it('ends an edit lease when it expires', async () => {
    expect.assertions(3);
    fakeTimers();
    const fixture = await claimFixture();
    const editArgs = {
      revision: 1,
      scheduleId: 'schedule-001',
      trustedDeviceId: fixture.secondDevice.trustedDeviceId,
    };
    const edit = await fixture.asUser.mutation(
      api.scheduledSend.beginEdit,
      editArgs,
    );

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    vi.setSystemTime(requireValue(edit.expiresAt));
    const dueAt = Date.now() + 3 * 60 * 1000;
    await expect(
      fixture.asUser.mutation(api.scheduledSend.reschedule, {
        deadlineAt: dueAt + 24 * 60 * 60 * 1000,
        dueAt,
        editGeneration: acquiredEditGeneration(edit),
        encryptedPayloadIdentifier: fixture.payload.payloadIdentifier,
        encryptedPayloadUpdatedAt: fixture.payload.updatedAt,
        expectedRevision: 1,
        revision: 2,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toMatchObject({ generation: 1, status: 'claimed' });
  });

  it('makes Send Now immediately eligible as a new fenced revision', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    const { editGeneration, replacementPayload } =
      await editWithReplacementPayload(fixture);
    const dueAt = Date.now();
    const requestedAt = Date.now();

    await expect(
      fixture.asUser.mutation(api.scheduledSend.sendNow, {
        deadlineAt: dueAt + 24 * 60 * 60 * 1000,
        dueAt,
        editGeneration,
        encryptedPayloadIdentifier: replacementPayload.payloadIdentifier,
        encryptedPayloadUpdatedAt: replacementPayload.updatedAt,
        expectedRevision: 1,
        requestedAt,
        revision: 2,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toMatchObject({ revision: 2, scheduleId: 'schedule-001' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, {
        ...fixture.secondClaim,
        revision: 2,
      }),
    ).resolves.toMatchObject({ status: 'claimed' });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.releaseEdit, {
        editGeneration,
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
  });

  it('rejects stale and foreign edit transitions', async () => {
    expect.assertions(6);
    const fixture = await claimFixture();
    const { editGeneration, replacementPayload } =
      await editWithReplacementPayload(fixture);
    const dueAt = Date.now() + 3 * 60 * 1000;
    const immediateDueAt = Date.now();
    const replacementArgs = {
      deadlineAt: dueAt + 24 * 60 * 60 * 1000,
      dueAt,
      encryptedPayloadIdentifier: replacementPayload.payloadIdentifier,
      encryptedPayloadUpdatedAt: replacementPayload.updatedAt,
      expectedRevision: 1,
      revision: 2,
      scheduleId: 'schedule-001',
    };

    await expect(
      fixture.asUser.mutation(api.scheduledSend.reschedule, {
        ...replacementArgs,
        editGeneration: editGeneration + 1,
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.reschedule, {
        ...replacementArgs,
        editGeneration,
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.sendNow, {
        ...replacementArgs,
        dueAt: immediateDueAt,
        deadlineAt: immediateDueAt + 24 * 60 * 60 * 1000,
        editGeneration: editGeneration + 1,
        requestedAt: immediateDueAt,
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.sendNow, {
        ...replacementArgs,
        dueAt: immediateDueAt,
        deadlineAt: immediateDueAt + 24 * 60 * 60 * 1000,
        editGeneration,
        requestedAt: immediateDueAt,
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).rejects.toThrow('Scheduled Send revision is no longer editable');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.sendNow, {
        ...replacementArgs,
        dueAt: immediateDueAt,
        deadlineAt: immediateDueAt + 24 * 60 * 60 * 1000,
        editGeneration,
        requestedAt: immediateDueAt - 2 * 60 * 1000,
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).rejects.toThrow('Invalid immediate Scheduled Send admission');
    // oxlint-disable-next-line vitest/max-expects -- One fixture verifies the generation, owner and request-time predicates without admitting a valid transition.
    await expect(
      fixture.asUser.mutation(api.scheduledSend.cancel, {
        editGeneration: editGeneration + 1,
        revision: 1,
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
  });

  it('releases a revoked device pre-handoff claim without weakening the fence', async () => {
    expect.assertions(2);
    const fixture = await claimFixture();
    await fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim);
    await storeRevocation(fixture.t, fixture.device.trustedDeviceId);

    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).rejects.toThrow('Scheduled Delivery Authorization required');
    await expect(
      fixture.asUser.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toMatchObject({ generation: 2, status: 'claimed' });
  });

  it('removes the operational record only after fenced completion', async () => {
    expect.assertions(2);
    const fixture = await claimFixture();
    const claim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );
    const generation = claimedGeneration(claim);
    await fixture.asUser.mutation(api.scheduledSend.advanceClaimToHandoff, {
      ...fixture.originClaim,
      claimGeneration: generation,
    });

    await expect(
      fixture.asUser.mutation(api.scheduledSend.complete, {
        ...fixture.originClaim,
        claimGeneration: generation,
        state: 'completed',
      }),
    ).resolves.toBe(true);
    await expect(
      fixture.asUser.query(api.scheduledSend.status, {
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).resolves.toBeNull();
  });

  it('retains needs-attention after fenced completion', async () => {
    expect.assertions(3);
    const fixture = await claimFixture();
    const claim = await fixture.asUser.mutation(
      api.scheduledSend.claim,
      fixture.originClaim,
    );
    const generation = claimedGeneration(claim);
    await expect(
      fixture.asUser.mutation(api.scheduledSend.complete, {
        ...fixture.originClaim,
        claimGeneration: generation,
        state: 'needs-attention',
      }),
    ).resolves.toBe(false);
    await fixture.asUser.mutation(api.scheduledSend.advanceClaimToHandoff, {
      ...fixture.originClaim,
      claimGeneration: generation,
    });
    await expect(
      fixture.asUser.mutation(api.scheduledSend.complete, {
        ...fixture.originClaim,
        claimGeneration: generation,
        state: 'needs-attention',
      }),
    ).resolves.toBe(true);
    await expect(
      fixture.asUser.query(api.scheduledSend.status, {
        scheduleId: 'schedule-001',
        trustedDeviceId: fixture.device.trustedDeviceId,
      }),
    ).resolves.toMatchObject({ state: 'needs-attention' });
  });

  it('lets the owner of a handoff complete it after the delivery deadline', async () => {
    expect.assertions(6);
    const fixture = await claimFixture();
    const claimGeneration = claimedGeneration(
      await fixture.t.mutation(api.scheduledSend.claim, fixture.originClaim),
    );
    await fixture.t.mutation(api.scheduledSend.advanceClaimToHandoff, {
      ...fixture.originClaim,
      claimGeneration,
    });
    await fixture.t.run(async (ctx) => {
      await ctx.db.patch('scheduledSends', fixture.schedule._id, {
        deadlineAt: Date.now() - 1,
      });
    });

    await expect(
      fixture.t.mutation(api.scheduledSend.claim, fixture.secondClaim),
    ).resolves.toStrictEqual({ status: 'unavailable' });
    await expect(
      fixture.t.mutation(internal.scheduledSend.claimWakeup, {
        cursor: null,
        remainingDeviceCount: 10,
        revision: 1,
        scheduleDocumentId: fixture.schedule._id,
      }),
    ).resolves.toMatchObject({ inspectedDeviceCount: 0, recipients: [] });
    await expect(
      fixture.t.mutation(internal.scheduledSend.retryWakeup, {
        revision: 1,
        scheduleDocumentId: fixture.schedule._id,
      }),
    ).resolves.toBe(false);
    await expect(
      fixture.t.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toMatchObject({
      generation: claimGeneration,
      phase: 'handing-off',
    });
    await expect(
      fixture.t.mutation(api.scheduledSend.complete, {
        ...fixture.originClaim,
        claimGeneration,
        state: 'completed',
      }),
    ).resolves.toBe(true);
    // oxlint-disable-next-line vitest/max-expects -- One late handoff shows every other path refused before its owner completes it.
    await expect(
      fixture.t.run((ctx) =>
        ctx.db.get('scheduledSends', fixture.schedule._id),
      ),
    ).resolves.toBeNull();
  });
});

describe('scheduled Send after Product Account deletion begins', () => {
  const fences: Record<
    string,
    (ctx: WriterCtx, account: Doc<'productAccounts'>) => Promise<void>
  > = {
    'data deletion': async (ctx, account) => {
      await ctx.db.insert('productAccountDeletionRequests', {
        phase: 'deleting-data',
        productAccountId: account._id,
        requestedAt: Date.now(),
        tokenIdentifier: account.tokenIdentifier,
        updatedAt: Date.now(),
      });
    },
    'a revoked sign-in': async (ctx, account) => {
      await ctx.db.insert('productAccountDeletionRequests', {
        phase: 'revocation-pending',
        productAccountId: account._id,
        requestedAt: Date.now(),
        revocationSucceededAt: Date.now(),
        tokenIdentifier: account.tokenIdentifier,
        updatedAt: Date.now(),
      });
    },
    'a tombstone': async (ctx, account) => {
      await ctx.db.insert('productAccountDeletionTombstones', {
        deletedAt: Date.now(),
        productAccountId: account._id,
        tokenIdentifier: account.tokenIdentifier,
      });
    },
    'a missing account': async (ctx, account) => {
      await ctx.db.delete('productAccounts', account._id);
    },
  };

  it.each(Object.entries(fences))(
    'refuses claims and wakeups after %s',
    async (_fence, applyFence) => {
      expect.assertions(5);
      const fixture = await claimFixture();
      await fixture.asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('second-token'),
        trustedDeviceId: fixture.secondDevice.trustedDeviceId,
      });
      const generation = claimedGeneration(
        await fixture.t.mutation(api.scheduledSend.claim, fixture.originClaim),
      );
      await fixture.t.run(async (ctx) => {
        await ctx.db.patch('scheduledSends', fixture.schedule._id, {
          scheduledFunctionId: undefined,
        });
        await applyFence(
          ctx,
          requireValue(
            await ctx.db.get(
              'productAccounts',
              fixture.device.productAccountId,
            ),
          ),
        );
      });
      const deleted = { data: { code: 'PRODUCT_ACCOUNT_DELETED' } };

      await expect(
        fixture.t.mutation(api.scheduledSend.claim, fixture.secondClaim),
      ).rejects.toMatchObject(deleted);
      await expect(
        fixture.t.mutation(api.scheduledSend.advanceClaimToHandoff, {
          ...fixture.originClaim,
          claimGeneration: generation,
        }),
      ).rejects.toMatchObject(deleted);
      await expect(
        fixture.t.mutation(api.scheduledSend.revalidateClaim, {
          ...fixture.originClaim,
          claimGeneration: generation,
        }),
      ).rejects.toMatchObject(deleted);
      await expect(
        fixture.t.mutation(internal.scheduledSend.claimWakeup, {
          cursor: null,
          remainingDeviceCount: 10,
          revision: 1,
          scheduleDocumentId: fixture.schedule._id,
        }),
      ).resolves.toMatchObject({ nextCursor: null, recipients: [] });
      await expect(
        fixture.t.mutation(internal.scheduledSend.retryWakeup, {
          revision: 1,
          scheduleDocumentId: fixture.schedule._id,
        }),
      ).resolves.toBe(false);
    },
  );

  it('keeps delivering while a deletion still waits on sign-in revocation', async () => {
    expect.assertions(2);
    const fixture = await claimFixture();
    await fixture.asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('second-token'),
      trustedDeviceId: fixture.secondDevice.trustedDeviceId,
    });
    await fixture.t.run(async (ctx) => {
      const account = requireValue(
        await ctx.db.get('productAccounts', fixture.device.productAccountId),
      );
      await ctx.db.insert('productAccountDeletionRequests', {
        phase: 'revocation-pending',
        productAccountId: account._id,
        requestedAt: Date.now(),
        tokenIdentifier: account.tokenIdentifier,
        updatedAt: Date.now(),
      });
    });

    await expect(
      fixture.t.mutation(api.scheduledSend.claim, fixture.originClaim),
    ).resolves.toMatchObject({ status: 'claimed' });
    await expect(
      fixture.t.mutation(internal.scheduledSend.claimWakeup, {
        cursor: null,
        remainingDeviceCount: 10,
        revision: 1,
        scheduleDocumentId: fixture.schedule._id,
      }),
    ).resolves.toMatchObject({
      recipients: [{ apnsToken: apnsToken('second-token') }],
    });
  });
});
