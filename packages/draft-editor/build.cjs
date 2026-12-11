const { mkdirSync, writeFileSync } = require('node:fs');
const path = require('node:path');

const { buildSync } = require('esbuild');
const { palette } = require('@private-email/mail-core/theme');

// Bundles the editor into one HTML page that loads nothing: its script and styles are inline, its
// images are the `data:` thumbnails the host sends, and its Content Security Policy refuses every
// other source and connection.
const policy = [
  "default-src 'none'",
  "script-src 'unsafe-inline'",
  "style-src 'unsafe-inline'",
  'img-src data:',
].join('; ');
const style = `
:root { color-scheme: light dark; }
html, body { margin: 0; min-height: 100%; background: transparent; }
body { font: -apple-system-body; -webkit-text-size-adjust: 100%; }
.ProseMirror { display: var(--draft-display, block); flex-direction: column; justify-content: flex-end; min-height: 100vh; box-sizing: border-box; padding: var(--draft-inset-top, 12px) var(--draft-inset-x, 16px) var(--draft-inset-bottom, var(--draft-inset-top, 12px)); font-size: var(--draft-font-size, 1em); line-height: var(--draft-line-height, normal); color: var(--draft-text, CanvasText); caret-color: var(--draft-caret, auto); outline: none; white-space: pre-wrap; overflow-wrap: anywhere; }
.ProseMirror::after { content: ''; flex: 1 0 0; max-height: var(--draft-end-space, 0px); pointer-events: none; }
.ProseMirror p { margin: 0 0 var(--draft-paragraph-gap, 0.75em); }
.ProseMirror h1, .ProseMirror h2, .ProseMirror h3 { margin: 0 0 0.5em; line-height: 1.25; }
.ProseMirror h1 { font-size: 1.6em; }
.ProseMirror h2 { font-size: 1.35em; }
.ProseMirror h3 { font-size: 1.15em; }
.ProseMirror ul, .ProseMirror ol { margin: 0 0 0.75em; padding-left: 1.5em; }
.ProseMirror p + :is(ul, ol) { margin-top: 4px; }
.ProseMirror li p, .ProseMirror blockquote p { margin: 0; }
[data-draft-flush-end] .ProseMirror > :last-child { margin-bottom: 0; }
.ProseMirror li[data-indent="1"] { margin-left: 1.5em; }
.ProseMirror li[data-indent="2"] { margin-left: 3em; }
.ProseMirror, .ProseMirror :is(td, th) { counter-reset: level0 level1 level2; }
.ProseMirror > :not(ul, ol), .ProseMirror :is(td, th) > :not(ul, ol), .ProseMirror ul > li { counter-set: level0 0 level1 0 level2 0; }
.ProseMirror ul > li[data-indent="1"] { counter-set: level1 0 level2 0; }
.ProseMirror ul > li[data-indent="2"] { counter-set: level2 0; }
.ProseMirror li { position: relative; list-style: none; }
.ProseMirror ul > li::before { position: absolute; right: 100%; padding-right: 0.55em; content: "•"; }
.ProseMirror ol > li { counter-increment: level0; counter-set: level1 0 level2 0; }
.ProseMirror ol > li[data-indent="1"] { counter-increment: level1; counter-set: level2 0; }
.ProseMirror ol > li[data-indent="2"] { counter-increment: level2; counter-set: none; }
.ProseMirror ol > li::before { position: absolute; right: 100%; padding-right: 0.4em; content: counter(level0) "."; }
.ProseMirror ol > li[data-indent="1"]::before { content: counter(level1) "."; }
.ProseMirror ol > li[data-indent="2"]::before { content: counter(level2) "."; }
.ProseMirror :is(ul, ol) > li:has(> [style*="text-align"])::before { content: none; }
.ProseMirror ul > li > [style*="text-align"]::before { content: "• "; }
.ProseMirror ol > li > [style*="text-align"]::before { content: counter(level0) ". "; }
.ProseMirror ol > li[data-indent="1"] > [style*="text-align"]::before { content: counter(level1) ". "; }
.ProseMirror ol > li[data-indent="2"] > [style*="text-align"]::before { content: counter(level2) ". "; }
.ProseMirror [data-draft-format] { color: var(--draft-light); }
@media (prefers-color-scheme: dark) { .ProseMirror [data-draft-format] { color: var(--draft-dark); } }
.ProseMirror blockquote { margin: 0 0 0.75em; padding-left: 12px; border-left: 3px solid rgba(128, 128, 128, 0.5); }
.ProseMirror pre { margin: 0; padding: 0 8px; background: rgba(128, 128, 128, 0.12); white-space: pre-wrap; }
.ProseMirror pre + :not(pre) { margin-top: 0.75em; }
.ProseMirror a { color: ${palette.light.accentInk}; }
@media (prefers-color-scheme: dark) { .ProseMirror a { color: ${palette.dark.accentInk}; } }
.ProseMirror code, .ProseMirror pre { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
.ProseMirror img { max-width: 100%; max-height: 256px; vertical-align: bottom; border-radius: 6px; }
.ProseMirror img[width] { max-height: none; height: auto; }
.ProseMirror img:not([src]) { box-sizing: border-box; width: 44px; height: 44px; border: 1px dashed rgba(128, 128, 128, 0.6); }
.ProseMirror img.ProseMirror-selectednode { outline: 2px solid Highlight; }
.ProseMirror .draft-table { overflow-x: auto; margin: 0 0 0.75em; }
.ProseMirror table { border-collapse: collapse; }
.ProseMirror td, .ProseMirror th { border: 1px solid rgba(128, 128, 128, 0.5); padding: 4px 8px; vertical-align: top; text-align: start; font-weight: inherit; white-space: pre; }
.ProseMirror td > *, .ProseMirror th > * { margin: 0; }
.ProseMirror .draft-focused-cell { outline: 2px solid ${palette.light.accentFill}; outline-offset: -2px; }
.ProseMirror .selectedCell { background: ${palette.light.accentSelectionSubtle}; }
.ProseMirror .draft-table.ProseMirror-selectednode { outline: 2px solid Highlight; }
@media (prefers-color-scheme: dark) { .ProseMirror .draft-focused-cell { outline-color: ${palette.dark.accentFill}; } .ProseMirror .selectedCell { background: ${palette.dark.accentSelectionSubtle}; } }
`;

