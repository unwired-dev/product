// The system print panel at the Jest native boundary: it keeps each page it is given and answers
// with `printPanel.answer`, which a test replaces. A page rendered to a PDF is kept too, and its
// file is `printPanel.pdf`.
export const printPanel: {
  pages: string[];
  answer: () => Promise<void>;
  pdf: string;
} = {
  pages: [],
  answer: () => Promise.resolve(),
  pdf: 'file:///Caches/Print/page.pdf',
};

export const printAsync = ({ html }: Readonly<{ html: string }>) => {
  printPanel.pages.push(html);
  return printPanel.answer();
};

export const printToFileAsync = ({ html }: Readonly<{ html: string }>) => {
  printPanel.pages.push(html);
  return Promise.resolve({ uri: printPanel.pdf, numberOfPages: 1 });
};
