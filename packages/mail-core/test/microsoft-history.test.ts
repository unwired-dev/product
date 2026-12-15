import type { GmailInboxState } from '@private-email/mail-core/inbox-store';

import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import * as Schema from 'effect/Schema';

import { withNativeHistory } from './native-history-store.ts';

type Graph = ReturnType<typeof createSyntheticGraph>;
type Inbox = ReturnType<typeof createInboxStore>;

const createGraph = (folderPageSize?: number) =>
  withNativeHistory(
    createSyntheticGraph({
      pageSize: 50,
      ...(folderPageSize === undefined ? {} : { folderPageSize }),
    }),
  );

// Stop background work before the signed storage process's earlier-registered teardown closes it.
const createInbox = (native: Graph['native']) => {
  const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
  onTestFinished(() => inbox.forget());
  return inbox;
};

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

const progress = (inbox: Inbox) => ready(inbox.getSnapshot()).history;

const backfilled = async (inbox: Inbox) => {
  await vi.waitFor(
    () => {
      expect(progress(inbox)?.complete).toBe(true);
    },
    { timeout: 60_000, interval: 1 },
  );
};

// Every history `inbox` shows as complete until the test ends.
const completions = (inbox: Inbox) => {
  const shown: unknown[] = [];
  onTestFinished(
    inbox.subscribe(() => {
      const state = inbox.getSnapshot();
      if (state.kind === 'ready' && state.history?.complete === true) {
        shown.push(state.history);
      }
    }),
  );
  return shown;
};

// Delivers `count` messages to `folder`, a minute apart.
const delivered = (graph: Graph, count: number, folder: string) =>
  Array.from({ length: count }, (_, index) =>
    graph.deliver({
      subject: `${folder} ${index}`,
      folder,
      isRead: index % 2 === 1,
    }),
  );

const savedHistory = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      graphHistory: Schema.Struct({
        folders: Schema.Array(
          Schema.Struct({
            folder: Schema.String,
            history: Schema.Struct({
              current: Schema.Struct({
                segments: Schema.Array(Schema.Struct({ name: Schema.String })),
              }),
              previous: Schema.optionalKey(
                Schema.Struct({
                  segments: Schema.Array(
                    Schema.Struct({ name: Schema.String }),
                  ),
                }),
              ),
              changes: Schema.Array(
                Schema.Struct({
                  id: Schema.String,
                  message: Schema.optionalKey(
                    Schema.Struct({ id: Schema.String }),
                  ),
                }),
              ),
              held: Schema.optionalKey(Schema.Finite),
            }),
          }),
        ),
      }),
    }),
  ),
);
// Each folder history's delta link, once its round ended.
const savedLinks = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      graphHistory: Schema.Struct({
        folders: Schema.Array(
          Schema.Struct({
            folder: Schema.String,
            link: Schema.optionalKey(Schema.String),
          }),
        ),
      }),
    }),
  ),
);
const segmentIds = Schema.decodeUnknownSync(
  Schema.fromJsonString(Schema.Array(Schema.Struct({ id: Schema.String }))),
);
const segmentRecipients = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Array(
      Schema.Struct({
        id: Schema.String,
        recipients: Schema.optionalKey(Schema.Array(Schema.String)),
      }),
    ),
  ),
);
// The recipients the saved history's segments hold for each message.
const downloadedRecipients = async (graph: Graph) => {
  const scope = await graph.native.openMailbox();
  const { graphHistory } = savedHistory(scope.document ?? '');
  const segments = await Promise.all(
    graphHistory.folders
      .flatMap(({ history }) => history.current.segments)
      .map(({ name }) => graph.native.openMailboxSegment(scope, name)),
  );
  return new Map(
    segments
      .flatMap(({ document }) => segmentRecipients(document ?? ''))
      .map(({ id, recipients }) => [id, recipients]),
  );
};

// The download counts each published Inbox state shows, until `stop` is called.
const shownCounts = (inbox: Inbox) => {
  const counts: number[] = [];
  const stop = inbox.subscribe(() => {
    const count = progress(inbox)?.downloaded;
    if (count !== undefined) {
      counts.push(count);
    }
  });
  return { counts, stop };
};

// The message IDs the saved history holds for each folder, from its segments with the recorded
// changes applied, as the native store returns them.
const downloaded = async (graph: Graph) => {
  const scope = await graph.native.openMailbox();
  const { graphHistory } = savedHistory(scope.document ?? '');
  const folders = new Map<string, string[]>();
  for (const { folder, history } of graphHistory.folders) {
    const listed: string[] = [];
    for (const { name } of (history.previous ?? history.current).segments) {
      const { document } = await graph.native.openMailboxSegment(scope, name);
      listed.push(...segmentIds(document ?? '').map(({ id }) => id));
    }
    const changed = new Map(
      history.changes.map(({ id, message }) => [id, message] as const),
    );
    const kept = listed.filter(
      (id) => !changed.has(id) || changed.get(id) !== undefined,
    );
    const added = [...changed].flatMap(([id, message]) =>
      message === undefined || kept.includes(id) ? [] : [id],
    );
    folders.set(folder, [...kept, ...added].toSorted());
  }
  return folders;
};

// The history listings Graph was asked for, by the receipt each began below.
const historyListings = (graph: Graph) =>
  graph.requests
    .filter(
      ({ pathname, searchParams }) =>
        pathname.endsWith('/messages') &&
        searchParams.get('$top') === '50' &&
        !searchParams.has('$skip'),
    )
    .map(
      ({ pathname, searchParams }) =>
        `${pathname.split('/').at(-2)} ${searchParams.get('$filter') ?? ''}`,
    );

// Applies each provider change just before the history listing that continues from its offset, once.
const changingBefore = (
  graph: Graph,
  changes: Map<number, () => void>,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) => {
    const skip = Number(
      /(?:\$|%24)top=50&.*(?:\$|%24)skip=(?<skip>\d+)/u.exec(url)?.groups?.skip,
    );
    const change = changes.get(skip);
    if (change !== undefined) {
      changes.delete(skip);
      change();
    }
    return graph.native.graphRequest(url, owner);
  },
});

// Enough same-receipt arrivals to fold into an unfinished pass, followed by a removal that can
// rewind a pending continuation check after that fold.
const foldingArrivals = (graph: Graph) => {
  const at = Date.UTC(2026, 8, 1);
  const ids = Array.from({ length: 300 }, (_, index) =>
    graph.deliver({ subject: `Before ${index}`, at }),
  );
  const [gone = '', ...kept] = ids;
  const arrivals: string[] = [];
  return {
    kept,
    arrivals,
    change: () => {
      arrivals.push(
        ...Array.from({ length: 200 }, (_, index) =>
          graph.deliver({ subject: `Arrived ${index}`, at }),
        ),
      );
      graph.purge(gone);
    },
  };
};

// How many Inbox pages of 50 Graph was asked for, including continuations.
const inboxPages = (graph: Graph) =>
  graph.requests.filter(
    ({ pathname, searchParams }) =>
      pathname.endsWith('/inbox/messages') && searchParams.get('$top') === '50',
  ).length;

const sorted = (ids: readonly string[]) => ids.toSorted();

// Graph answers history listings after the first `pages` with the status `refusal()` gives, as
// when it is unavailable, throttles or refuses the grant partway through a folder.
const refusingAfter = (
  graph: Graph,
  pages: number,
  refusal: () => number | undefined,
): Graph['native'] => {
  let listed = 0;
  return {
    ...graph.native,
    graphRequest: (url, owner) => {
      const status = refusal();
      if (/(?:\$|%24)top=50/u.test(url) && status !== undefined) {
        listed += 1;
        if (listed > pages) {
          return Promise.resolve({ status, body: '{}' });
        }
      }
      return graph.native.graphRequest(url, owner);
    },
  };
};

// Graph answers each continuation of a folder list, which Move to never reads, with the status
// `refusal()` gives.
const refusingFolderPages = (
  graph: Graph,
  refusal: () => number | undefined,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) => {
    const status = refusal();
    return status !== undefined && /mailFolders\?.*(?:\$|%24)skip=/u.test(url)
      ? Promise.resolve({ status, body: '{}' })
      : graph.native.graphRequest(url, owner);
  },
});

// A refused reconciliation after a continued listing must keep its pending check visible.
const refusingDelta = (
  native: Graph['native'],
  refusal: () => number | undefined,
): Graph['native'] => ({
  ...native,
  graphRequest: (url, owner) => {
    const status = refusal();
    return status !== undefined && url.includes('/messages/delta?')
      ? Promise.resolve({ status, body: '{}' })
      : native.graphRequest(url, owner);
  },
});

// Refuses newly discovered folders' item counts while allowing folder discovery to finish.
const refusingTotals = (
  graph: Graph,
  refusal: () => boolean,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) =>
    refusal() && url.includes('$select=totalItemCount')
      ? Promise.resolve({ status: 429, body: '{}' })
      : graph.native.graphRequest(url, owner),
});

const folderPage = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      value: Schema.Array(
        Schema.Struct({
          id: Schema.String,
          displayName: Schema.String,
          childFolderCount: Schema.Finite,
        }),
      ),
      '@odata.nextLink': Schema.optionalKey(Schema.String),
    }),
  ),
);
type FolderPage = ReturnType<typeof folderPage>;