// A script's text as it can sit in a <script> element: every `</script` and `<!--`, in any case,
// starts with `\x3C`, which reads as `<` in a string, template or regular expression.
const inlineScript = (text) =>
  text.replaceAll(/<(?=\/script|!--)/giu, String.raw`\x3C`);

// Bundles the page from `directory`, which the files esbuild bundled into it are relative to.
function page(directory) {
  const {
    outputFiles: [script],
    metafile,
  } = buildSync({
    absWorkingDir: directory,
    entryPoints: [path.join(__dirname, 'src/editor.ts')],
    bundle: true,
    format: 'iife',
    metafile: true,
    minify: true,
    target: 'safari18',
    write: false,
  });
  return {
    html: `<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${policy}"><meta name="viewport" content="width=device-width, initial-scale=1"><style>${style}</style></head><body><div id="editor"></div><script>${inlineScript(script.text)}</script></body></html>`,
    sources: Object.keys(metafile.inputs),
  };
}

function pageHtml() {
  return page(__dirname).html;
}

// Writes the page as the module Metro substitutes for `src/page.ts`, and returns its path. The
// host bundle's source map lists only that module, so the files bundled into the page go beside
// it, where `scripts/licence-inventory.mjs` reads them.
function buildPage() {
  const output = path.join(__dirname, 'dist/page.js');
  mkdirSync(path.dirname(output), { recursive: true });
  const { html, sources } = page(path.dirname(output));
  writeFileSync(output, `export const editorPage = ${JSON.stringify(html)};\n`);
  writeFileSync(
    path.join(path.dirname(output), 'page.sources.json'),
    `${JSON.stringify({ sources })}\n`,
  );
  return output;
}

module.exports = { buildPage, inlineScript, pageHtml };
