import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';

// Outlook's category list, read when the connection holds `MailboxSettings.Read` (#3091).
const categoriesPath = '/v1.0/me/outlook/masterCategories';

const categoriesInbox = () => {
  const graph = createSyntheticGraph();
  const answers: unknown[] = [];
  const requests: string[] = [];
  const changeAnswers: unknown[] = [];
  const changes: unknown[] = [];
  const reply = (replies: unknown[]) => {
    const next = replies.shift();
    return next instanceof Error ? Promise.reject(next) : Promise.resolve(next);
  };
  const inbox = createInboxStore(
    {
      ...graph.native,
      graphRequest: (url, owner) => {
        if (new URL(url).pathname !== categoriesPath) {
          return graph.native.graphRequest(url, owner);
        }
        requests.push(url);
        return reply(answers);
      },
      graphChangeCategory: (change) => {
        changes.push(change);
        return reply(changeAnswers);
      },
    },
    { provider: 'microsoft-graph' },
  );
  return { inbox, answers, requests, changeAnswers, changes };
};

const answer = (body: unknown, status = 200) => ({
  status,
  body: JSON.stringify(body),
});

describe("reading a Microsoft mailbox's Outlook category list", () => {
  it('reads each category with its colour preset as Graph stores them', async () => {
    expect.hasAssertions();
    const { inbox, answers, requests } = categoriesInbox();
    await inbox.load();
    answers.push(
      answer({
        '@odata.context': 'https://graph.microsoft.com/v1.0/$metadata',
        value: [
          {
            id: '5a9a6aa8-b65f-4357-b1f9-60c6bf6330d8',
            displayName: 'Red category',
            color: 'preset0',
          },
          { id: 'receipts', displayName: 'Receipts', color: 'preset24' },
          // Graph's own table spells the constants with a capital letter.
          { id: 'travel', displayName: 'Travel', color: 'None' },
          { id: 'family', displayName: 'Family', color: 'Preset7' },
        ],
      }),
      answer({ value: [] }),
    );

    await expect(inbox.outlookCategories()).resolves.toStrictEqual({
      kind: 'found',
      categories: [
        {
          id: '5a9a6aa8-b65f-4357-b1f9-60c6bf6330d8',
          displayName: 'Red category',
          color: 'preset0',
        },
        { id: 'receipts', displayName: 'Receipts', color: 'preset24' },
        { id: 'travel', displayName: 'Travel', color: 'none' },
        { id: 'family', displayName: 'Family', color: 'preset7' },
      ],
    });
    await expect(inbox.outlookCategories()).resolves.toStrictEqual({
      kind: 'found',
      categories: [],
    });
    expect(requests).toStrictEqual(
      Array.from(
        { length: 2 },
        () => `https://graph.microsoft.com${categoriesPath}`,
      ),
    );
  });

  it('says why Graph could not answer, and asks for mail again only when mail is refused', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { inbox, answers } = categoriesInbox();
    await inbox.load();
    answers.push(
      answer({
        value: [{ id: 'red', displayName: 'Red category', color: 'preset25' }],
      }),
      answer({ value: [{ id: 'red', displayName: 'Red category' }] }),
      answer({ value: [{ id: 'red', color: 'preset0' }] }),
      // A category a change could not name.
      answer({ value: [{ displayName: 'Red category', color: 'preset0' }] }),
      answer({ categories: [] }),
      answer({}, 503),
      new Error('The request never left this device.'),
      answer({}, 404),
      answer({}, 500),
    );
    for (const reason of [
      'offline',
      'offline',
      'offline',
      'offline',
      'offline',
      'offline',
      'offline',
      'failed',
      'offline',
    ]) {
      await expect(inbox.outlookCategories()).resolves.toStrictEqual({
        kind: 'unavailable',
        reason,
      });
    }
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'current' });

    // A grant without MailboxSettings is refused with 403; mail itself still works.
    answers.push(answer({ error: { code: 'ErrorAccessDenied' } }, 403));
    await expect(inbox.outlookCategories()).resolves.toStrictEqual({
      kind: 'unavailable',
      reason: 'permission',
    });
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'current' });

    // Graph rejecting the token is the mail grant failing, as for any other read.
    answers.push(answer({}, 401));
    await expect(inbox.outlookCategories()).resolves.toStrictEqual({
      kind: 'unavailable',
      reason: 'authentication',
    });
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'authentication' });
  });

  it('reads nothing before the Inbox opens, or for a Gmail mailbox', async () => {
    expect.hasAssertions();
    const { inbox, requests } = categoriesInbox();
    await expect(inbox.outlookCategories()).resolves.toBeUndefined();
    expect(requests).toHaveLength(0);

    const gmail = createInboxStore(createSyntheticGmail().native);
    await gmail.load();
    await expect(gmail.outlookCategories()).resolves.toBeUndefined();
  });

  it('drops an answer or a refusal that arrives after the Inbox closed', async () => {
    expect.hasAssertions();
    const { inbox, answers, requests } = categoriesInbox();
    for (const late of [answer({ value: [] }), answer({}, 403)]) {
      await inbox.load();
      const { promise, resolve } = Promise.withResolvers<unknown>();
      answers.push(promise);
      const reading = inbox.outlookCategories();
      inbox.forget();
      resolve(late);
      await expect(reading).resolves.toBeUndefined();
    }
    expect(requests).toHaveLength(2);
  });
});