// Graph's folder list replies as `rewrite` changes them; other replies are Graph's own.
const rewritingFolders = (
  graph: Graph,
  rewrite: (url: URL, reply: FolderPage) => FolderPage,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: async (url, owner) => {
    const reply = await graph.native.graphRequest(url, owner);
    return /mailFolders(?:\/[^/?]+\/childFolders)?\?/u.test(url)
      ? {
          ...reply,
          body: JSON.stringify(rewrite(new URL(url), folderPage(reply.body))),
        }
      : reply;
  },
});

const inboxId = 'AQMkFolder-inbox=';
const parentOf = (url: URL) =>
  /mailFolders\/(?<id>[^/]+)\/childFolders/u.exec(url.pathname)?.groups?.id;
const skipOf = (url: URL) => Number(url.searchParams.get('$skip') ?? 0);

// The Inbox lists itself as its only folder.
const inboxListsItself = (url: URL, page: FolderPage): FolderPage =>
  parentOf(url) === inboxId
    ? { value: [{ id: inboxId, displayName: 'Inbox', childFolderCount: 1 }] }
    : page;

// The one-page folder list continues to an empty page ending it.
const continuedRoot = (url: URL, page: FolderPage): FolderPage => {
  if (parentOf(url) !== undefined) {
    return page;
  }
  if (url.searchParams.has('then')) {
    return { value: [] };
  }
  const then = new URL(url);
  then.searchParams.set('then', '1');
  return { ...page, '@odata.nextLink': then.toString() };
};

// The folder list's second page is first an empty page continuing to the page Graph would send.
const emptyFirst = (url: URL, page: FolderPage): FolderPage => {
  if (
    parentOf(url) !== undefined ||
    skipOf(url) !== 2 ||
    url.searchParams.has('then')
  ) {
    return page;
  }
  const then = new URL(url);
  then.searchParams.set('then', '1');
  return { value: [], '@odata.nextLink': then.toString() };
};

// Every page of the folder list names 100 new folders and continues, until the page after `last`.
const endlessFolders =
  (last: number) =>
  (url: URL, page: FolderPage): FolderPage => {
    const skip = skipOf(url);
    if (parentOf(url) !== undefined || skip > last) {
      return page;
    }
    const next = new URL(url);
    next.searchParams.set('$skip', String(skip + 100));
    return {
      value: Array.from({ length: 100 }, (_, index) => ({
        id: `endless-${skip + index}`,
        displayName: `Folder ${skip + index}`,
        childFolderCount: 0,
      })),
      '@odata.nextLink': next.toString(),
    };
  };

// The folder list's second page continues with itself, then ends the list on a later visit.
const repeatingPage = () => {
  let visits = 0;
  return (url: URL, page: FolderPage): FolderPage => {
    if (parentOf(url) !== undefined || skipOf(url) !== 2) {
      return page;
    }
    visits += 1;
    return visits > 1
      ? { value: [] }
      : { ...page, '@odata.nextLink': url.toString() };
  };
};

// The folder list's second page continues to its first page, named as `name` gives it, which then
// ends the list.
const backToFirst = (name: (first: string) => string) => () => {
  let first: string | undefined = undefined;
  let back = false;
  return (url: URL, page: FolderPage): FolderPage => {
    if (parentOf(url) !== undefined) {
      return page;
    }
    if (skipOf(url) === 2) {
      back = true;
      return {
        ...page,
        '@odata.nextLink': first === undefined ? undefined : name(first),
      };
    }
    first ??= url.toString();
    return back ? { value: [] } : page;
  };
};

// The folder list's second page continues to the Inbox's empty folder list.
const intoInboxList =
  () =>
  (url: URL, page: FolderPage): FolderPage =>
    parentOf(url) === undefined && skipOf(url) === 2
      ? {
          ...page,
          '@odata.nextLink': `https://graph.microsoft.com/v1.0/me/mailFolders('${inboxId}')/childFolders?$top=100`,
        }
      : page;

// A request's `$skiptoken`, as sent.
const skiptokenOf = ({ href }: URL) => {
  const token = /[$]skiptoken=(?<token>[^&]*)/u.exec(href)?.groups?.token;
  return token === undefined ? [] : [token];
};

// URL's query parser as the Mac's bundled one behaves: a `$skiptoken` is cut at its second `=`.
const truncatingSkiptokens = () => {
  const { get } =
    Object.getOwnPropertyDescriptor(URL.prototype, 'searchParams') ?? {};
  return vi
    .spyOn(URL.prototype, 'searchParams', 'get')
    .mockImplementation(function (this: URL) {
      const own: unknown = get?.call(this);
      return skiptokenOf(this).length === 0 && own instanceof URLSearchParams
        ? own
        : new URLSearchParams(
            this.search.replace(
              /(?<kept>[$]skiptoken=[^=&]*)=[^&]*/u,
              '$<kept>',
            ),
          );
    });
};

// The folder list's second page continues by `$skiptoken`s holding `=`: state=100, state=200,
// then state=100 again, percent-encoded.
const skiptokens = (url: URL, page: FolderPage): FolderPage => {
  const [token] = skiptokenOf(url);
  if (
    parentOf(url) !== undefined ||
    (token === undefined && skipOf(url) !== 2)
  ) {
    return page;
  }
  const following = new Map([
    ['', 'state=100'],
    ['state=100', 'state=200'],
    ['state=200', 'state%3D100'],
  ]).get(token ?? '');
  return {
    value: token === undefined ? page.value : [],
    ...(following === undefined
      ? {}
      : {
          '@odata.nextLink': `https://graph.microsoft.com/v1.0/me/mailFolders?$select=id,displayName,childFolderCount&$top=100&$skiptoken=${following}`,
        }),
  };
};

// The folder list's second page continues through the empty pages `cycle=1` and `cycle=2`; the
// last continues back to `back`, the second page itself or the first empty page.
const cyclingPage =
  (back: 'page' | 'empty') =>
  (url: URL, page: FolderPage): FolderPage => {
    if (parentOf(url) !== undefined || skipOf(url) !== 2) {
      return page;
    }
    const step = Number(url.searchParams.get('cycle') ?? 0);
    const next = new URL(url);
    next.searchParams.set('cycle', String(step < 2 ? step + 1 : 1));
    if (step === 2 && back === 'page') {
      next.searchParams.delete('cycle');
    }
    return {
      value: step === 0 ? page.value : [],
      '@odata.nextLink': next.toString(),
    };
  };

// How many times the folder list's second page, or its empty page `cycle`, was requested.
const cycleRequests = (graph: Graph, cycle: string | null) =>
  graph.requests.filter(
    (url) =>
      url.pathname.endsWith('/mailFolders') &&
      skipOf(url) === 2 &&
      url.searchParams.get('cycle') === cycle,
  ).length;

// The saved mailbox as an earlier release left it when first opened: its folder walk saved
// without the continuations it followed.
const withoutLinks = (graph: Graph): Graph['native'] => {
  let opened = false;
  return {
    ...graph.native,
    openMailbox: async () => {
      const scope = await graph.native.openMailbox();
      if (opened || typeof scope.document !== 'string') {
        return scope;
      }
      opened = true;
      return {
        ...scope,
        document: scope.document.replace(/,"links":\[[^\]]*\]/u, ''),
      };
    },
  };
};

// The requests for the folder list's first page.
const firstPages = (requests: readonly URL[]) =>
  requests.filter(
    (url) => url.pathname.endsWith('/mailFolders') && skipOf(url) === 0,
  );

const savedInventory = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      graphHistory: Schema.optionalKey(
        Schema.Struct({
          inventory: Schema.optionalKey(
            Schema.Struct({
              found: Schema.optionalKey(Schema.Array(Schema.String)),
              partial: Schema.optionalKey(Schema.Boolean),
            }),
          ),
        }),
      ),
    }),
  ),
);
const inventoryOf = async (graph: Graph) => {
  const { document } = await graph.native.openMailbox();
  return savedInventory(document ?? '{}').graphHistory?.inventory;
};
const walkEnded = (graph: Graph) =>
  vi.waitFor(
    async () => {
      await expect(inventoryOf(graph)).resolves.toHaveProperty('found');
    },
    { timeout: 60_000 },
  );

