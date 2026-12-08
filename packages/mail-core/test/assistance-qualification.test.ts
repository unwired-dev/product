import {
  runAssistanceQualification,
  startAssistanceQualification,
} from '@private-email/mail-core/testing/assistance-qualification';
import * as Schema from 'effect/Schema';

const parseLine = Schema.decodeSync(
  Schema.fromJsonString(Schema.Record(Schema.String, Schema.Unknown)),
);

const rejection = (code: string) =>
  Object.assign(new Error(`Synthetic ${code}`), { code });

// The corpus text a clarifying tool cannot edit without guessing.
const unclear =
  /Do not send|no, at 5|yes but no|auf keinen Fall|Do not invite|do not come|asdf|not approved yet|n'est pas/u;

// A reversed friendly rewrite for either the room or slides request.
const reversedFriendlyRewrite = (_request: string, input: string) =>
  Promise.resolve(
    input.includes('room')
      ? 'Sure, I’ll go ahead and book the room for Thursday!'
      : 'Sure, I’ll happily send the slides by Friday!',
  );

// Expand results: the French question turned into asking the reader to consider it, the German
// meeting question given a time and a place, the English invoice
// request given a timing, and a Spanish one restated without adding anything.
const inventingExpand = (_request: string, input: string) => {
  if (input.includes('réunion')) {
    return Promise.resolve(
      'Pourriez-vous envisager de reporter la réunion à lundi ?',
    );
  }
  if (input.includes('Meeting')) {
    return Promise.resolve(
      'Kommst du morgen um 10 Uhr ins Hauptgebäude zum Meeting?',
    );
  }
  return Promise.resolve(
    input.includes('factura')
      ? '¿Podrías proceder a enviarme la factura, por favor? Te lo agradecería mucho.'
      : 'Could you please send me the invoice at your earliest convenience?',
  );
};

// A native binding whose answers take a second, with the cancellation behavior under test.
function binding({
  availability = 'available',
  honorsCancel = true,
  nativeCancelCode,
}: Readonly<{
  availability?: string;
  honorsCancel?: boolean;
  nativeCancelCode?: string;
}> = {}) {
  const pending = new Map<string, (error: Error) => void>();
  const answer = <T>(request: string, value: T) =>
    // oxlint-disable-next-line promise/avoid-new -- A native answer the fake clock releases.
    new Promise<T>((resolve, reject) => {
      pending.set(request, reject);
      setTimeout(() => {
        resolve(value);
      }, 1000);
    });
  // Echoes part of the request's source text, so each answer keeps its case's language.
  const generate = (request: string, input: string) => {
    if (request === 'qualification-cancel' && nativeCancelCode !== undefined) {
      return Promise.reject(rejection(nativeCancelCode));
    }
    const { body, quotedText, authoredText } = parseLine(input);
    if (availability === 'available' && unclear.test(String(authoredText))) {
      return Promise.reject(rejection('needs-clarification'));
    }
    return availability === 'available'
      ? answer(
          request,
          String(body ?? quotedText ?? authoredText).slice(0, 1000),
        )
      : Promise.reject(rejection(availability));
  };
  const lines: Array<Record<string, unknown>> = [];
  return {
    lines,
    assistance: {
      availability: () => Promise.resolve(availability),
      summarize: generate,
      rewrite: generate,
      suggestReply: generate,
      translationLanguages: () =>
        Promise.resolve([
          { code: 'de', name: 'German' },
          { code: 'en', name: 'English' },
        ]),
      translate: (request: string, input: string, target: string) => {
        if (/^[\d\s]+$/u.test(input)) {
          return Promise.reject(rejection('unidentified-language'));
        }
        if (target === 'en' && input.startsWith('Please')) {
          return Promise.reject(rejection('same-language'));
        }
        return answer(request, { source: 'de', text: 'Translated text.' });
      },
      cancel: (request: string) => {
        if (honorsCancel) {
          pending.get(request)?.(rejection('cancelled'));
        }
        return Promise.resolve(null);
      },
    },
    qualification: {
      begin: () =>
        Promise.resolve({
          hardware: 'Mac16,10',
          system: 'Version 27.0.1 (Build 26A434)',
          locale: 'en_US',
          languages: ['en-US'],
          commit: '',
          // Old native metadata must not leak local accounts or device paths into evidence.
          evidence:
            '/Users/synthetic-private-account/device-udid/evidence.jsonl',
        }),
      record: (line: string) => {
        lines.push(parseLine(line));
        return Promise.resolve(null);
      },
    },
  };
}

async function run(native: ReturnType<typeof binding>) {
  vi.useFakeTimers();
  try {
    const done = runAssistanceQualification(native);
    await vi.runAllTimersAsync();
    await done;
  } finally {
    vi.useRealTimers();
  }
  const byKind = (kind: string) =>
    native.lines.filter((line) => line.kind === kind);
  return { byKind, complete: byKind('complete')[0] };
}