// Creating, recolouring and deleting a category, when the connection holds
// `MailboxSettings.ReadWrite` (#3292).
describe("changing a Microsoft mailbox's Outlook category list", () => {
  const stored = (category: Readonly<Record<string, string>>, status = 200) =>
    answer(
      {
        '@odata.context':
          'https://graph.microsoft.com/v1.0/$metadata#users/outlook/masterCategories/$entity',
        ...category,
      },
      status,
    );
  const expenses = {
    id: 'bac262b7-485d-4739-b436-e31467d64fac',
    displayName: 'Project expenses',
  };

  it("creates, recolours and deletes a category, and Graph's answer is what it stored", async () => {
    expect.hasAssertions();
    const { inbox, requests, changeAnswers, changes } = categoriesInbox();
    await inbox.load();
    changeAnswers.push(
      stored({ ...expenses, color: 'preset9' }, 201),
      stored({ ...expenses, color: 'Preset15' }),
      { status: 204, body: '' },
    );

    await expect(
      inbox.changeOutlookCategory({
        displayName: 'Project expenses',
        color: 'preset9',
      }),
    ).resolves.toStrictEqual({
      kind: 'saved',
      category: { ...expenses, color: 'preset9' },
    });
    await expect(
      inbox.changeOutlookCategory({ category: expenses.id, color: 'preset15' }),
    ).resolves.toStrictEqual({
      kind: 'saved',
      category: { ...expenses, color: 'preset15' },
    });
    await expect(
      inbox.changeOutlookCategory({ category: expenses.id }),
    ).resolves.toStrictEqual({ kind: 'deleted' });
    // Each change goes to Graph as it is, and nothing is read first.
    expect(changes).toStrictEqual([
      { displayName: 'Project expenses', color: 'preset9' },
      { category: expenses.id, color: 'preset15' },
      { category: expenses.id },
    ]);
    expect(requests).toHaveLength(0);
  });

  it('changes one category after another', async () => {
    expect.hasAssertions();
    const { inbox, changeAnswers, changes } = categoriesInbox();
    await inbox.load();
    const first = Promise.withResolvers<unknown>();
    changeAnswers.push(first.promise, { status: 204, body: '' });
    const recolour = inbox.changeOutlookCategory({
      category: expenses.id,
      color: 'preset1',
    });
    const deletion = inbox.changeOutlookCategory({ category: expenses.id });
    await vi.waitFor(() => {
      expect(changes).toHaveLength(1);
    });
    first.resolve(stored({ ...expenses, color: 'preset1' }));
    await expect(recolour).resolves.toMatchObject({ kind: 'saved' });
    await expect(deletion).resolves.toStrictEqual({ kind: 'deleted' });
    expect(changes).toHaveLength(2);
  });

  it('says why Graph did not change it, and asks for mail again only when mail is refused', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { inbox, changeAnswers, changes } = categoriesInbox();
    await inbox.load();
    changeAnswers.push(
      // A grant without MailboxSettings.ReadWrite; mail itself still works.
      answer({ error: { code: 'ErrorAccessDenied' } }, 403),
      // Graph refuses the change, or the category is gone.
      answer({ error: { code: 'ErrorInvalidRequest' } }, 400),
      answer({}, 404),
      answer({}, 503),
      new Error('The request never left this device.'),
      // A success Graph did not answer as documented, or a category it did not describe.
      stored({ ...expenses, color: 'preset9' }),
      stored({ displayName: 'Project expenses', color: 'preset9' }, 201),
    );
    for (const reason of [
      'permission',
      'failed',
      'failed',
      'offline',
      'offline',
      'offline',
      'offline',
    ]) {
      await expect(
        inbox.changeOutlookCategory({
          displayName: 'Project expenses',
          color: 'preset9',
        }),
      ).resolves.toStrictEqual({ kind: 'unavailable', reason });
    }
    // A deletion is answered only by 204.
    changeAnswers.push(answer({}, 200));
    await expect(
      inbox.changeOutlookCategory({ category: expenses.id }),
    ).resolves.toStrictEqual({ kind: 'unavailable', reason: 'offline' });
    expect(changes).toHaveLength(8);
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'current' });

    changeAnswers.push(answer({}, 401));
    await expect(
      inbox.changeOutlookCategory({ category: expenses.id }),
    ).resolves.toStrictEqual({ kind: 'unavailable', reason: 'authentication' });
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'authentication' });
  });

  it('changes nothing before the Inbox opens, or for a Gmail mailbox', async () => {
    expect.hasAssertions();
    const { inbox, changes } = categoriesInbox();
    await expect(
      inbox.changeOutlookCategory({ category: expenses.id }),
    ).resolves.toBeUndefined();
    expect(changes).toHaveLength(0);

    const gmail = createInboxStore(createSyntheticGmail().native);
    await gmail.load();
    await expect(
      gmail.changeOutlookCategory({ category: expenses.id }),
    ).resolves.toBeUndefined();
  });

  it('drops an answer after the Inbox closed, and sends no change it closed before', async () => {
    expect.hasAssertions();
    const { inbox, changeAnswers, changes } = categoriesInbox();
    for (const [index, late] of [
      { status: 204, body: '' },
      answer({}, 403),
    ].entries()) {
      await inbox.load();
      const { promise, resolve } = Promise.withResolvers<unknown>();
      changeAnswers.push(promise);
      const changing = inbox.changeOutlookCategory({ category: expenses.id });
      const queued = inbox.changeOutlookCategory({
        category: expenses.id,
        color: 'none',
      });
      await vi.waitFor(() => {
        expect(changes).toHaveLength(index + 1);
      });
      inbox.forget();
      resolve(late);
      await expect(changing).resolves.toBeUndefined();
      await expect(queued).resolves.toBeUndefined();
    }
    expect(changes).toHaveLength(2);
  });
});
