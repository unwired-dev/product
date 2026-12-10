import { english } from '@private-email/localization';

import type { Draft } from '../src/drafts.ts';
import type { BodyDocument } from '../src/message-body.ts';

import { introductionOf, thankAndReply } from '../src/introductions.ts';
import { respond } from '../src/responses.ts';
import { emptyDocument } from '../src/semantic-document.ts';

// Mara reads with two addresses of one Mail Profile.
const own = {
  self: 'mara@example.invalid',
  identities: ['mara@example.invalid', 'mara.novak@example.invalid'],
};
const ondrej = { name: 'Beneš, Ondřej', address: 'ondrej@example.invalid' };
const tomas = { name: 'Tomáš Král', address: 'tomas@example.invalid' };
const lena = { name: 'Lena Fischer', address: 'lena@example.invalid' };

type Headers = NonNullable<BodyDocument['headers']>;
const received = (subject: string, headers: Headers) => ({
  subject,
  headers,
});

// The Reply All Draft the reader opens for a message.
const replyAll = (subject: string, headers: Headers): Draft =>
  respond(english, 'replyAll', {
    message: { id: 'm1', subject, sender: 'sender' },
    document: { version: 2, id: 'm1', text: 'Hello', headers },
    connection: 'connection-mara',
    from: own.self,
    identities: own.identities,
    received: 'today',
    prepare: () => {
      throw new Error('a reply imports nothing');
    },
  }).edit({
    id: 'draft',
    connection: 'connection-mara',
    from: own.self,
    to: [],
    cc: [],
    bcc: [],
    subject: '',
    body: emptyDocument,
    updatedAt: 0,
  });

describe('thank and Reply', () => {
  it('thanks the sender of an introduction, moving them to Bcc and replying to the person introduced', () => {
    expect.hasAssertions();
    const subject = 'Intro: Mara, meet Lena';
    const headers = {
      from: 'Ondřej Beneš <ondrej@example.invalid>',
      to: 'Mara Novak <MARA@example.invalid>',
      cc: 'Lena Fischer <lena@example.invalid>, Jonas <jonas@example.invalid>',
    };
    const introduction = introductionOf(received(subject, headers), own);
    expect(introduction).toStrictEqual({
      introducers: [
        { name: 'Ondřej Beneš', address: 'ondrej@example.invalid' },
      ],
      introduced: lena,
    });
    const introducer = {
      name: 'Ondřej Beneš',
      address: 'ondrej@example.invalid',
    };
    const draft = replyAll(subject, headers);
    const plan = thankAndReply(english, draft, {
      introducer,
      introduced: lena,
    });
    expect(plan?.moves).toStrictEqual([
      { recipient: introducer, from: 'to', to: 'bcc' },
      { recipient: lena, from: 'cc', to: 'to' },
    ]);
    expect(plan?.line).toBe('Thanks, Ondřej (moving you to Bcc).');
    // Jonas keeps his place in Cc; the reply's other fields are untouched.
    // Applied to the Draft as it is after the review, keeping what was typed meanwhile.
    const typed = { kind: 'paragraph' as const, spans: [{ text: 'Hi Lena' }] };
    const applied = plan?.apply({ ...draft, body: [typed] });
    expect(applied).toMatchObject({
      to: [lena],
      cc: [{ name: 'Jonas', address: 'jonas@example.invalid' }],
      bcc: [introducer],
      subject: 'Re: Intro: Mara, meet Lena',
      response: draft.response,
      quoted: draft.quoted,
    });
    expect(applied?.body).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [{ text: 'Thanks, Ondřej (moving you to Bcc).' }],
      },
      typed,
    ]);
  });

  it('offers each recipient as the introducer when the subject names the sender, and moves only the one chosen', () => {
    expect.hasAssertions();
    const subject = 'Re: Introduction: Mara and Lena';
    const headers = {
      from: 'Lena Fischer <lena@example.invalid>',
      to: 'mara.novak@example.invalid',
      cc: '"Beneš, Ondřej" <ondrej@example.invalid>, Tomáš Král <tomas@example.invalid>, Ondrej@Example.invalid',
    };
    expect(introductionOf(received(subject, headers), own)).toStrictEqual({
      introducers: [ondrej, tomas],
      introduced: lena,
    });
    const plan = thankAndReply(english, replyAll(subject, headers), {
      introducer: tomas,
      introduced: lena,
    });
    expect(plan?.moves).toStrictEqual([
      { recipient: tomas, from: 'cc', to: 'bcc' },
    ]);
    expect(plan?.apply(replyAll(subject, headers))).toMatchObject({
      to: [lena],
      cc: [ondrej],
      bcc: [tomas],
    });
  });

  it('makes no introduction of ordinary group mail, lists, forwards, redirected replies or mail this person sent', () => {
    expect.hasAssertions();
    const headers = {
      from: 'Ondřej Beneš <ondrej@example.invalid>',
      to: 'mara@example.invalid',
      cc: 'Lena Fischer <lena@example.invalid>',
    };
    const offered = ([subject, changed]: readonly [
      string,
      Partial<Headers>?,
    ]) =>
      introductionOf(received(subject, { ...headers, ...changed }), own) !==
      undefined;
    const intro = 'Intro: Mara, meet Lena';
    const cases: ReadonlyArray<readonly [string, Partial<Headers>?]> = [
      [intro],
      ['Mara, meet Lena'],
      ['Intro: Lena—designer at Acme'],
      // No introduction word, or no one named to introduce.
      ['Can we meet Lena on Thursday?'],
      ['Tomorrow, meet Lena at the station'],
      ['👋, meet Lena'],
      [intro, { cc: 'Lena‑Marie Weber <weber@example.invalid>' }],
      ['Introduction'],
      ['Introducing the Q3 roadmap'],
      ['Fwd: Intro: Mara, meet Lena'],
      [intro, { listId: 'Team <team.example.invalid>' }],
      [intro, { replyTo: 'desk@example.invalid' }],
      // Sent from Mara's alias, or not addressed to her.
      [
        intro,
        { from: 'mara.novak@example.invalid', to: 'ondrej@example.invalid' },
      ],
      [intro, { to: 'jonas@example.invalid' }],
      // Two people named Lena leave who was introduced unclear.
      [
        intro,
        {
          cc: 'Lena Fischer <lena@example.invalid>, Lena Weber <weber@example.invalid>',
        },
      ],
    ];
    expect(cases.map(offered)).toStrictEqual([
      true,
      true,
      true,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
    ]);
  });

  it('thanks an introducer without a display name generically, and has no plan once one of them left the Draft', () => {
    expect.hasAssertions();
    const draft: Draft = {
      ...replyAll('Re: Intro', {}),
      to: [{ address: 'ondrej@example.invalid' }],
      cc: [lena],
    };
    const introducer = { address: 'ondrej@example.invalid' };
    expect(
      thankAndReply(english, draft, { introducer, introduced: lena })?.line,
    ).toBe('Thanks (moving you to Bcc).');
    expect(
      thankAndReply(
        english,
        { ...draft, cc: [] },
        {
          introducer,
          introduced: lena,
        },
      ),
    ).toBeUndefined();
  });
});
