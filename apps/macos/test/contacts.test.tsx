import { act, renderHook, waitFor } from '@testing-library/react-native';

import { useContactAddresses } from '../src/contacts.ts';
import { appleContacts, unwiredContacts } from './native-contacts.ts';

type Props = Readonly<{ reading: boolean; ask: boolean; attempt: number }>;

describe('Contacts addresses', () => {
  it('drops a superseded read, forgets addresses when reading stops and asks only when asking', async () => {
    expect.hasAssertions();
    const ana = { sender: 'Ana Kovač', address: 'ana@example.invalid' };
    Object.assign(appleContacts, { granted: true, addresses: [ana] });
    let finish: (addresses: typeof appleContacts.addresses) => void = () =>
      undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the first read until a newer one has finished.
    const held = new Promise<typeof appleContacts.addresses>((resolve) => {
      finish = resolve;
    });
    jest.spyOn(unwiredContacts, 'addresses').mockReturnValueOnce(held);
    const { requests } = appleContacts;
    const app = await renderHook(
      ({ reading, ask, attempt }: Props) =>
        useContactAddresses(reading, ask, attempt),
      { initialProps: { reading: true, ask: false, attempt: 0 } },
    );
    try {
      await app.rerender({ reading: true, ask: false, attempt: 1 });
      await waitFor(() => {
        expect(app.result.current).toStrictEqual({
          addresses: [ana],
          failed: false,
          settled: true,
        });
      });
      // The first read, from before access was granted, finishes last and changes nothing.
      await act(async () => {
        finish([]);
      });
      expect(app.result.current.addresses).toStrictEqual([ana]);
      expect(app.result.current.settled).toBe(true);
      await app.rerender({ reading: false, ask: false, attempt: 1 });
      expect(app.result.current.addresses).toStrictEqual([]);
      expect(appleContacts.requests).toBe(requests);
      // Reading without asking left access unasked, so the first asking read asks.
      await app.rerender({ reading: true, ask: true, attempt: 1 });
      await waitFor(() => {
        expect(app.result.current.addresses).toStrictEqual([ana]);
      });
      expect(appleContacts.requests).toBe(requests + 1);
    } finally {
      jest.restoreAllMocks();
      Object.assign(appleContacts, { granted: false, addresses: [] });
      await app.unmount();
    }
  });
});