describe('microsoft historical metadata backfill', () => {
  it('downloads each folder after the Inbox is usable and reports progress', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const inboxIds = delivered(graph, 260, 'inbox');
    const sentIds = delivered(graph, 30, 'sentitems');
    const projectIds = delivered(graph, 120, projects);
    delivered(graph, 5, 'deleteditems');
    const inbox = createInbox(graph.native);
    await inbox.load();
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    await backfilled(inbox);
    expect(progress(inbox)).toStrictEqual({
      downloaded: 410,
      total: 410,
      complete: true,
    });
    const folders = await downloaded(graph);
    // Deleted Items stays out, as Gmail's Trash does.
    expect(Object.fromEntries(folders)).toStrictEqual({
      INBOX: sorted(inboxIds),
      SENT: sorted(sentIds),
      ARCHIVE: [],
      [projects]: sorted(projectIds),
    });
  });

  it('keeps whom downloaded Sent Items were addressed to, and no other mail', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const recipients = { to: ['maya@example.invalid'] };
    const sent = graph.deliver({ recipients, folder: 'sentitems' });
    const received = graph.deliver({ recipients });
    const inbox = createInbox(graph.native);
    await inbox.load();
    await backfilled(inbox);
    await expect(downloadedRecipients(graph)).resolves.toStrictEqual(
      new Map([
        [received, undefined],
        [sent, ['maya@example.invalid']],
      ]),
    );
  });

  it('lists every message of a shared receipt when ones listed before go during the pass', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = Array.from({ length: 351 }, (_, index) =>
      graph.deliver({ subject: `Batch ${index}`, at: Date.UTC(2026, 8, 1) }),
    );
    const [first = '', second = '', ...kept] = ids;
    // Messages listed already go just before the history's third page and just before the page
    // that ends its pass, each shifting Graph's continuation by one.
    const going = new Map([
      [100, () => graph.purge(first)],
      [300, () => graph.purge(second)],
    ]);
    const inbox = createInbox(changingBefore(graph, going));
    await inbox.load();
    await backfilled(inbox);
    // The folder's round after each page reports the change, so the pass lists the receipt again.
    // A later synchronization finds nothing more to list.
    await inbox.load();
    await backfilled(inbox);
    expect(going.size).toBe(0);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted(kept));
  });

  it('lists a receipt shared by hundreds of messages once each, across a relaunch', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = Array.from({ length: 301 }, (_, index) =>
      graph.deliver({ subject: `Batch ${index}`, at: Date.UTC(2026, 8, 1) }),
    );
    let refusal: number | undefined = 503;
    const interrupted = createInbox(refusingAfter(graph, 3, () => refusal));
    await interrupted.load();
    await vi.waitFor(
      () => {
        expect(progress(interrupted)?.paused).toBe(true);
      },
      { timeout: 60_000, interval: 1 },
    );
    interrupted.forget();
    refusal = undefined;
    const listedBefore = inboxPages(graph);

    const relaunched = createInbox(graph.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect(progress(relaunched)?.downloaded).toBe(301);
    // Each step continues where the last page within the shared receipt ended.
    expect(inboxPages(graph) - listedBefore).toBeLessThan(6);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted(ids));
  });

  it('keeps folded arrivals unique when they share the listing receipt before retry', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const { kept, arrivals, change } = foldingArrivals(graph);
    let refusal: number | undefined = 503;
    const inbox = createInbox(refusingAfter(graph, 1, () => refusal));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });
    change();
    refusal = undefined;
    await inbox.load();
    await backfilled(inbox);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted([...kept, ...arrivals]));
    expect(progress(inbox)?.downloaded).toBe(499);
  });

  it('keeps folded arrivals unique when a pending continuation check rewinds the pass', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const { kept, arrivals, change } = foldingArrivals(graph);
    const inbox = createInbox(changingBefore(graph, new Map([[100, change]])));
    await inbox.load();
    await backfilled(inbox);
    expect(arrivals).toHaveLength(200);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted([...kept, ...arrivals]));
    expect(progress(inbox)?.downloaded).toBe(499);
  });

  it('reconciles a shifted last page after relaunch before reporting complete history', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    let refusal: number | undefined = undefined;
    const changes = new Map<number, () => void>();
    const inbox = createInbox(
      refusingDelta(changingBefore(graph, changes), () => refusal),
    );
    await inbox.load();
    await backfilled(inbox);
    const projects = graph.createFolder('Projects');
    const ids = Array.from({ length: 351 }, (_, index) =>
      graph.deliver({
        subject: `Project ${index}`,
        folder: projects,
        at: Date.UTC(2026, 8, 1),
      }),
    );
    const [gone = '', ...kept] = ids;
    changes.set(300, () => {
      graph.purge(gone);
      refusal = 429;
    });
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)).toMatchObject({ complete: false, paused: true });
    });
    inbox.forget();

    // The deletion moved message 300 to offset 299, just before the last page.
    const partial = await downloaded(graph);
    expect(partial.get(projects)).toStrictEqual(sorted(ids.toSpliced(300, 1)));

    const requests = graph.requests.length;
    const relaunched = createInbox(graph.native);
    await relaunched.showSaved();
    expect(graph.requests).toHaveLength(requests);
    expect(progress(relaunched)).toMatchObject({
      downloaded: kept.length,
      complete: false,
    });

    await relaunched.load();
    await backfilled(relaunched);
    const folders = await downloaded(graph);
    expect(folders.get(projects)).toStrictEqual(sorted(kept));
  });

  it('downloads folders beyond those Move to lists, across a relaunch', async () => {
    expect.hasAssertions();
    const graph = createGraph(100);
    const folders = Array.from({ length: 260 }, (_, index) =>
      graph.createFolder(`Folder ${String(index).padStart(3, '0')}`),
    );
    // Sorted after every other folder, on the last page of the folder list.
    const last = graph.createFolder('Folder 260');
    const nested = graph.createFolder('Nested', folders[150]);
    const lastIds = delivered(graph, 3, last);
    const nestedIds = delivered(graph, 2, nested);
    delivered(graph, 4, 'inbox');
    let refusal: number | undefined = 503;
    const interrupted = createInbox(refusingFolderPages(graph, () => refusal));
    await interrupted.load();
    // Until every folder is found, the download claims no total and is not complete.
    await vi.waitFor(() => {
      expect(progress(interrupted)?.paused).toBe(true);
    });
    expect(progress(interrupted)).not.toHaveProperty('total');
    interrupted.forget();
    refusal = undefined;

    const relaunched = createInbox(graph.native);
    // Finding the last folder never shows the download complete before those folders are in it.
    const completed = completions(relaunched);
    await relaunched.load();
    await backfilled(relaunched);
    expect(completed[0]).toStrictEqual({
      downloaded: 9,
      total: 9,
      complete: true,
    });
    // A folder Move to does not list keeps its history through later synchronizations.
    await relaunched.load();
    const saved = await downloaded(graph);
    expect(saved.get(last)).toStrictEqual(sorted(lastIds));
    expect(saved.get(nested)).toStrictEqual(sorted(nestedIds));
    // Hundreds of folder steps each commit; natively they take most of backfilled's wait.
  }, 90_000);

  it.each([
    ['a single page', undefined],
    ['pages', 2],
  ])(
    'keeps every downloaded folder when Graph lists a folder again, in %s',
    async (_, size) => {
      expect.hasAssertions();
      const graph = createGraph(size);
      const receipts = graph.createFolder('Receipts', 'inbox');
      const ids = delivered(graph, 1, receipts);
      const complete = createInbox(graph.native);
      await complete.load();
      await backfilled(complete);
      complete.forget();

      const again = createInbox(rewritingFolders(graph, inboxListsItself));
      await again.load();
      await vi.waitFor(async () => {
        await expect(inventoryOf(graph)).resolves.toMatchObject({
          partial: true,
        });
      });
      const kept = await downloaded(graph);
      expect(kept.get(receipts)).toStrictEqual(ids);
      expect(progress(again)?.complete).not.toBe(true);
    },
  );

  it('keeps every downloaded folder until a new folder walk completes', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    let rewrite = continuedRoot;
    const native = rewritingFolders(graph, (url, page) => rewrite(url, page));
    // A completed walk, then a folder Move to lists in full once the list fits one page.
    const walked = createInbox(native);
    await walked.load();
    await backfilled(walked);
    walked.forget();
    const receipts = graph.createFolder('Receipts', 'inbox');
    const ids = delivered(graph, 1, receipts);
    rewrite = (_, page) => page;
    const listed = createInbox(native);
    await listed.load();
    await vi.waitFor(async () => {
      await expect(downloaded(graph)).resolves.toContainEqual([receipts, ids]);
    });
    listed.forget();

    // The earlier walk's folders do not decide what the history keeps when a new walk is due.
    rewrite = inboxListsItself;
    const again = createInbox(native);
    await again.load();
    await vi.waitFor(async () => {
      await expect(inventoryOf(graph)).resolves.toMatchObject({
        partial: true,
      });
    });
    const kept = await downloaded(graph);
    expect(kept.get(receipts)).toStrictEqual(ids);
  });

  it('walks folders anew when a walk was saved without its continuations', async () => {
    expect.hasAssertions();
    const graph = createGraph(2);
    let refusal: number | undefined = 503;
    const paused = createInbox(refusingFolderPages(graph, () => refusal));
    await paused.load();
    await vi.waitFor(() => {
      expect(progress(paused)?.paused).toBe(true);
    });
    paused.forget();
    refusal = undefined;
    const before = graph.requests.length;
    const relaunched = createInbox(withoutLinks(graph));
    await relaunched.load();
    await backfilled(relaunched);
    // Move to's first page, then the walk's.
    expect(firstPages(graph.requests.slice(before))).toHaveLength(2);
  });

  it('tells continuation tokens apart by their whole value', async () => {
    expect.hasAssertions();
    const parser = truncatingSkiptokens();
    const graph = createGraph(2);
    const inbox = createInbox(rewritingFolders(graph, skiptokens));
    await inbox.load();
    await walkEnded(graph);
    parser.mockRestore();
    await expect(inventoryOf(graph)).resolves.toMatchObject({ partial: true });
    expect(graph.requests.flatMap(skiptokenOf)).toStrictEqual([
      'state=100',
      'state=200',
    ]);
  });

  it('follows an empty folder list page that continues', async () => {
    expect.hasAssertions();
    const graph = createGraph(2);
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 1, projects);
    const inbox = createInbox(rewritingFolders(graph, emptyFirst));
    await inbox.load();
    await backfilled(inbox);
    const folders = await downloaded(graph);
    expect(folders.get(projects)).toStrictEqual(ids);
    await expect(inventoryOf(graph)).resolves.not.toHaveProperty('partial');
  });

  // Requests for the second page and for its first empty page.
  it.each([
    { name: 'the page', back: 'page', requests: [1, 1] },
    { name: 'an empty page', back: 'empty', requests: [1, 1] },
  ] as const)(
    'stops walking folders when a continuation leads back to $name',
    async ({ back, requests }) => {
      expect.hasAssertions();
      const graph = createGraph(2);
      const inbox = createInbox(rewritingFolders(graph, cyclingPage(back)));
      await inbox.load();
      await walkEnded(graph);
      await expect(inventoryOf(graph)).resolves.toMatchObject({
        partial: true,
      });
      expect([
        cycleRequests(graph, null),
        cycleRequests(graph, '1'),
      ]).toStrictEqual(requests);
    },
  );

  it.each([
    { name: 'its own page', cut: repeatingPage },
    { name: 'the first page', cut: backToFirst((first) => first) },
    {
      name: 'the first page named otherwise',
      cut: backToFirst((first) => {
        const url = new URL(first);
        url.search = new URLSearchParams(
          [...url.searchParams].toReversed(),
        ).toString();
        return url.toString();
      }),
    },
    { name: "another folder's list", cut: intoInboxList },
  ])(
    'keeps every downloaded folder when a refreshed walk continues to $name',
    async ({ cut }) => {
      expect.hasAssertions();
      const graph = createGraph(2);
      const projects = graph.createFolder('Projects');
      const ids = delivered(graph, 2, projects);
      const inbox = createInbox(rewritingFolders(graph, cut()));
      await inbox.load();
      await walkEnded(graph);
      // The walk ended at the continuation, before Projects was listed.
      await expect(inventoryOf(graph)).resolves.toMatchObject({
        partial: true,
      });
      expect(progress(inbox)?.complete).not.toBe(true);
      inbox.forget();

      // A complete walk downloads Projects; a walk cut short later keeps it.
      const complete = createInbox(graph.native);
      await complete.load();
      await backfilled(complete);
      complete.forget();
      const again = createInbox(rewritingFolders(graph, cut()));
      await again.load();
      await vi.waitFor(async () => {
        await expect(inventoryOf(graph)).resolves.toMatchObject({
          partial: true,
        });
      });
      const kept = await downloaded(graph);
      expect(kept.get(projects)).toStrictEqual(sorted(ids));
      expect(progress(again)?.complete).not.toBe(true);
    },
  );

  it('walks ten thousand folders, and stops at the next', async () => {
    expect.hasAssertions();
    const graph = createGraph(2);
    const exact = createInbox(rewritingFolders(graph, endlessFolders(9900)));
    await exact.load();
    await walkEnded(graph);
    const walked = await inventoryOf(graph);
    expect(walked).not.toHaveProperty('partial');
    expect(walked?.found).toHaveLength(10_000);
    exact.forget();

    const over = createInbox(rewritingFolders(graph, endlessFolders(10_000)));
    await over.load();
    await vi.waitFor(
      async () => {
        await expect(inventoryOf(graph)).resolves.toMatchObject({
          partial: true,
        });
      },
      { timeout: 60_000 },
    );
    const inventory = await inventoryOf(graph);
    expect(inventory?.found).toHaveLength(10_000);
    expect(inventory?.found?.at(-1)).toBe('endless-9999');
  }, 90_000);

  it('stays incomplete when refreshing a known folder inventory is paused', async () => {
    expect.hasAssertions();
    const graph = createGraph(2);
    let refusal: number | undefined = undefined;
    const inbox = createInbox(refusingFolderPages(graph, () => refusal));
    await inbox.load();
    await backfilled(inbox);
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 1, projects);
    refusal = 429;
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)).toStrictEqual({
        downloaded: 0,
        complete: false,
        paused: true,
      });
    });
    refusal = undefined;
    await inbox.load();
    await backfilled(inbox);
    const folders = await downloaded(graph);
    expect(folders.get(projects)).toStrictEqual(ids);
  });

  it('stays incomplete when a newly discovered folder cannot read its total', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    delivered(graph, 2, 'inbox');
    let refusal = false;
    const inbox = createInbox(refusingTotals(graph, () => refusal));
    await inbox.load();
    await backfilled(inbox);
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 1, projects);
    const snapshots: GmailInboxState[] = [];
    const stop = inbox.subscribe(() => snapshots.push(inbox.getSnapshot()));
    refusal = true;
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });
    stop();
    const listed = snapshots
      .map(ready)
      .filter(({ labels }) => labels.some(({ id }) => id === projects));
    expect(listed.length).toBeGreaterThan(0);
    for (const { history } of listed) {
      expect(history).toMatchObject({ downloaded: 2, complete: false });
      expect(history).not.toHaveProperty('total');
    }
    inbox.forget();
    refusal = false;
    const relaunched = createInbox(graph.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect(progress(relaunched)).toStrictEqual({
      downloaded: 3,
      total: 3,
      complete: true,
    });
    const folders = await downloaded(graph);
    expect(folders.get(projects)).toStrictEqual(ids);
  });

  it('resumes after relaunch without rewinding or listing a page twice', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 300, 'inbox');
    let refusal: number | undefined = 503;
    const interrupted = createInbox(refusingAfter(graph, 4, () => refusal));
    await interrupted.load();
    // The failed read pauses the backfill until the next synchronization. Each later page lists
    // from the oldest receipt before it, so its first message was listed already.
    await vi.waitFor(() => {
      expect(progress(interrupted)).toStrictEqual({
        downloaded: 197,
        total: 300,
        complete: false,
        paused: true,
      });
    });
    interrupted.forget();
    refusal = undefined;
    const earlier = historyListings(graph);

    const relaunched = createInbox(graph.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect(progress(relaunched)).toStrictEqual({
      downloaded: 300,
      total: 300,
      complete: true,
    });
    const resumed = historyListings(graph).slice(earlier.length);
    // The relaunch begins at the failed page; no earlier page is listed again.
    expect(resumed.filter((entry) => earlier.includes(entry))).toStrictEqual(
      [],
    );
    expect(
      historyListings(graph).filter((entry) => entry.startsWith('inbox')),
    ).toHaveLength(7);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted(ids));
  });

  it('keeps new, moved, deleted and read mail current during and after the pass', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 300, 'inbox');
    const projectIds = delivered(graph, 60, projects);
    let refusal: number | undefined = 503;
    const inbox = createInbox(refusingAfter(graph, 4, () => refusal));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });
    // Older mail already listed and mail the pass has yet to list both change.
    const [oldest = '', older = '', old = ''] = ids;
    const [listedMoved = ''] = ids.slice(-1);
    graph.move(listedMoved, projects);
    graph.purge(old);
    graph.markRead(oldest);
    graph.move(older, 'deleteditems');
    const arrival = graph.deliver({ subject: 'Arrival' });
    refusal = undefined;
    await inbox.load();
    await backfilled(inbox);
    const expected = ids.filter(
      (id) => ![listedMoved, old, older].includes(id),
    );
    let folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted([...expected, arrival]));
    expect(folders.get(projects)).toStrictEqual(
      sorted([...projectIds, listedMoved]),
    );

    // Later changes reach the complete history through each folder's delta link.
    graph.move(arrival, projects);
    await inbox.load();
    await vi.waitFor(async () => {
      folders = await downloaded(graph);
      expect(folders.get(projects)).toContain(arrival);
    });
    expect(folders.get('INBOX')).toStrictEqual(sorted(expected));
    expect(progress(inbox)?.complete).toBe(true);
  });

  it('keeps the last pass counted and resumes an expired delta replacement after relaunch', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const [oldest = '', ...kept] = delivered(graph, 250, 'inbox');
    delivered(graph, 1, 'sentitems');
    delivered(graph, 1, 'archive');
    let refusal: number | undefined = undefined;
    const inbox = createInbox(refusingAfter(graph, 2, () => refusal));
    await inbox.load();
    await backfilled(inbox);
    graph.expireDelta();
    const arrivals = delivered(graph, 2, 'inbox');
    graph.requests.length = 0;
    const shown = shownCounts(inbox);
    onTestFinished(shown.stop);
    refusal = 429;
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)).toStrictEqual({
        downloaded: 252,
        total: 252,
        complete: false,
        paused: true,
      });
    });
    shown.stop();
    inbox.forget();
    expect(inboxPages(graph)).toBe(2);
    const earlier = historyListings(graph);
    graph.purge(oldest);

    const relaunched = createInbox(graph.native);
    await relaunched.showSaved();
    expect(progress(relaunched)).toMatchObject({
      downloaded: 252,
      complete: false,
    });
    const resumed = shownCounts(relaunched);
    onTestFinished(resumed.stop);
    await relaunched.load();
    await backfilled(relaunched);

    const listings = historyListings(graph).slice(earlier.length);
    const folders = await downloaded(graph);
    expect(Math.min(...shown.counts, ...resumed.counts)).toBeGreaterThanOrEqual(
      252,
    );
    expect({
      repeated: listings.filter((entry) => earlier.includes(entry)),
      downloaded: progress(relaunched)?.downloaded,
      inbox: folders.get('INBOX'),
    }).toStrictEqual({
      repeated: [],
      downloaded: 253,
      inbox: sorted([...kept, ...arrivals]),
    });
  });

  it('keeps older mail available offline across relaunch after throttling and a refused grant', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    let refusal = 429;
    const inbox = createInbox(refusingAfter(graph, 5, () => refusal));
    await inbox.load();
    // Each page after the first repeats the previous page's oldest receipt.
    await vi.waitFor(() => {
      expect(progress(inbox)).toStrictEqual({
        downloaded: 246,
        total: ids.length,
        complete: false,
        paused: true,
      });
    });

    refusal = 401;
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot())).toMatchObject({
        sync: 'authentication',
        history: { downloaded: 246, complete: false },
      });
    });
    inbox.forget();

    const earlier = historyListings(graph);
    graph.requests.length = 0;
    const relaunched = createInbox(graph.native);
    const visible = () =>
      ready(relaunched.getSnapshot()).messages.map(({ id }) => id);
    await relaunched.showSaved();
    const recent = visible();
    await relaunched.showOlder('INBOX');
    expect({
      recent,
      scrolled: visible(),
      requests: graph.requests,
    }).toStrictEqual({
      recent: ids.slice(0, 200),
      scrolled: ids.slice(0, 246),
      requests: [],
    });

    graph.fail({ status: 401 });
    await relaunched.load();
    expect(ready(relaunched.getSnapshot()).sync).toBe('authentication');
    expect(visible()).toStrictEqual(ids.slice(0, 246));

    await relaunched.load();
    await backfilled(relaunched);
    await relaunched.showOlder('INBOX');
    expect({
      downloaded: progress(relaunched)?.downloaded,
      messages: visible(),
      repeated: historyListings(graph).filter((entry) =>
        earlier.includes(entry),
      ),
    }).toStrictEqual({ downloaded: ids.length, messages: ids, repeated: [] });
  });

  it('downloads a large folder in bounded pages', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 500, 'inbox');
    const inbox = createInbox(graph.native);
    await inbox.load();
    await backfilled(inbox);
    expect(progress(inbox)).toStrictEqual({
      downloaded: 500,
      total: 500,
      complete: true,
    });
    // 50 messages, then 49 new below each page's oldest receipt.
    expect(
      historyListings(graph).filter((entry) => entry.startsWith('inbox')),
    ).toHaveLength(11);
    const folders = await downloaded(graph);
    expect(folders.get('INBOX')).toStrictEqual(sorted(ids));
  });
});

