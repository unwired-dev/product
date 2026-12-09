import { createContext, use } from 'react';

import { mailTemplates } from './registration.ts';

export type MailTemplates = typeof mailTemplates;

// The Mail Templates store InboxProvider gives a window's composer and Settings › Templates.
export const MailTemplatesContext = createContext(mailTemplates);

export function useMailTemplates() {
  return use(MailTemplatesContext);
}
