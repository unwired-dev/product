// The system print panel at the Jest native boundary: it keeps each page it is given and answers
// with `printPanel.answer`, which a test replaces.
export const printPanel: {
  pages: string[];
  answer: () => Promise<void>;
} = { pages: [], answer: () => Promise.resolve() };

export const printAsync = ({ html }: Readonly<{ html: string }>) => {
  printPanel.pages.push(html);
  return printPanel.answer();
};