// `graph` serving only the first `allow` gives of the Inbox history's pages, refusing the rest.
const inboxPagesUpTo = (graph: Graph) => {
  let allowed = 0;
  let served = 0;
  return {
    native: {
      ...graph.native,
      graphRequest: (url, owner) => {
        if (/mailFolders\/inbox\/messages\?.*top=50/u.test(url)) {
          if (served >= allowed) {
            return Promise.resolve({ status: 503, body: '{}' });
          }
          served += 1;
        }
        return graph.native.graphRequest(url, owner);
      },
    } satisfies Graph['native'],
    allow: (pages: number) => {
      allowed = pages;
    },
  };
};

// `graph` running `act` once before its first delta read of `folder` after `arm`, and refusing
// every delta read after `refuse`.
const deltaReads = (graph: Graph, folder: string, act: () => void) => {
  let armed = false;
  let refusing = false;
  return {
    native: {
      ...graph.native,
      graphRequest: (url, owner) => {
        const delta = url.includes('/messages/delta');
        if (delta && refusing) {
          return Promise.resolve({ status: 503, body: '{}' });
        }
        if (delta && armed && url.includes(folder)) {
          armed = false;
          act();
        }
        return graph.native.graphRequest(url, owner);
      },
    } satisfies Graph['native'],
    arm: () => {
      armed = true;
    },
    refuse: () => {
      refusing = true;
    },
  };
};

