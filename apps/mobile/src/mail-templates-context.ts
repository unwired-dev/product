import { createContext, use } from 'react';

import { mailTemplates } from './registration.ts';

export type MailTemplates = typeof mailTemplates;

// The Mail Templates store InboxProvider gives the composer; Settings › Templates, outside it,
// reads the host's.
export const MailTemplatesContext = createContext(mailTemplates);

export function useMailTemplates() {
  return use(MailTemplatesContext);
}
