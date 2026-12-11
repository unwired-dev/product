// The Settings destinations both clients offer, and the sidebar's groups of them below the account
// item, in the design's order.
export type SettingsDestination =
  | 'account'
  | 'mailboxes'
  | 'profiles'
  | 'connections'
  | 'signatures'
  | 'templates'
  | 'notifications'
  | 'blockedSenders'
  | 'reading'
  | 'appearance'
  | 'language'
  | 'privacy'
  | 'errorReporting';

export const settingsSections = [
  {
    title: 'accounts',
    items: [
      { id: 'mailboxes', icon: 'at' },
      { id: 'profiles', icon: 'person.crop.rectangle.stack' },
      { id: 'connections', icon: 'tray.2' },
    ],
  },
  { title: 'mail', items: [{ id: 'reading', icon: 'text.book.closed' }] },
  {
    title: 'composing',
    items: [
      { id: 'signatures', icon: 'signature' },
      { id: 'templates', icon: 'doc.on.doc' },
    ],
  },
  {
    title: 'automation',
    items: [
      { id: 'notifications', icon: 'bell' },
      { id: 'blockedSenders', icon: 'hand.raised.slash' },
    ],
  },
  {
    title: 'application',
    items: [
      { id: 'appearance', icon: 'paintbrush' },
      { id: 'language', icon: 'translate' },
      { id: 'privacy', icon: 'hand.raised' },
    ],
  },
] as const;