// Holds the next delta read until `release` resolves.
const holdingDelta = (graph: Graph) => {
  const reached = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let holding = false;
  return {
    native: {
      ...graph.native,
      graphRequest: async (url, owner) => {
        if (holding && url.includes('/messages/delta')) {
          holding = false;
          reached.resolve(undefined);
          await release.promise;
        }
        return graph.native.graphRequest(url, owner);
      },
    } satisfies Graph['native'],
    hold: () => {
      holding = true;
      return reached.promise;
    },
    release: () => {
      release.resolve(undefined);
    },
  };
};

// Whether a request reads `folder`'s delta.
const folderDelta = (folder: string) => (url: string) =>
  url.includes(folder) && url.includes('/messages/delta');

// `native` answering each request `matches` selects with `answer` once `arm` is called.
const answering = (
  native: Graph['native'],
  matches: (url: string) => boolean,
  answer: Graph['native']['graphRequest'],
) => {
  let armed = false;
  return {
    native: {
      ...native,
      graphRequest: (url, owner) =>
        armed && matches(url)
          ? answer(url, owner)
          : native.graphRequest(url, owner),
    } satisfies Graph['native'],
    arm: () => {
      armed = true;
    },
    disarm: () => {
      armed = false;
    },
  };
};

// `graph` answering the Inbox history's next rounds with `answer`, by default a refusal, once `from`
// names the saved document. The Inbox and its history share Graph's delta link, and the Inbox's own
// round reads it first.
const laterHistoryRounds = (
  graph: Graph,
  answer: Graph['native']['graphRequest'] = () =>
    Promise.resolve({ status: 503, body: '{}' }),
) => {
  let link: string | undefined = undefined;
  let served = 0;
  return {
    native: {
      ...graph.native,
      graphRequest: (url, owner) => {
        if (url === link) {
          served += 1;
          if (served > 1) {
            return answer(url, owner);
          }
        }
        return graph.native.graphRequest(url, owner);
      },
    } satisfies Graph['native'],
    from: (document: string | null | undefined) => {
      link = savedLinks(document ?? '').graphHistory.folders.find(
        ({ folder }) => folder === 'INBOX',
      )?.link;
    },
    served: () => served,
  };
};

