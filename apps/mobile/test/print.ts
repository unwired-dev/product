// The system print panel at the Jest native boundary: it keeps each page it is given and answers
// with `printPanel.answer`, which a test replaces. A page rendered to a PDF is kept too, and its
// file `printPanel.pdf` is ready once `printPanel.rendered` settles.
export const printPanel: {
  pages: string[];
  answer: () => Promise<void>;
  rendered: () => Promise<void>;
  pdf: string;
} = {
  pages: [],
  answer: () => Promise.resolve(),
  rendered: () => Promise.resolve(),
  pdf: 'file:///Caches/Print/page.pdf',
};

export const printAsync = ({ html }: Readonly<{ html: string }>) => {
  printPanel.pages.push(html);
  return printPanel.answer();
};

export const printToFileAsync = async ({
  html,
}: Readonly<{ html: string }>) => {
  printPanel.pages.push(html);
  await printPanel.rendered();
  return { uri: printPanel.pdf, numberOfPages: 1 };
};