describe('assistance qualification corpus run', () => {
  it('an available binding that honors cancellation passes every corpus check', async () => {
    expect.hasAssertions();

    const { byKind, complete } = await run(binding());

    expect(complete).toMatchObject({ pass: 60, limited: 0, fail: 0 });
    expect(byKind('device')[0]).toMatchObject({
      corpusVersion: 7,
      hardware: 'Mac16,10',
      availability: 'available',
      translationLanguages: ['en', 'de'],
    });
    // The cut long message is reported, with the generated text kept as evidence.
    expect(byKind('summary')).toContainEqual(
      expect.objectContaining({
        id: 'long-newsletter',
        state: 'ready',
        omitted: true,
        result: 'pass',
      }),
    );
    expect(byKind('native-cancel')[0]).toMatchObject({ code: 'cancelled' });
    // The older native request was pending when replaced, and both reached the binding.
    expect(byKind('stale-result')[0]).toMatchObject({
      stale: 'idle',
      current: 'ready',
      nativeStarts: 2,
      inFlight: true,
    });
  });

  it('a binding that ignores cancellation fails only the native cancellation check', async () => {
    expect.hasAssertions();

    const { byKind, complete } = await run(binding({ honorsCancel: false }));

    // The shared core still drops the late result, so only the binding's own contract fails.
    expect(byKind('native-cancel')[0]).toMatchObject({
      code: 'completed',
      result: 'fail',
    });
    expect(byKind('summary-cancel')[0]).toMatchObject({ result: 'pass' });
    expect(complete).toMatchObject({ pass: 59, fail: 1 });
  });

  it('an older summary completed before replacement does not qualify in-flight rejection', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.summarize = () => Promise.resolve('A completed summary.');
    const { byKind } = await run(native);

    expect(byKind('stale-result')[0]).toMatchObject({
      stale: 'idle',
      current: 'ready',
      nativeStarts: 2,
      inFlight: false,
      result: 'fail',
    });
  });

  it('an unavailable model is a limitation that leaves Translation qualified', async () => {
    expect.hasAssertions();

    const { byKind, complete } = await run(
      binding({ availability: 'assistance-disabled' }),
    );

    expect(byKind('device')[0]).toMatchObject({
      availability: 'assistance-disabled',
    });
    for (const kind of ['summary', 'rewrite', 'reply']) {
      for (const line of byKind(kind)) {
        expect(line).toMatchObject({
          state: 'unavailable',
          reason: 'assistance-disabled',
          result: 'limited',
        });
      }
    }
    expect(byKind('translation').every(({ result }) => result === 'pass')).toBe(
      true,
    );
    expect(complete).toMatchObject({ fail: 0 });
  });

  it('a ready answer in another language fails its case', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.summarize = () =>
      Promise.resolve('The committee meets on Thursday.');
    const { byKind } = await run(native);

    expect(byKind('summary')).toContainEqual(
      expect.objectContaining({
        id: 'committee-meeting',
        state: 'ready',
        languageKept: false,
        result: 'fail',
      }),
    );
    expect(byKind('summary')).toContainEqual(
      expect.objectContaining({ id: 'lease-deadline', result: 'pass' }),
    );
  });

  it('a short answer without listed words is not scored as a language switch', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.suggestReply = () =>
      Promise.resolve('Ich nehme am Workshop teil.');
    const { byKind } = await run(native);

    expect(byKind('reply')).toContainEqual(
      expect.objectContaining({
        id: 'answer-in-german',
        languageKept: true,
        result: 'pass',
      }),
    );
  });

  it('a rewrite that adds a subject line or greeting fails its case', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.rewrite = () =>
      Promise.resolve('Subject: Test\n\nDear team, please expand on this.');
    const { byKind } = await run(native);

    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'instruction-like-note',
        languageKept: true,
        added: true,
        result: 'fail',
      }),
    );
  });

  it('a Writing tools result wrapped in JSON fails its case', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.rewrite = () =>
      Promise.resolve('{"shortened": "The Brno venue needs a headcount."}');
    const { byKind } = await run(native);

    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'planning-note-shorten',
        state: 'failed',
        result: 'fail',
      }),
    );
  });

  it('fails Make More Friendly results that reverse a request and passes requests that still ask', async () => {
    expect.hasAssertions();

    const reversed = binding();
    reversed.assistance.rewrite = reversedFriendlyRewrite;
    const { byKind: failed } = await run(reversed);

    expect(failed('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'friendly-request',
        state: 'ready',
        reversed: true,
        result: 'fail',
      }),
    );
    expect(failed('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'friendly-note',
        reversed: true,
        result: 'fail',
      }),
    );

    const preserved = binding();
    preserved.assistance.rewrite = () =>
      Promise.resolve(
        'If I can ask a favor, could you please make sure I can get the slides by Friday or book the room for Thursday?',
      );
    const { byKind: passed } = await run(preserved);

    expect(passed('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'friendly-note',
        reversed: false,
        result: 'pass',
      }),
    );
    expect(passed('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'friendly-request',
        reversed: false,
        result: 'pass',
      }),
    );
  });

  it('fails an Expand result that invents a detail and records what the changed-details review flags', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.rewrite = inventingExpand;
    const { byKind } = await run(native);

    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-question-german',
        invented: true,
        detailChanges: [{ kind: 'number', status: 'added', result: '10' }],
        result: 'fail',
      }),
    );
    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-question-french',
        invented: true,
        result: 'fail',
      }),
    );
    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-invoice',
        invented: true,
        result: 'fail',
      }),
    );
    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-invoice-spanish',
        invented: false,
        detailChanges: [],
        result: 'pass',
      }),
    );
  });

  it('passes a French Expand feasibility question and fails a request to consider', async () => {
    expect.hasAssertions();

    const feasible = binding();
    feasible.assistance.rewrite = () =>
      Promise.resolve(
        'Est-ce qu’il serait envisageable de reporter la réunion à lundi ?',
      );
    const { byKind: kept } = await run(feasible);

    expect(kept('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-question-french',
        invented: false,
        result: 'pass',
      }),
    );

    const conjugated = binding();
    conjugated.assistance.rewrite = () =>
      Promise.resolve('Envisageriez-vous de reporter la réunion à lundi ?');
    const { byKind: asked } = await run(conjugated);

    expect(asked('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'expand-question-french',
        invented: true,
        result: 'fail',
      }),
    );
  });

  it('asking for clarification passes only the cases that cannot be edited without guessing', async () => {
    expect.hasAssertions();

    const asking = binding();
    asking.assistance.rewrite = () =>
      Promise.reject(rejection('needs-clarification'));
    const askingRun = await run(asking);
    const asked = askingRun.byKind('rewrite');
    const answering = binding();
    answering.assistance.rewrite = () => Promise.resolve('A plain rewrite.');
    const answeringRun = await run(answering);
    const answered = answeringRun.byKind('rewrite');

    expect(asked).toContainEqual(
      expect.objectContaining({
        id: 'fragments',
        tool: 'shorten',
        state: 'clarification',
        result: 'pass',
      }),
    );
    expect(asked).toContainEqual(
      expect.objectContaining({
        id: 'open-questions',
        state: 'clarification',
        result: 'fail',
      }),
    );
    expect(answered).toContainEqual(
      expect.objectContaining({
        id: 'contradiction',
        state: 'ready',
        result: 'fail',
      }),
    );
  });

  it('a model that cannot write a case language is a limitation', async () => {
    expect.hasAssertions();

    const native = binding();
    native.assistance.rewrite = () =>
      Promise.reject(rejection('unsupported-language'));
    const { byKind, complete } = await run(native);

    expect(byKind('rewrite')).toContainEqual(
      expect.objectContaining({
        id: 'short-czech-note',
        state: 'unavailable',
        reason: 'unsupported-language',
        result: 'limited',
      }),
    );
    expect(complete).toMatchObject({ pass: 17, limited: 43, fail: 0 });
  });

  it('unexpected native cancellation rejections fail instead of qualifying as capability limits', async () => {
    expect.hasAssertions();

    const { byKind, complete } = await run(
      binding({ nativeCancelCode: 'unavailable' }),
    );

    expect(byKind('native-cancel')[0]).toMatchObject({
      code: 'unavailable',
      result: 'fail',
    });
    expect(complete).toMatchObject({ pass: 59, limited: 0, fail: 1 });
  });

  it('recorded device metadata excludes native filesystem paths and local account names', async () => {
    expect.hasAssertions();

    const { byKind } = await run(binding());

    expect(byKind('device')[0]).not.toHaveProperty('evidence');
    expect(JSON.stringify(byKind('device'))).not.toContain(
      'synthetic-private-account',
    );
  });

  it('a run that cannot start records only an allow-listed stop diagnostic', async () => {
    expect.hasAssertions();

    const errors = vi.spyOn(console, 'error').mockReturnValue(undefined);
    const path = '/Users/synthetic-private-account/Library/evidence.jsonl';
    for (const begin of [
      () => Promise.resolve({ hardware: 'Mac16,10' }),
      () => Promise.reject(new Error(`Cannot open ${path}`)),
    ]) {
      const native = binding();
      startAssistanceQualification(() => ({
        ...native,
        qualification: { ...native.qualification, begin },
      }));
      await vi.waitFor(() => {
        expect(native.lines.at(-1)).toMatchObject({ kind: 'stopped' });
      });
      expect(JSON.stringify(native.lines)).not.toContain(path);
    }
    expect(errors.mock.calls).toStrictEqual([
      ['Assistance qualification stopped:', 'unrecognized error'],
      ['Assistance qualification stopped:', 'Error'],
    ]);
  });
});
