import { sanitizeHtml } from '../src/html-sanitizer.ts';
import { hasVisibleText } from '../src/readable-text.ts';

vi.mock(import('../src/readable-text.ts'), async (original) => {
  const module = await original();
  return {
    ...module,
    hasVisibleText: vi.fn<typeof module.hasVisibleText>(module.hasVisibleText),
  };
});

describe('narrow boxes', () => {
  it('checks the text below nested narrow boxes once, not once per box', () => {
    expect.hasAssertions();
    // Each box too narrow for text asks whether its subtree holds text; 500 nested boxes over
    // 1,000 blank elements rescanned them 500 times (#3329).
    const html = `${'<div style="width:2px">'.repeat(500)}${'<b> </b>'.repeat(1000)}<b>Narrow text</b>${'</div>'.repeat(500)}`;
    vi.mocked(hasVisibleText).mockClear();
    const { document, readable } = sanitizeHtml(html);
    expect(document).toContain('min-width: 4px');
    expect(readable.paragraphs.flat().map(({ text }) => text)).toContain(
      'Narrow text',
    );
    expect(vi.mocked(hasVisibleText).mock.calls.length).toBeLessThan(50_000);
  });
});
