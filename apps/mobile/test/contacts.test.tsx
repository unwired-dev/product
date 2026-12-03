import { renderHook, waitFor } from '@testing-library/react-native';

import { useContactAddresses } from '../src/contacts.ts';
import { appleContacts } from './contacts.ts';

describe('Contacts addresses', () => {
  it('asks for access on the first asking read after reading without asking', async () => {
    expect.hasAssertions();
    const { requests } = appleContacts;
    const app = await renderHook(
      ({ ask }: Readonly<{ ask: boolean }>) => useContactAddresses(true, ask),
      { initialProps: { ask: false } },
    );
    try {
      await waitFor(() => {
        expect(app.result.current.settled).toBe(true);
      });
      expect(appleContacts.requests).toBe(requests);
      await app.rerender({ ask: true });
      await waitFor(() => {
        expect(appleContacts.requests).toBe(requests + 1);
      });
    } finally {
      await app.unmount();
    }
  });
});
