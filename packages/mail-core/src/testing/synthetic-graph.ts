import * as Clock from 'effect/Clock';
import * as Context from 'effect/Context';
import * as Effect from 'effect/Effect';
import * as Base64 from 'effect/encoding/Base64';
import * as Layer from 'effect/Layer';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';

import type { Reply, RequestURL } from './synthetic-relay.ts';

import { syntheticPerformanceCount } from './synthetic-gmail.ts';
import {
  SyntheticScenario,
  refuse,
  reply,
  requestURL,
} from './synthetic-relay.ts';

const message = 'AAMkAGI2-synthetic-outlook=';
const projects = 'AQMkAGI2-synthetic-projects=';
const delta =
  "https://graph.microsoft.com/v1.0/me/mailFolders('inbox')/messages/delta";
const identity = {
  scopes: ['Mail.ReadWrite', 'Mail.Send', 'User.Read', 'offline_access'],
};
const from = {
  emailAddress: { name: 'Jordan Lee', address: 'jordan@example.invalid' },
};
const Change = Schema.fromJsonString(
  Schema.Struct({
    isRead: Schema.optionalKey(Schema.Boolean),
    destinationId: Schema.optionalKey(Schema.String),
  }),
);
// In `registration-invitation` the message is Jordan Lee's meeting request, whose calendar only its
// MIME carries.
const meeting = [
  'Content-Type: multipart/alternative; boundary="meeting"',
  '',
  '--meeting',
  'Content-Type: text/plain; charset="utf-8"',
  '',
  'Agenda for Thursday.',
  '--meeting',
  'Content-Type: text/calendar; charset="utf-8"; method=REQUEST',
  'Content-Transfer-Encoding: base64',
  '',
  Base64.encode(
    [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'METHOD:REQUEST',
      'BEGIN:VEVENT',
      'UID:quarterly-planning@example.invalid',
      'SEQUENCE:0',
      'SUMMARY:Quarterly planning',
      'DTSTART:20261203T090000Z',
      'DTEND:20261203T100000Z',
      'LOCATION:Room 2',
      'ORGANIZER;CN=Jordan Lee:mailto:jordan@example.invalid',
      'ATTENDEE;CN=Casey;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:casey@example.invalid',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n'),
  ),
  '--meeting--',
  '',
].join('\r\n');
const folderID = (name: string) =>
  name === projects ? name : `AQMkAGI2-synthetic-${name}=`;

// The `registration-performance` mailbox adds older Inbox messages, each its own conversation and
// read until a write marks it unread, for the warm-cache performance journey; Outlook update 001
// is the newest. Every third, from 001, reports an attachment, which Graph lists none of.
const performance = new Map(
  Array.from({ length: syntheticPerformanceCount }, (_, index) => {
    const number = String(index + 1).padStart(3, '0');
    const id = `AAMkAGI2-synthetic-performance-${number}=`;
    const text = `Outlook update ${number} body. Nothing here came from a real mailbox.`;
    return [
      id,
      {
        listed: {
          id,
          conversationId: `synthetic-performance-conversation-${number}`,
          // An hour after each Gmail update, so the unified Inbox alternates them.
          receivedDateTime: new Date(
            1_758_000_000_000 - index * 7_200_000 - 3_600_000,
          ).toISOString(),
          subject: `Outlook update ${number}`,
          bodyPreview: `Outlook update ${number} preview.`,
          isRead: true,
          hasAttachments: index % 3 === 0,
          from: {
            emailAddress: {
              name: `Colleague ${number}`,
              address: `colleague${number}@example.invalid`,
            },
          },
        },
        text,
      },
    ] as const;
  }),
);

// The `registration-unsubscribe` mailbox adds Field Notes' newsletter with a one-click unsubscribe
// offer, received a day before `now`, so its banner counts the list's one message (#3581). The
// mock native request answers with the URL's last segment, sent. Its Outlook categories show on its
// row (#3608).
const newsletter = (now: number) => {
  const id = 'AAMkAGI2-synthetic-newsletter=';
  return [
    id,
    {
      listed: {
        id,
        conversationId: 'synthetic-newsletter-conversation',
        receivedDateTime: new Date(now - 86_400_000).toISOString(),
        subject: 'This week in Field Notes',
        bodyPreview: 'The latest from Field Notes.',
        isRead: true,
        hasAttachments: false,
        categories: ['Newsletters', 'Reading'],
        from: {
          emailAddress: {
            name: 'Field Notes',
            address: 'news@field.example.invalid',
          },
        },
        internetMessageHeaders: [
          { name: 'List-Id', value: 'Field Notes <field.example.invalid>' },
          {
            name: 'List-Unsubscribe',
            value: '<https://field.example.invalid/unsubscribe/sent>',
          },
          {
            name: 'List-Unsubscribe-Post',
            value: 'List-Unsubscribe=One-Click',
          },
        ],
      },
      text: 'The latest from Field Notes.',
    },
  ] as const;
};
// The headers Graph reads with a message, which only the newsletter names.
const headersOf = (found: Extra | undefined) =>
  found !== undefined && 'internetMessageHeaders' in found.listed
    ? { internetMessageHeaders: found.listed.internetMessageHeaders }
    : {};
// An added message's Outlook categories, which only the newsletter has.
const categoriesOf = (found: Extra | undefined) =>
  found !== undefined && 'categories' in found.listed
    ? found.listed.categories
    : [];
type Extra =
  | ReturnType<typeof newsletter>[1]
  | (typeof performance extends Map<string, infer V> ? V : never);

// A synthetic Microsoft mailbox read, organized and sent from through Graph: one message, in the
// Inbox until a write moves it, a delta round that reports each later change, its text body, the
// mailbox's folders and search. sendMail accepts every message and keeps no Sent Items copy.
// In `registration-invitation` the message is a meeting request.
export class SyntheticMicrosoft extends Context.Service<SyntheticMicrosoft>()(
  '@private-email/mail-core/testing/SyntheticMicrosoft',
  {
    make: Effect.gen(function* () {
      const { scenario } = yield* SyntheticScenario;
      const extra = new Map<string, Extra>([
        ...(scenario === 'registration-performance' ? performance : []),
        ...(scenario === 'registration-unsubscribe'
          ? [newsletter(yield* Clock.currentTimeMillis)]
          : []),
      ]);
      // The added messages' read states, once a write changes one; they stay in the Inbox.
      const extraRead = new Map<string, boolean>();
      const extraPlacement = (id: string) => ({
        id,
        parentFolderId: folderID('inbox'),
        isRead: extraRead.get(id) ?? true,
        // Graph always reports a placement's categories.
        categories: categoriesOf(extra.get(id)),
      });
      const extraListed = () =>
        [...extra.values()].map(({ listed: item }) => ({
          ...item,
          isRead: extraPlacement(item.id).isRead,
        }));
      // The message's well-known folder name or folder ID, its read state, and how many writes
      // changed it; a delta link names the count it was issued at.
      let folder = 'inbox';
      let isRead = false;
      let changes = 0;
      const listed = () => ({
        id: message,
        conversationId: 'synthetic-outlook-conversation',
        receivedDateTime: '2025-10-01T09:00:00Z',
        subject: 'Quarterly planning',
        bodyPreview: 'Agenda for Thursday.',
        isRead,
        from,
      });
      const placement = () => ({
        id: message,
        parentFolderId: folderID(folder),
        isRead,
        categories: [],
      });

      const write = Effect.fn('SyntheticMicrosoft.write')(function* (
        method: string,
        url: string,
        body: string,
      ) {
        const change = yield* Schema.decodeEffect(Change)(body).pipe(
          Effect.catch(() => refuse('unavailable')),
        );
        const id = requestURL(url).segments.at(-1) ?? '';
        if (extra.has(id)) {
          extraRead.set(id, change.isRead ?? extraPlacement(id).isRead);
          return yield* reply(200, extraPlacement(id));
        }
        isRead = change.isRead ?? isRead;
        folder = change.destinationId ?? folder;
        changes += 1;
        return yield* reply(method === 'POST' ? 201 : 200, placement());
      });
      const deltaRound = ({ search }: RequestURL) => {
        const token = search.split('deltatoken=').at(-1) ?? '';
        const since = /^\d+$/u.test(token) ? Number(token) : -1;
        const inbox = folder === 'inbox';
        const changed = since < 0 || since < changes;
        return reply(200, {
          value: [
            ...(changed && (inbox || since >= 0)
              ? [
                  inbox
                    ? listed()
                    : { id: message, '@removed': { reason: 'changed' } },
                ]
              : []),
            ...(since < 0 ? extraListed() : []),
          ],
          '@odata.deltaLink': `${delta}?$deltatoken=${changes}`,
        });
      };
      // Graph's reads, in the order they are matched against the request's path.
      const routes: ReadonlyArray<
        Readonly<{
          matches: (path: string, lower: string) => boolean;
          answer: (url: RequestURL) => Effect.Effect<Reply, Schema.SchemaError>;
        }>
      > = [
        {
          matches: (path) => path.endsWith('/attachments'),
          answer: () => reply(200, { value: [] }),
        },
        { matches: (path) => path.endsWith('/delta'), answer: deltaRound },
        {
          matches: (path, lower) =>
            lower.startsWith('/v1.0/me/mailfolders/') &&
            !path.includes('/messages'),
          answer: ({ segments }) =>
            reply(200, { id: folderID(segments.at(-1) ?? '') }),
        },
        {
          matches: (_, lower) => lower === '/v1.0/me/mailfolders',
          answer: () =>
            reply(200, {
              value: [
                ...[
                  'inbox',
                  'archive',
                  'deleteditems',
                  'junkemail',
                  'drafts',
                  'sentitems',
                  'outbox',
                ].map((name) => ({ id: folderID(name), displayName: name })),
                { id: projects, displayName: 'Projects' },
              ],
            }),
        },
        // A search lists the message only when its sender, subject or preview has every word.
        {
          matches: (path) => path === '/v1.0/me/messages',
          answer: ({ item }) => {
            const found = [
              from.emailAddress.name,
              from.emailAddress.address,
              listed().subject,
              listed().bodyPreview,
            ]
              .join(' ')
              .toLowerCase();
            const words =
              item('$search')
                ?.replaceAll('"', '')
                .toLowerCase()
                .split(/\s+/u) ?? [];
            return reply(200, {
              value: words.every((word) => found.includes(word))
                ? [{ ...listed(), parentFolderId: folderID(folder) }]
                : [],
            });
          },
        },
        {
          matches: (path) =>
            path.startsWith('/v1.0/me/messages/') &&
            extra.has(path.split('/').at(-1) ?? ''),
          answer: ({ search, segments }) => {
            const id = segments.at(-1) ?? '';
            return reply(
              200,
              search.includes('parentFolderId')
                ? extraPlacement(id)
                : {
                    id,
                    hasAttachments: false,
                    body: { contentType: 'text', content: extra.get(id)?.text },
                    from: extra.get(id)?.listed.from,
                    ...headersOf(extra.get(id)),
                    toRecipients: [
                      { emailAddress: { address: 'casey@example.invalid' } },
                    ],
                  },
            );
          },
        },
        {
          matches: (path) =>
            scenario === 'registration-invitation' && path.endsWith('/$value'),
          answer: () => Effect.succeed({ status: 200, body: meeting }),
        },
        {
          matches: (path) => path.startsWith('/v1.0/me/messages/'),
          answer: ({ search }) =>
            reply(
              200,
              search.includes('parentFolderId')
                ? placement()
                : {
                    ...(scenario === 'registration-invitation'
                      ? {
                          '@odata.type': '#microsoft.graph.eventMessageRequest',
                        }
                      : {}),
                    id: message,
                    hasAttachments: false,
                    body: {
                      contentType: 'text',
                      content: 'Agenda for Thursday.\n\nJordan',
                    },
                    from,
                    toRecipients: [
                      { emailAddress: { address: 'casey@example.invalid' } },
                    ],
                  },
            ),
        },
        {
          matches: (_, lower) =>
            lower === '/v1.0/me/mailfolders/sentitems/messages',
          answer: () => reply(200, { value: [] }),
        },
        {
          matches: (_, lower) =>
            lower.startsWith('/v1.0/me/mailfolders/inbox/messages/'),
          // Like Graph, a message is read by its ID wherever it is now.
          answer: ({ segments }) => {
            const found = extra.get(segments.at(-1) ?? '')?.listed;
            return found === undefined
              ? reply(200, { ...listed(), parentFolderId: folderID(folder) })
              : reply(200, { ...found, ...extraPlacement(found.id) });
          },
        },
      ];
      // One Graph request: a read, or with a body a write by its method. HTTP failures are
      // replies.
      const graph = Effect.fn('SyntheticMicrosoft.graph')(function* ({
        url,
        method,
        body,
        contentType,
      }: Readonly<{
        url: string;
        method: string;
        body: string | null;
        contentType: string;
      }>) {
        if (contentType === 'text/plain') {
          // The iPhone and iPad journey's Work report waits in its Outbox for a minute, so the
          // Primary Profile is checked while it is still there (#1912).
          if (
            scenario === 'registration-apple' &&
            Result.getOrElse(
              Base64.decodeString(body ?? ''),
              () => '',
            ).includes('Subject: Work report')
          ) {
            yield* Effect.sleep('1 minute');
          }
          return { status: 202, body: '' };
        }
        if (body !== null) {
          return yield* write(method, url, body);
        }
        const request = requestURL(url);
        const route = routes.find(({ matches }) =>
          matches(request.path, request.path.toLowerCase()),
        );
        return yield* route === undefined
          ? reply(200, {
              value: [
                ...(folder === 'inbox' ? [listed()] : []),
                // Only the Inbox listing holds the added messages.
                ...(request.path.toLowerCase() ===
                '/v1.0/me/mailfolders/inbox/messages'
                  ? extraListed()
                  : []),
              ],
            })
          : route.answer(request);
      });

      // As Microsoft: a granted mailbox settings scope stays on later sign-ins and refreshes.
      let settings: readonly string[] = [];
      const granted = () => ({ scopes: [...identity.scopes, ...settings] });
      return {
        signIn: (access: 'read' | 'write' | null) =>
          Effect.sync(() => {
            if (access !== null) {
              settings = [
                access === 'read'
                  ? 'MailboxSettings.Read'
                  : 'MailboxSettings.ReadWrite',
              ];
            }
            return granted();
          }),
        refresh: Effect.sync(granted),
        verify: Effect.succeed({
          subject: 'synthetic-microsoft-account',
          address: 'casey@example.invalid',
          provider: 'microsoft-graph',
        }),
        graph,
      } as const;
    }),
  },
) {
  public static readonly layer = Layer.effect(this, this.make);
}
