import { english } from '@private-email/localization';
import { describe, expect, it } from 'vitest';

import type { Draft } from '../src/draft-model.ts';
import type { BodyDocument } from '../src/message-body.ts';

import { introductionOf, thankAndReply } from '../src/introductions.ts';
import { respond } from '../src/responses.ts';
import { emptyDocument, textOf } from '../src/semantic-document.ts';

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

describe('Thank and Reply', () => {
  it('thanks the sender of an introduction, moving them to Bcc and replying to the person introduced', () => {
    const subject = 'Intro: Mara, meet Lena';
    const headers = {
      from: 'Ondřej Beneš <ondrej@example.invalid>',
      to: 'Mara Novak <MARA@example.invalid>',
      cc: 'Lena Fischer <lena@example.invalid>, Jonas <jonas@example.invalid>',
    };
    const introduction = introductionOf(received(subject, headers), own);
    expect(introduction).toEqual({
      introducers: [
        { name: 'Ondřej Beneš', address: 'ondrej@example.invalid' },
      ],
      introduced: lena,
    });
    const [introducer] = introduction?.introducers ?? [];
    const draft = replyAll(subject, headers);
    const plan =
      introducer === undefined || introduction === undefined
        ? undefined
        : thankAndReply(english, draft, {
            introducer,
            introduced: introduction.introduced,
          });
    expect(plan?.moves).toEqual([
      { recipient: introducer, from: 'to', to: 'bcc' },
      { recipient: lena, from: 'cc', to: 'to' },
    ]);
    expect(plan?.line).toBe('Thanks, Ondřej (moving you to Bcc).');
    // Jonas keeps his place in Cc; the reply's other fields are untouched.
    expect(plan?.draft).toMatchObject({
      to: [lena],
      cc: [{ name: 'Jonas', address: 'jonas@example.invalid' }],
      bcc: [introducer],
      subject: 'Re: Intro: Mara, meet Lena',
      response: draft.response,
      quoted: draft.quoted,
    });
    expect(plan === undefined ? [] : textOf(plan.draft.body)).toEqual([
      {
        kind: 'paragraph',
        spans: [{ text: 'Thanks, Ondřej (moving you to Bcc).' }],
      },
      ...emptyDocument,
    ]);
  });

  it('offers each recipient as the introducer when the subject names the sender, and moves only the one chosen', () => {
    const subject = 'Re: Introduction: Mara and Lena';
    const headers = {
      from: 'Lena Fischer <lena@example.invalid>',
      to: 'mara.novak@example.invalid',
      cc: '"Beneš, Ondřej" <ondrej@example.invalid>, Tomáš Král <tomas@example.invalid>, Ondrej@Example.invalid',
    };
    expect(introductionOf(received(subject, headers), own)).toEqual({
      introducers: [ondrej, tomas],
      introduced: lena,
    });
    const plan = thankAndReply(english, replyAll(subject, headers), {
      introducer: tomas,
      introduced: lena,
    });
    expect(plan?.moves).toEqual([{ recipient: tomas, from: 'cc', to: 'bcc' }]);
    expect(plan?.draft).toMatchObject({
      to: [lena],
      cc: [ondrej],
      bcc: [tomas],
    });
  });

  it('makes no introduction of ordinary group mail, lists, forwards, redirected replies or mail this person sent', () => {
    const headers = {
      from: 'Ondřej Beneš <ondrej@example.invalid>',
      to: 'mara@example.invalid',
      cc: 'Lena Fischer <lena@example.invalid>',
    };
    const offered = (subject: string, changed: Partial<Headers> = {}) =>
      introductionOf(received(subject, { ...headers, ...changed }), own) !==
      undefined;
    expect(offered('Intro: Mara, meet Lena')).toBe(true);
    // No introduction word, or no one named to introduce.
    expect(offered('Can we meet Lena on Thursday?')).toBe(false);
    expect(offered('Introduction')).toBe(false);
    expect(offered('Introducing the Q3 roadmap')).toBe(false);
    expect(offered('Fwd: Intro: Mara, meet Lena')).toBe(false);
    expect(
      offered('Intro: Mara, meet Lena', {
        listId: 'Team <team.example.invalid>',
      }),
    ).toBe(false);
    expect(
      offered('Intro: Mara, meet Lena', { replyTo: 'desk@example.invalid' }),
    ).toBe(false);
    // Sent from Mara's alias, or not addressed to her.
    expect(
      offered('Intro: Mara, meet Lena', {
        from: 'mara.novak@example.invalid',
        to: 'ondrej@example.invalid',
      }),
    ).toBe(false);
    expect(
      offered('Intro: Mara, meet Lena', { to: 'jonas@example.invalid' }),
    ).toBe(false);
    // Two people named Lena leave who was introduced unclear.
    expect(
      offered('Intro: Mara, meet Lena', {
        cc: 'Lena Fischer <lena@example.invalid>, Lena Weber <weber@example.invalid>',
      }),
    ).toBe(false);
  });

  it('thanks an introducer without a display name generically, and has no plan once one of them left the Draft', () => {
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
