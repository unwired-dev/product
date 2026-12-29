#if os(macOS)
  import MailContent
  import WebKit
  @testable import MailPresentation
  import Testing

  /// A message in the reader's scroll, which shows its document at the whole height.
  @MainActor private final class Page {
    let view: WKWebView
    let viewport = DocumentViewport()
    private let layout = MessageLayout()
    /// How far the reader moved to keep its place.
    private(set) var moved: CGFloat = 0

    init(_ html: String, width: CGFloat = 340) async throws {
      let rich = try #require(await readerBody(html: html, text: nil).rich)
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = .nonPersistent()
      configuration.defaultWebpagePreferences.allowsContentJavaScript = false
      view = WKWebView(
        frame: CGRect(x: 0, y: 0, width: width, height: 1), configuration: configuration)
      layout.attach(to: view, in: viewport)
      viewport.hold = { [weak self] in self?.moved += $0 }
      view.loadHTMLString(rich.document, baseURL: nil)
      let view = view
      try await waitUntil { !view.isLoading }
    }

    isolated deinit { layout.stop() }

    func apply(scale: CGFloat, fitWide: Bool) async throws {
      moved = 0
      try await layout.apply(scale: scale, fitWide: fitWide)
      view.frame.size.height = try #require(viewport.height)
      let height = Double(view.frame.height)
      try await waitUntil { try await self.run("return innerHeight") as? Double == height }
    }

    func show(at top: CGFloat) { viewport.visible = top...(top + 320) }

    @discardableResult func run(_ script: String, _ arguments: [String: Any] = [:]) async throws
      -> Any?
    {
      try await view.callAsyncJavaScript(
        script, arguments: arguments, contentWorld: .defaultClient)
    }
  }

  // Images load within one screen, so their host must know a smaller screen at once.
  @Test @MainActor func aDocumentLearnsEachNewScreenHeight() {
    let viewport = DocumentViewport()
    var told = [ClosedRange<CGFloat>]()
    viewport.visible = 0...800
    viewport.moved = { told.append($0) }
    viewport.visible = 100...900
    #expect(told.isEmpty)
    viewport.visible = 100...780
    viewport.visible = 200...880
    #expect(told == [100...780])
    viewport.visible = 270...950
    #expect(told == [100...780, 270...950])
  }

  @Test(.hangLimit) @MainActor
  func messageTakesItsWholeHeightWithoutItsLastMargin() async throws {
    let page = try await Page("<p>Lisbon</p><div>Tram 28<p>Pack light</p></div>")
    try await page.apply(scale: 1, fitWide: true)
    let end =
      try await page.run(
        "return [...document.querySelectorAll('p')].at(-1).getBoundingClientRect().bottom")
      as? Double
    #expect(abs(Double(page.view.frame.height) - (try #require(end))) <= 1)
    let one = page.view.frame.height
    try await page.apply(scale: 2, fitWide: true)
    #expect(abs(page.view.frame.height - 2 * one) <= 2)
    // It also shrinks again.
    try await page.apply(scale: 1, fitWide: true)
    #expect(page.view.frame.height == one)
  }

  // The margin of a short last cell or column is not the end of the document.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func messageShowsTheWholeOfItsLastRow(table: Bool) async throws {
    let page = try await Page("<p>Lisbon</p>")
    let row = table ? ["<table><tr><td>", "<td>"] : ["<section><div>", "</div><div>"]
    try await page.run(
      """
      document.body.innerHTML =
        first + '<span id="tall">Tram 28<br>Belem<br>Alfama</span>' + next + '<p>Pack</p>';
      const section = document.querySelector('section');
      if (section) section.style.display = 'flex';
      const short = document.querySelector('p');
      short.style.margin = '0 0 40px';
      """, ["first": row[0], "next": row[1]])
    try await page.apply(scale: 1, fitWide: true)
    let end =
      try await page.run("return document.getElementById('tall').getBoundingClientRect().bottom")
      as? Double
    #expect(Double(page.view.frame.height) >= (try #require(end)))
  }

  // Only a margin that takes room at the end belongs to the reader's own spacing.
  @Test(
    .hangLimit,
    arguments: [
      "<a href='https://example.org/' style='margin-bottom:100px'>View invoice</a>",
      "<div style='min-height:60px'><p style='margin-bottom:100px'>View invoice</p></div>",
      "<div style='display:table-cell;margin-bottom:100px'>View invoice</div>",
      """
      <div style='margin-bottom:100px'><div style='margin-bottom:inherit'>View</div>
      <div>invoice</div></div>
      """,
    ]) @MainActor
  func messageShowsTheWholeOfItsLastLine(html: String) async throws {
    let page = try await Page(html)
    try await page.apply(scale: 1, fitWide: true)
    let end =
      try await page.run(
        """
        const range = document.createRange();
        range.selectNodeContents(document.body);
        return range.getBoundingClientRect().bottom;
        """) as? Double
    #expect(try #require(end) > 10 && Double(page.view.frame.height) >= (try #require(end)))
  }

  // A phone shows the sender's columns below each other, and a wider reader beside each other.
  @Test(.hangLimit, arguments: [(340, true), (700, false)]) @MainActor
  func newsletterColumnsStackOnlyInANarrowReader(width: CGFloat, stacked: Bool) async throws {
    let page = try await Page(
      """
      <style>@media only screen and (max-width:480px){
      .container{width:100%!important}
      .stack{display:block!important;width:100%!important;padding:0 20px!important}}</style>
      <table class="container" width="600" cellpadding="0" cellspacing="0"><tr>
      <td class="stack" width="300" height="20">Plant garlic cloves deep, with the pointed end up,
      before the first frost of the year reaches the garden.</td>
      <td class="stack" width="300" style="width:300px">Divide perennials.</td></tr></table>
      """, width: width)
    try await page.apply(scale: 1, fitWide: true)
    let boxes = try #require(
      try await page.run(
        """
        return [...document.querySelectorAll('td')].flatMap((cell) => {
          const range = document.createRange();
          range.selectNodeContents(cell);
          const box = cell.getBoundingClientRect(), text = range.getBoundingClientRect();
          return [box.left, box.right, box.top, box.bottom, text.bottom];
        });
        """) as? [Double])
    // The fixed height does not let the first column's text run into the second.
    #expect(boxes[4] <= boxes[3])
    #expect(boxes[6] <= width)
    if stacked {
      #expect(boxes[7] >= boxes[3] && boxes[5] == boxes[0] && boxes[1] == width)
    } else {
      #expect(boxes[7] == boxes[2] && boxes[5] >= boxes[1])
    }
  }

  // A stacked cell holds its button's label and a floating table, as an unstacked cell does.
  @Test(
    .hangLimit,
    arguments: [
      ("margin-right:100%", ""), ("min-width:100%;padding:0 40px;text-align:right", ""),
      ("padding-left:25%", ""), ("", "padding-left:25%"),
      ("padding:0%25%", ""), ("padding-left:inherit", ""), ("text-indent:inherit", ""),
      ("text-align:right", "min-width:80%;padding-left:40px;text-align:right"),
      ("text-align:right", "width:80%;padding-left:40px;text-align:right"),
      ("text-align:right", "width:50%;min-width:60px;padding-left:40px"),
      ("text-align:right", "min-width:0;max-width:5%"),
    ]) @MainActor
  func stackedCellsHoldTheirContent(cell: String, label: String) async throws {
    let page = try await Page(
      """
      <style>@media(max-width:480px){td.a{display:block!important}}</style>
      <table style="text-indent:25%"><tr style="padding-left:25%">
      <td class="a" width="20%" \(label.isEmpty ? "bgcolor='#ffffff'" : "") style="\(cell)"><a
      href="https://example.com" style="display:inline-block;\(label)">Newsletter</a></td>
      <td class="a"><table align="left" width="60"><tr><td>One<br>two</td></tr></table></td>
      <td class="a">Three</td><td>Four</td></tr></table>
      """)
    try await page.apply(scale: 1, fitWide: true)
    let boxes = try #require(
      try await page.run(
        """
        const text = document.createRange();
        text.selectNodeContents(document.querySelector('a'));
        const label = text.getBoundingClientRect();
        const inner = document.querySelector('table table').getBoundingClientRect();
        const cells = [...document.querySelectorAll('td')].filter(
          (cell) => !cell.parentElement.closest('td')).map((cell) => cell.getBoundingClientRect());
        return [label.right, cells[0].right, cells[0].right, cells[3].left, label.bottom,
          cells[0].bottom, cells[0].bottom, cells[1].top, inner.bottom, cells[2].top];
        """) as? [Double])
    for pair in stride(from: 0, to: boxes.count, by: 2) {
      #expect(boxes[pair] <= boxes[pair + 1], "\(boxes)")
    }
  }

  // Columns keep the sizes their attributes give where another width stacks them.
  @Test(
    .hangLimit,
    arguments: [
      "@media(max-width:800px){.b{color:red}}@media(max-width:320px){.a{display:block}}",
      "@media(max-width:800px){.a{display:block}}@media(max-width:700px){.a{display:table-cell}}",
    ]) @MainActor
  func columnsKeepTheirSizesBesideAStackingWidth(rules: String) async throws {
    let page = try await Page(
      """
      <style>\(rules)</style><table width="100%" cellpadding="0" cellspacing="0"><tr>
      <td class="a" width="400" height="60" style="height:100%"><p class="b">One</p></td>
      <td class="a" width="200"><table
      width="50%" align="center" cellpadding="0" cellspacing="0"><tr><td
      height="22">Two</td></tr></table></td>
      </tr></table>
      """, width: 660)
    try await page.apply(scale: 1, fitWide: true)
    let sizes = try #require(
      try await page.run(
        """
        return [...document.querySelectorAll('td')].flatMap((cell) => {
          const box = cell.getBoundingClientRect();
          return [box.left, box.width, box.height];
        });
        """) as? [Double])
    #expect(sizes == [0, 440, 60, 440, 220, 60, 495, 110, 22])
  }

  @Test(.hangLimit, arguments: [1, 2]) @MainActor
  func messageFitsWideRightToLeftContent(scale: Double) async throws {
    let page = try await Page(
      """
      <div dir="rtl"><div style="width:300px;padding-right:300px;margin-right:40px">Invoice</div>
      <div style="width:300px"><div style="width:300px;padding-right:300px">Total</div></div></div>
      """)
    try await page.apply(scale: scale, fitWide: true)
    let edges =
      try await page.run(
        """
        const boxes = [...document.querySelectorAll('div')].map((box) => box.getBoundingClientRect());
        return [Math.min(...boxes.map((box) => box.left)), Math.max(...boxes.map((box) => box.right)),
          document.documentElement.clientWidth];
        """) as? [Double]
    let found = try #require(edges)
    #expect(found[0] >= -1 && found[0] <= 2 && found[1] <= found[2] + 1)
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func messageZoomHoldsWrappedText(direct: Bool) async throws {
    let paragraph = (1...180).map { "Lisbon stop \($0)" }.joined(separator: " ")
    let page = try await Page(
      direct ? "<html><body>Itinerary<br>\(paragraph)</body></html>" : "<p>\(paragraph)</p>")
    try await page.apply(scale: 2, fitWide: !direct)
    var top = (page.view.frame.height / 2).rounded()
    #expect(top > 300)
    for scale in [2.5, 2.0] {
      page.show(at: top)
      let before =
        try await page.run(
          """
          if (direct && document.elementFromPoint(2, top + 1) !== document.body) return;
          const mark = document.caretRangeFromPoint(2, top + 1);
          mark.setEnd(mark.startContainer, mark.startOffset + 1);
          globalThis.mark = mark;
          return [mark.getBoundingClientRect().top, mark.getBoundingClientRect().height];
          """, ["direct": direct, "top": top]) as? [Double]
      let old = try #require(before)
      try await page.apply(scale: scale, fitWide: !direct)
      let after =
        try await page.run(
          "const box = globalThis.mark.getBoundingClientRect(); return [box.top, box.height];")
        as? [Double]
      let new = try #require(after)
      #expect(abs(new[0] - old[0] - page.moved) <= 2)
      #expect(new[1] != old[1])
      top += page.moved
    }
  }

  @Test(.hangLimit) @MainActor
  func messageZoomFitsWideContentAndHoldsAnObjectInPlace() async throws {
    let page = try await Page("<p>Invoice</p>")
    // A wide inline image can exceed the viewport even at the smallest level.
    try await page.run(
      """
      const box = document.createElement('div');
      box.style.cssText = 'width:940px;height:400px';
      document.body.replaceChildren(box);
      """)
    for scale in [0.5, 1, 3] {
      for fit in [true, false] {
        try await page.apply(scale: scale, fitWide: fit)
        let width =
          try await page.run(
            "return document.body.firstElementChild.getBoundingClientRect().width;") as? Double
        let actual = try #require(width)
        // Without a trackpad, the Mac measures beside a 17 pt scroll bar that fitting can remove.
        #expect(fit ? (321...342).contains(actual) : abs(actual - 940 * scale) <= 2)
      }
    }

    // Retain the same point in a tall object when there is no visible text.
    try await page.run("document.body.firstElementChild.style.cssText = 'height:3000px'")
    try await page.apply(scale: 3, fitWide: false)
    page.show(at: 900)
    try await page.apply(scale: 1.5, fitWide: false)
    #expect(abs(900 + page.moved - 450) <= 2)
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func messageZoomKeepsTheVisiblePointOfAnImageBesideText(wrapped: Bool) async throws {
    let page = try await Page("<p>Invoice</p>")
    try await page.run(
      """
      const image = document.createElement('img');
      image.width = 80;
      image.height = 1200;
      if (wrapped) {
        const container = document.createElement('div');
        container.append('See ', image, ' Invoice details'.repeat(120));
        document.body.replaceChildren(container);
      } else {
        document.body.replaceChildren(image, 'Invoice');
      }
      """, ["wrapped": wrapped])
    try await page.apply(scale: 2, fitWide: true)
    var top: CGFloat = 1200
    for scale in [2.5, 2.0] {
      page.show(at: top)
      try await page.apply(scale: scale, fitWide: true)
      top += page.moved
      #expect(abs(top - 600 * scale) <= 2)
    }
  }

  // An image that arrives above the screen pushes the text on it down. One below leaves it alone.
  @Test(.hangLimit) @MainActor func messageKeepsItsPlaceWhenAnImageAboveItGrows() async throws {
    let stops = (1...100).map { "<p>Lisbon stop \($0)</p>" }.joined()
    let page = try await Page(stops)
    try await page.apply(scale: 1, fitWide: true)
    page.show(at: 1000)
    let grow = """
      const slot = document.querySelectorAll('p')[index];
      const bottom = slot.getBoundingClientRect().bottom;
      await arrange(slot, () => { slot.style.height = '300px'; });
      return slot.getBoundingClientRect().bottom - bottom;
      """
    // The top of the screen can be on a line or between two of them.
    var held: CGFloat = 0
    for index in 0..<4 {
      page.show(at: 1200 + held + CGFloat(index) * 9)
      let above = try #require(try await page.run(grow, ["index": index]) as? Double)
      #expect(above > 200 && abs(page.moved - held - above) <= 1)
      held = page.moved
    }
    try await page.run(grow, ["index": 90])
    #expect(page.moved == held)
  }

  // Images can finish together, before the reader has followed the first.
  @Test(.hangLimit) @MainActor func messageKeepsItsPlaceWhenSeveralImagesGrow() async throws {
    let page = try await Page((1...100).map { "<p>Lisbon stop \($0)</p>" }.joined())
    try await page.apply(scale: 1, fitWide: true)
    page.show(at: 200)
    let grown =
      try await page.run(
        """
        const mark = document.querySelectorAll('p')[20];
        const top = mark.getBoundingClientRect().top;
        await Promise.all([0, 1, 2].map((index) => {
          const slot = document.querySelectorAll('p')[index];
          return arrange(slot, () => { slot.style.height = '300px'; });
        }));
        return mark.getBoundingClientRect().top - top;
        """) as? Double
    let distance = try #require(grown)
    #expect(distance > 700 && abs(page.moved - distance) <= 2)
  }

  // An image can take room that its row already has, or move the text beside it.
  @Test(.hangLimit) @MainActor func messageKeepsItsPlaceWhenAnImageInATableGrows() async throws {
    let page = try await Page("<p>Lisbon</p>")
    try await page.run(
      """
      document.body.innerHTML = '<table><tr><td id="beside">' + 'Tram 28<br>'.repeat(30)
        + '</td><td><div id="slot">Map</div></td></tr></table>'
        + '<p id="below">Pack light</p>' + '<p>Belem</p>'.repeat(40);
      document.getElementById('slot').closest('td').style.verticalAlign = 'top';
      """)
    try await page.apply(scale: 1, fitWide: true)
    func top(_ id: String) async throws -> CGFloat {
      try #require(
        try await page.run(
          "return document.getElementById(id).getBoundingClientRect().top", ["id": id]) as? Double)
    }
    func grow(to height: Int) async throws {
      try await page.run(
        """
        const slot = document.getElementById('slot');
        await arrange(slot, () => { slot.style.height = height + 'px'; });
        """, ["height": height])
    }
    let below = try await top("below")
    page.show(at: below)
    try await grow(to: 200)
    #expect(try await top("below") == below && page.moved == 0)

    // The text beside it is in the middle of a row that the image makes taller.
    page.show(at: 200)
    let text = """
      const range = document.createRange();
      range.selectNodeContents(document.getElementById('beside'));
      return range.getBoundingClientRect().top;
      """
    let before = try #require(try await page.run(text) as? Double)
    try await grow(to: 1000)
    let after = try #require(try await page.run(text) as? Double)
    #expect(after - before > 100 && abs(page.moved - (after - before)) <= 1)
  }
#endif