describe('microsoft downloaded history in lists and search', () => {
  // A folder's list; the Inbox is its own.
  const listOf = (inbox: Inbox, label: string) => {
    const state = ready(inbox.getSnapshot());
    return label === 'INBOX'
      ? state
      : state.views?.find((view) => view.label === label);
  };
  // The messages a folder shows; a search under way leaves out those it names as left.
  const shown = (inbox: Inbox, label: string) => {
    const list = listOf(inbox, label);
    return (list?.messages ?? []).flatMap(({ id }) =>
      list?.searchLeft?.includes(id) === true ? [] : [id],
    );
  };

  const defined = <A>(value: A | undefined) => {
    if (value === undefined) {
      throw new Error('Expected a value');
    }
    return value;
  };

  // A folder's saved history, by default the Inbox's.
  const folderHistory = async (graph: Graph, folder = 'INBOX') => {
    const scope = await graph.native.openMailbox();
    return defined(
      savedHistory(scope.document ?? '').graphHistory.folders.find(
        (entry) => entry.folder === folder,
      )?.history,
    );
  };

  // A complete history of `inbox` and `projects` folders, once the oldest Inbox message moved to
  // Projects in Outlook after its history was downloaded. Returns each folder's IDs newest first.
  const movedAfterBackfill = async (graph: Graph, inbox: Inbox) => {
    const projects = graph.createFolder('Projects');
    const inboxIds = delivered(graph, 300, 'inbox').toReversed();
    const projectIds = delivered(graph, 400, projects).toReversed();
    delivered(graph, 230, 'deleteditems');
    await inbox.load();
    await inbox.openView(projects);
    await inbox.openView('TRASH');
    await backfilled(inbox);
    const moved = defined(inboxIds.at(-1));
    graph.move(moved, projects);
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get(projects)).toContain(moved);
    });
    return { projects, inboxIds, projectIds, moved };
  };

  it('discards a paused download when Outlook replaces a folder with one of the same name', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const original = graph.createFolder('Projects');
    const oldIds = delivered(graph, 100, original);
    // Let the three empty standard folders and the first page of Projects through.
    const interrupted = createInbox(refusingAfter(graph, 4, () => 503));
    await interrupted.load();
    await vi.waitFor(() => {
      expect(progress(interrupted)?.paused).toBe(true);
    });
    const partial = await downloaded(graph);
    expect(partial.get(original)).toStrictEqual(sorted(oldIds.slice(-50)));
    interrupted.forget();

    graph.deleteFolder(original);
    const replacement = graph.createFolder('Projects');
    const ids = delivered(graph, 260, replacement);
    const relaunched = createInbox(graph.native);
    await relaunched.load();
    await backfilled(relaunched);
    const folders = await downloaded(graph);
    expect(folders.has(original)).toBe(false);
    expect(folders.get(replacement)).toStrictEqual(sorted(ids));

    await relaunched.openView(replacement);
    await relaunched.showOlder(replacement, Infinity);
    expect(shown(relaunched, replacement)).toStrictEqual(ids.toReversed());
  });

  it('rejects a pending move from downloaded history when Outlook recreates the destination by name', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 300, 'inbox').toReversed();
    const inbox = createInbox(refusingAfter(graph, 5, () => 503));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });
    await inbox.showOlder('INBOX');
    const older = defined(ready(inbox.getSnapshot()).messages.at(200));
    graph.failModify({ code: 'unavailable' });
    const move = gmailAction.move(projects);
    await inbox.organize(older, move);
    expect(shown(inbox, 'INBOX')).not.toContain(older.id);
    inbox.forget();

    graph.deleteFolder(projects);
    const replacement = graph.createFolder('Projects');
    const own = delivered(graph, 1, replacement);
    const earlier = historyListings(graph);
    const relaunched = createInbox(graph.native);
    await relaunched.showSaved();
    expect(ready(relaunched.getSnapshot()).pending).toBe(1);
    await relaunched.load();
    await backfilled(relaunched);
    expect(ready(relaunched.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected', action: move },
    });
    await relaunched.showOlder('INBOX', 100);
    const folders = await downloaded(graph);
    const attempt = { message: older.id, folder: projects };
    expect({
      attempts: graph.modifies,
      repeated: historyListings(graph)
        .slice(earlier.length)
        .filter((page) => earlier.includes(page)),
      inbox: shown(relaunched, 'INBOX'),
      projects: folders.get(replacement),
    }).toStrictEqual({
      attempts: [attempt, attempt],
      repeated: [],
      inbox: ids,
      projects: own,
    });
  });

  it('searches a folder through its whole downloaded history, asking Microsoft nothing', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const inbox = createInbox(graph.native);
    const { inboxIds, moved } = await movedAfterBackfill(graph, inbox);
    expect(shown(inbox, 'INBOX')).toStrictEqual(inboxIds.slice(0, 200));
    const asked = graph.requests.length;

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    end();

    // Mail moved away in Outlook is no longer shown where it was.
    expect(shown(inbox, 'INBOX')).toStrictEqual(
      inboxIds.filter((id) => id !== moved),
    );
    expect(graph.requests).toHaveLength(asked);
  });

  it('keeps a completed Inbox download when another store saves a late history page', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const reached = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    onTestFinished(() => release.resolve(undefined));
    // Let only the first page through so a lost checkpoint cannot heal by downloading again.
    const held = answering(
      refusingAfter(graph, 0, () => 503),
      (url) => new URL(url).searchParams.get('$top') === '50',
      async (...args) => {
        held.disarm();
        const page = await graph.native.graphRequest(...args);
        reached.resolve(undefined);
        await release.promise;
        return page;
      },
    );
    held.arm();
    const slow = createInbox(held.native);
    await slow.load();
    await reached.promise;

    const other = createInbox(graph.native);
    await other.load();
    await backfilled(other);
    other.forget();
    release.resolve(undefined);
    await vi.waitFor(() => {
      expect(progress(slow)?.paused).toBe(true);
    });
    slow.forget();

    const asked = graph.requests.length;
    const cache = await graph.native.openMailbox();
    const offline = createInbox({
      ...graph.native,
      openMailbox: () => Promise.resolve({ ...cache, availability: 'retry' }),
    });
    await offline.load();
    expect(progress(offline)).toMatchObject({
      complete: true,
      downloaded: ids.length,
    });
    expect(shown(offline, 'INBOX')).toStrictEqual(ids.slice(0, 200));
    await offline.showOlder('INBOX', Infinity);
    expect(shown(offline, 'INBOX')).toStrictEqual(ids);
    expect(graph.requests).toHaveLength(asked);
  });

  it('scrolls each folder through its own downloaded history, leaving Deleted Items out', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const inbox = createInbox(graph.native);
    const { projects, projectIds, moved } = await movedAfterBackfill(
      graph,
      inbox,
    );
    // A selected message after a move belongs only to its new folder. Restoring
    // one row in the next page must not skip the intervening mail or repeat it.
    await inbox.showOlder('INBOX', { id: moved });
    expect({
      movedInInbox: shown(inbox, 'INBOX').includes(moved),
      projects: shown(inbox, projects),
    }).toStrictEqual({
      movedInInbox: false,
      projects: projectIds.slice(0, 200),
    });
    const selected = defined(projectIds.at(240));
    await inbox.showOlder(projects, { id: selected });
    expect(shown(inbox, projects)).toStrictEqual([
      ...projectIds.slice(0, 200),
      selected,
    ]);

    // Scrolling past the cached messages reveals downloaded pages until 50 more show: Graph's
    // pages hold 50, then 49 new below each page's oldest receipt.
    await inbox.showOlder(projects);
    expect(shown(inbox, projects)).toStrictEqual(projectIds.slice(0, 295));
    await inbox.showOlder(projects, Infinity);
    expect(shown(inbox, projects)).toStrictEqual([...projectIds, moved]);

    await inbox.showOlder('TRASH', Infinity);
    expect(shown(inbox, 'TRASH')).toHaveLength(200);
  });

  it('leaves out of search mail the folder cache saw leave before its history did', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const history = laterHistoryRounds(graph);
    const inbox = createInbox(history.native);
    await inbox.load();
    await backfilled(inbox);
    const scope = await graph.native.openMailbox();
    history.from(scope.document);
    // Moved in Outlook: the Inbox's round sees it go, then its history's round is refused.
    const moved = defined(ids.at(1));
    graph.move(moved, 'archive');
    await inbox.load();
    await vi.waitFor(() => {
      expect(history.served()).toBe(2);
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    end();

    expect(shown(inbox, 'INBOX')).toStrictEqual(
      ids.filter((id) => id !== moved),
    );
  });

  it('searches the mail a listing after an expired link found below the newest it saves', async () => {
    expect.hasAssertions();
    // Pages of 49, so the listing's last page, ending it, holds the oldest five.
    const graph = withNativeHistory(createSyntheticGraph({ pageSize: 49 }));
    const ids = delivered(graph, 200, 'inbox');
    // Delta reads after the Inbox's expired one are refused, so only its listing reads the change.
    const reads = deltaReads(graph, 'inbox', () => {
      reads.refuse();
    });
    const inbox = createInbox(reads.native);
    await inbox.load();
    await backfilled(inbox);
    // Newer mail pushes the oldest saved rows below the listing's newest 200.
    const arrivals = delivered(graph, 5, 'inbox');
    graph.expireDelta();
    reads.arm();
    await inbox.load();
    await vi.waitFor(() => {
      expect(shown(inbox, 'INBOX')).toContain(arrivals.at(-1));
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = shown(inbox, 'INBOX');
    end();

    expect(searched).toStrictEqual([...ids, ...arrivals].toReversed());
  });

  it('leaves out of search cached mail its history saw leave before the cache did, which the list keeps (#3958)', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    // Deleted in Outlook after the Inbox's round, before its history's.
    const moved = defined(ids.at(1));
    const history = laterHistoryRounds(graph, (url, owner) => {
      graph.move(moved, 'deleteditems');
      return graph.native.graphRequest(url, owner);
    });
    const inbox = createInbox(history.native);
    await inbox.load();
    await backfilled(inbox);
    const scope = await graph.native.openMailbox();
    history.from(scope.document);
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get('INBOX')).not.toContain(moved);
    });
    expect(shown(inbox, 'INBOX')).toStrictEqual(ids.slice(0, 200));

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = shown(inbox, 'INBOX');
    // Every window shares the list, so one that is not searching still lists the unread row.
    const listed = listOf(inbox, 'INBOX');
    end();

    expect(searched).toStrictEqual(ids.filter((id) => id !== moved));
    expect([
      listed?.messages.find(({ id }) => id === moved)?.unread,
      listed?.searchLeft,
    ]).toStrictEqual([true, [moved]]);
  });

  it('searches mail a listing found below the newest it saves after its removal was folded', async () => {
    expect.hasAssertions();
    // Pages of 49, so the listing's last page holds the oldest message.
    const graph = withNativeHistory(createSyntheticGraph({ pageSize: 49 }));
    const ids = delivered(graph, 200, 'inbox');
    const oldest = defined(ids.at(0));
    // Delta reads after the Inbox's expired one are refused, so only its listing reads the return.
    const reads = deltaReads(graph, 'inbox', () => {
      reads.refuse();
    });
    const inbox = createInbox(reads.native);
    await inbox.load();
    await backfilled(inbox);
    // Moved out with 199 other changes, so the history folds its removal into its segments.
    graph.move(oldest, 'archive');
    for (const id of ids.slice(1)) {
      graph.categorize(id, ['Blue']);
    }
    await inbox.load();
    await vi.waitFor(async () => {
      const saved = await folderHistory(graph);
      const folders = await downloaded(graph);
      expect([
        saved.changes,
        folders.get('INBOX')?.includes(oldest),
      ]).toStrictEqual([[], false]);
    });
    graph.move(oldest, 'inbox');
    const arrivals = delivered(graph, 5, 'inbox');
    graph.expireDelta();
    reads.arm();
    await inbox.load();
    await vi.waitFor(() => {
      expect(shown(inbox, 'INBOX')).toContain(arrivals.at(-1));
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = shown(inbox, 'INBOX');
    end();

    expect(searched).toStrictEqual([...ids, ...arrivals].toReversed());
  });

  it('searches cached mail a refill found returned after its history saw it leave', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const below = defined(ids.at(200));
    const reads = deltaReads(graph, 'inbox', () => undefined);
    // Restored in Outlook as the refill starts; the delta reads after it are refused.
    const refill = answering(
      reads.native,
      (url) => decodeURIComponent(url).includes('receivedDateTime le'),
      (url, owner) => {
        graph.move(below, 'inbox');
        reads.refuse();
        return graph.native.graphRequest(url, owner);
      },
    );
    const inbox = createInbox(refill.native);
    await inbox.load();
    await backfilled(inbox);
    graph.move(below, 'archive');
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get('INBOX')).not.toContain(below);
    });
    // A cached message leaves, so the cache refills from below its oldest row.
    const left = defined(ids.at(0));
    graph.move(left, 'archive');
    refill.arm();
    await inbox.load();
    await vi.waitFor(() => {
      expect(shown(inbox, 'INBOX')).toContain(below);
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = shown(inbox, 'INBOX');
    end();

    expect(searched).toStrictEqual(ids.filter((id) => id !== left));
  });

  it('refills a cache with the rows it has room for, recording no unchanged mail in its history', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const inbox = createInbox(graph.native);
    await inbox.load();
    await backfilled(inbox);
    // A cached message leaves, so the cache refills one row from below its oldest.
    const left = defined(ids.at(0));
    graph.move(left, 'archive');
    await inbox.load();
    await vi.waitFor(() => {
      expect(shown(inbox, 'INBOX')).toContain(ids.at(200));
    });

    const saved = await folderHistory(graph);
    expect(saved.changes.map(({ id }) => id)).toStrictEqual([left]);
  });

  it("searches mail a folder's first listing found returned after its history saw it leave", async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 30, projects).toReversed();
    const moved = defined(ids.at(1));
    // The folder's delta reads are refused once it is opened, so only its listing reads the return.
    const reads = answering(graph.native, folderDelta(projects), () =>
      Promise.resolve({ status: 503, body: '{}' }),
    );
    const inbox = createInbox(reads.native);
    await inbox.load();
    await backfilled(inbox);
    graph.move(moved, 'archive');
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get(projects)).not.toContain(moved);
    });
    graph.move(moved, projects);
    reads.arm();
    await inbox.openView(projects);
    await vi.waitFor(() => {
      expect(shown(inbox, projects)).toContain(moved);
    });

    const end = inbox.searchHistory(projects);
    await inbox.showOlder(projects, Infinity);
    const searched = shown(inbox, projects);
    end();

    expect(searched).toStrictEqual(ids);
  });

  it('searches a cached row a fold marked gone once its history records it back, through a later fold', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 230, projects).toReversed();
    const moved = defined(ids.at(1));
    // The folder's next delta read is refused once; its history's own read after it is not.
    const reads = answering(graph.native, folderDelta(projects), () => {
      reads.disarm();
      return Promise.resolve({ status: 503, body: '{}' });
    });
    const inbox = createInbox(reads.native);
    await inbox.load();
    await inbox.openView(projects);
    await backfilled(inbox);
    // Moved out with 199 other changes, which the history folds while the cache keeps the row.
    graph.move(moved, 'archive');
    for (const id of ids.slice(2, 201)) {
      graph.categorize(id, ['Blue']);
    }
    reads.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      const saved = await folderHistory(graph, projects);
      const folders = await downloaded(graph);
      expect([
        saved.changes,
        folders.get(projects)?.includes(moved),
      ]).toStrictEqual([[], false]);
    });
    // Restored in Outlook; only the history's round reads it back.
    graph.move(moved, projects);
    reads.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get(projects)).toContain(moved);
    });
    // 199 more changes fold the return too, while the cache still keeps the row.
    for (const id of ids.slice(2, 201)) {
      graph.categorize(id, ['Green']);
    }
    reads.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      const saved = await folderHistory(graph, projects);
      expect(saved.changes).toStrictEqual([]);
    });

    const end = inbox.searchHistory(projects);
    await inbox.showOlder(projects, Infinity);
    const searched = shown(inbox, projects);
    end();

    expect(searched).toStrictEqual(ids);
  });

  it.each([
    ['its delta', (graph: Graph, id: string) => graph.move(id, 'inbox')],
    [
      'a listing once its link expired',
      (graph: Graph, id: string) => {
        graph.expireDelta();
        graph.move(id, 'inbox');
      },
    ],
  ])(
    'searches cached mail that returned after its history saw it leave, read by %s',
    async (_, restore) => {
      expect.hasAssertions();
      const graph = createGraph();
      const ids = delivered(graph, 260, 'inbox').toReversed();
      // Deleted in Outlook after the Inbox's round, before its history's, which records it leaving.
      const moved = defined(ids.at(1));
      let answer: Graph['native']['graphRequest'] = (url, owner) => {
        graph.move(moved, 'deleteditems');
        return graph.native.graphRequest(url, owner);
      };
      const history = laterHistoryRounds(graph, (url, owner) =>
        answer(url, owner),
      );
      const inbox = createInbox(history.native);
      await inbox.load();
      await backfilled(inbox);
      const backfill = await graph.native.openMailbox();
      history.from(backfill.document);
      await inbox.load();
      await vi.waitFor(async () => {
        const folders = await downloaded(graph);
        expect(folders.get('INBOX')).not.toContain(moved);
      });
      // Restored in Outlook; the Inbox's round reads it back, then its history's is refused.
      answer = () => Promise.resolve({ status: 503, body: '{}' });
      const scope = await graph.native.openMailbox();
      history.from(scope.document);
      restore(graph, moved);
      await inbox.load();
      await vi.waitFor(() => {
        expect(history.served()).toBe(3);
      });

      const end = inbox.searchHistory('INBOX');
      await inbox.showOlder('INBOX', Infinity);
      const searched = shown(inbox, 'INBOX');
      end();

      expect(searched).toStrictEqual(ids);
    },
  );

  it('searches mail the folder cache saw return before its history did', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const history = laterHistoryRounds(graph);
    const inbox = createInbox(history.native);
    await inbox.load();
    await backfilled(inbox);
    const scope = await graph.native.openMailbox();
    history.from(scope.document);
    // Deleted and restored in Outlook, one among the newest 200 and one older, while every
    // history round is refused.
    const returned = [defined(ids.at(1)), defined(ids.at(-1))];
    for (const id of returned) {
      graph.move(id, 'deleteditems');
    }
    await inbox.load();
    await vi.waitFor(() => {
      expect(history.served()).toBe(2);
    });
    for (const id of returned) {
      graph.move(id, 'inbox');
    }
    await inbox.load();
    await vi.waitFor(() => {
      expect(history.served()).toBe(3);
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    end();

    expect(shown(inbox, 'INBOX')).toStrictEqual(ids);
  });

  it('searches mail its history saved after the folder cache had listed', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    // Delivered between the Inbox's round and its history's, which saves it.
    let arrival: string | undefined = undefined;
    const history = laterHistoryRounds(graph, (url, owner) => {
      arrival ??= graph.deliver({ subject: 'Between rounds' });
      return graph.native.graphRequest(url, owner);
    });
    const inbox = createInbox(history.native);
    await inbox.load();
    await backfilled(inbox);
    const scope = await graph.native.openMailbox();
    history.from(scope.document);
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get('INBOX')).toContain(arrival);
    });
    expect(shown(inbox, 'INBOX')).toStrictEqual(ids.slice(0, 200));

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    end();

    expect(shown(inbox, 'INBOX')).toStrictEqual([arrival, ...ids]);
  });

  it('keeps restored mail a paused download has not reached searchable through a fold', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const restored = delivered(graph, 260, 'deleteditems').toReversed();
    const ids = delivered(graph, 400, 'inbox').toReversed();
    const history = inboxPagesUpTo(graph);
    history.allow(2);
    const inbox = createInbox(history.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
    });
    // Restored in Outlook below the pages downloaded, so the fold holds every one.
    for (const id of restored) {
      graph.move(id, 'inbox');
    }
    await inbox.load();
    await vi.waitFor(async () => {
      const saved = await folderHistory(graph);
      expect(saved.held).toBe(260);
    });

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = shown(inbox, 'INBOX');
    // A body opened from a row only search shows is kept with the folder history too.
    const onlyInSearch = defined(restored.at(-1));
    await inbox.readMessage(onlyInSearch);
    end();
    expect(searched).toStrictEqual([...ids.slice(0, 200), ...restored]);
    const scope = await graph.native.openMailbox();
    const { stored } = await graph.native.listMessageBodies(scope, [
      onlyInSearch,
    ]);
    expect(stored).toStrictEqual([onlyInSearch]);

    // The download lists all but the oldest 22, which the next fold still holds.
    history.allow(13);
    await inbox.load();
    await vi.waitFor(async () => {
      const saved = await folderHistory(graph);
      expect([saved.changes.length, saved.held]).toStrictEqual([22, 22]);
    });
  });

  it('retries Mark as Read after Outlook moves older mail during a paused download', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const ids = delivered(graph, 301, 'inbox').toReversed();
    const newer = delivered(graph, 210, projects).toReversed();
    const inbox = createInbox(refusingAfter(graph, 5, () => 503));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });

    await inbox.showOlder('INBOX');
    const older = defined(ready(inbox.getSnapshot()).messages.at(200));
    expect(older.unread).toBe(true);
    graph.failModify({ code: 'unavailable' });
    await inbox.organize(older, gmailAction.read);
    inbox.forget();

    graph.move(older.id, projects);
    const reopened = createInbox(graph.native);
    await reopened.showSaved();
    expect(ready(reopened.getSnapshot()).pending).toBe(1);
    await reopened.load();
    await backfilled(reopened);
    expect({
      pending: ready(reopened.getSnapshot()).pending,
      attempts: graph.modifies,
    }).toStrictEqual({
      pending: 0,
      attempts: [
        { message: older.id, read: true },
        { message: older.id, read: true },
      ],
    });

    await reopened.openView(projects);
    await reopened.showOlder('INBOX', Infinity);
    await reopened.showOlder(projects, Infinity);
    expect({
      inbox: shown(reopened, 'INBOX'),
      projects: shown(reopened, projects),
      unread: listOf(reopened, projects)?.messages.at(-1)?.unread,
    }).toStrictEqual({
      inbox: ids.filter((id) => id !== older.id),
      projects: [...newer, older.id],
      unread: false,
    });
  });

  it('keeps a revealed row read when another folder caches a stale copy of it', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const moved = defined(delivered(graph, 1, 'inbox').at(0));
    delivered(graph, 260, projects);
    const reads = deltaReads(graph, projects, () => {
      graph.move(moved, projects);
    });
    const inbox = createInbox(reads.native);
    await inbox.load();
    await inbox.openView(projects);
    await backfilled(inbox);
    // Moved in Outlook once the Inbox's round ended, so its cache keeps a stale copy.
    reads.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get(projects)).toContain(moved);
    });
    await inbox.showOlder(projects, Infinity);
    const row = defined(
      ready(inbox.getSnapshot())
        .views?.find(({ label }) => label === projects)
        ?.messages.find(({ id }) => id === moved),
    );
    expect(row.unread).toBe(true);

    reads.refuse();
    await inbox.organize(row, gmailAction.read);

    const state = ready(inbox.getSnapshot());
    expect({
      pending: state.pending,
      unread: state.views
        ?.find(({ label }) => label === projects)
        ?.messages.find(({ id }) => id === moved)?.unread,
    }).toStrictEqual({ pending: 0, unread: false });
  });

  it("keeps a body opened from a folder's downloaded history across a relaunch until its message leaves that folder", async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const oldest = defined(delivered(graph, 260, projects).at(0));
    const inbox = createInbox(graph.native);
    await inbox.load();
    await inbox.openView(projects);
    await backfilled(inbox);
    await inbox.showOlder(projects, Infinity);
    await inbox.readMessage(oldest);
    inbox.forget();

    // Synchronization prunes bodies outside the cached views; this one stays with its folder history.
    const relaunched = createInbox(graph.native);
    await relaunched.load();
    await relaunched.showOlder(projects, Infinity);
    const asked = graph.requests.length;
    await relaunched.readMessage(oldest);

    expect(relaunched.messageBody(oldest)?.kind).toBe('ready');
    expect(
      graph.requests
        .slice(asked)
        .filter(({ pathname }) => pathname.includes(oldest)),
    ).toStrictEqual([]);
    // Saved-body search reads the bodies savedBodies names.
    await expect(relaunched.savedBodies([oldest])).resolves.toStrictEqual(
      new Set([oldest]),
    );

    graph.move(oldest, 'deleteditems');
    await relaunched.load();
    const scope = await graph.native.openMailbox();
    // Inspect physical membership: savedBodies leaves out messages no list shows.
    const { stored } = await graph.native.listMessageBodies(scope, [oldest]);
    expect(stored).toStrictEqual([]);
  });

  it('keeps an opened folder history body when synchronization rebases over its retention record', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const oldest = defined(delivered(graph, 260, projects).at(0));
    const held = holdingDelta(graph);
    const reader = createInbox(held.native);
    const writer = createInbox(held.native);
    await reader.load();
    await reader.openView(projects);
    await backfilled(reader);
    await reader.showOlder(projects, Infinity);

    // The writer commits new mail over the document the reader saves the body's record in.
    graph.deliver({ subject: 'Arrives during the read', folder: 'inbox' });
    const reached = held.hold();
    const syncing = writer.load();
    await reached;
    await reader.readMessage(oldest);
    held.release();
    await syncing;

    const scope = await graph.native.openMailbox();
    const { stored } = await graph.native.listMessageBodies(scope, [oldest]);
    expect(stored).toStrictEqual([oldest]);
  });

  it('keeps a body opened from a folder history while another folder caches a stale copy', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const projects = graph.createFolder('Projects');
    const moved = defined(delivered(graph, 1, 'inbox').at(0));
    delivered(graph, 260, projects);
    const reads = deltaReads(graph, projects, () => {
      graph.move(moved, projects);
    });
    const inbox = createInbox(reads.native);
    await inbox.load();
    await inbox.openView(projects);
    await backfilled(inbox);
    // Moved in Outlook once the Inbox's round ended, so its cache keeps a stale copy.
    reads.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      const folders = await downloaded(graph);
      expect(folders.get(projects)).toContain(moved);
    });
    await inbox.showOlder(projects, Infinity);
    await inbox.readMessage(moved);

    // The Inbox's next round drops its stale copy; Projects' history keeps the body.
    graph.deliver({ subject: 'Next Inbox round', folder: 'inbox' });
    await inbox.load();
    expect(shown(inbox, 'INBOX')).not.toContain(moved);
    const scope = await graph.native.openMailbox();
    const { stored } = await graph.native.listMessageBodies(scope, [moved]);
    expect(stored).toStrictEqual([moved]);
  });

  it('reconciles a lost Archive reply for older mail without restarting the download', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 300, 'inbox');
    const inbox = createInbox(refusingAfter(graph, 5, () => 503));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)?.paused).toBe(true);
    });

    // The first row beyond the newest 200 lives only in the unfinished history.
    await inbox.showOlder('INBOX');
    const older = defined(ready(inbox.getSnapshot()).messages.at(200));
    graph.failModify({ lost: true });
    await inbox.organize(older, gmailAction.archive);
    expect(graph.folderOf(older.id)).toBe('archive');
    inbox.forget();

    const earlier = historyListings(graph);
    graph.requests.length = 0;
    const relaunched = createInbox(graph.native);
    await relaunched.showSaved();
    expect(ready(relaunched.getSnapshot()).pending).toBe(1);
    await relaunched.load();
    await backfilled(relaunched);

    const resumed = historyListings(graph);
    expect(resumed.filter((entry) => earlier.includes(entry))).toStrictEqual(
      [],
    );
    const folders = await downloaded(graph);
    expect({
      placementChecked: graph.requests.some(
        ({ href }) =>
          href ===
          `https://graph.microsoft.com/v1.0/me/messages/${older.id}?$select=id,parentFolderId,isRead,categories`,
      ),
      pending: ready(relaunched.getSnapshot()).pending,
      moves: graph.modifies.length,
      inbox: folders.get('INBOX'),
      archive: folders.get('ARCHIVE'),
    }).toStrictEqual({
      placementChecked: true,
      pending: 0,
      moves: 1,
      inbox: sorted(ids.filter((id) => id !== older.id)),
      archive: [older.id],
    });
  });

  it('recovers a lost Move to Inbox reply for mail older than the paused download', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const [left, restored] = delivered(graph, 2, 'deleteditems');
    const newer = delivered(graph, 260, 'inbox').toReversed();
    const inbox = createInbox(refusingAfter(graph, 1, () => 503));
    await inbox.load();
    await vi.waitFor(() => {
      expect(progress(inbox)).toMatchObject({ downloaded: 50, paused: true });
    });
    await inbox.openView('TRASH');
    const deleted = defined(
      listOf(inbox, 'TRASH')?.messages.find(({ id }) => id === restored),
    );
    graph.failModify({ lost: true });
    await inbox.organize(deleted, gmailAction.restore('TRASH'));
    expect(graph.folderOf(deleted.id)).toBe('inbox');
    inbox.forget();

    const earlier = historyListings(graph);
    const relaunched = createInbox(graph.native);
    await relaunched.showSaved();
    expect(ready(relaunched.getSnapshot()).pending).toBe(1);
    await relaunched.load();
    await backfilled(relaunched);
    await relaunched.showOlder('INBOX');

    const resumed = historyListings(graph).slice(earlier.length);
    expect(resumed.filter((entry) => earlier.includes(entry))).toStrictEqual(
      [],
    );
    expect({
      pending: ready(relaunched.getSnapshot()).pending,
      moves: graph.modifies,
      inbox: shown(relaunched, 'INBOX'),
      deleted: shown(relaunched, 'TRASH'),
    }).toStrictEqual({
      pending: 0,
      moves: [{ message: restored, folder: 'inbox' }],
      inbox: [...newer, restored],
      deleted: [left],
    });
  });

  it('marks read and archives revealed mail, which stays settled after a reload', async () => {
    expect.hasAssertions();
    const graph = createGraph();
    const ids = delivered(graph, 260, 'inbox').toReversed();
    const inbox = createInbox(graph.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.showOlder('INBOX', Infinity);
    const revealed = ready(inbox.getSnapshot()).messages;
    expect(revealed.map(({ id }) => id)).toStrictEqual(ids);
    const toRead = defined(
      revealed.slice(0, -1).findLast(({ unread }) => unread),
    );
    const toArchive = defined(revealed.at(-1));

    await inbox.organize(toRead, gmailAction.read);
    await inbox.organize(toArchive, gmailAction.archive);
    await inbox.load();

    const state = ready(inbox.getSnapshot());
    expect({
      pending: state.pending,
      shown: state.messages.map(({ id }) => id),
      unread: state.messages.find(({ id }) => id === toRead.id)?.unread,
    }).toStrictEqual({
      pending: 0,
      shown: ids.filter((id) => id !== toArchive.id),
      unread: false,
    });
    expect(graph.folderOf(toArchive.id)).toBe('archive');
  });
});
