// A connected Product Account with the IMAP connection `imap-connection` and any others named.
export const imapRegistration = (...others: readonly string[]) => ({
  getSnapshot: () => ({
    busy: false,
    failed: false,
    snapshot: {
      kind: 'connected' as const,
      productAccountId: 'account',
      signInProvider: 'apple' as const,
      mailboxes: JSON.stringify(
        ['imap-connection', ...others].map((id) => ({
          id,
          address: 'alex@example.invalid',
          provider: 'imap',
          imap: { host: 'imap.example.invalid', port: 993, username: 'alex' },
          state: 'connected',
        })),
      ),
    },
  }),
  subscribe: () => () => undefined,
});
