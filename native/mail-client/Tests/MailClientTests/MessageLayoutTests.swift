#if os(macOS)
  import MailContent
  import WebKit
  @testable import MailPresentation
  import Testing

  @Test(.timeLimit(.minutes(1)), arguments: [false, true]) @MainActor
  func messageZoomHoldsWrappedText(direct: Bool) async throws {
    let paragraph = (1...180).map { "Lisbon stop \($0)" }.joined(separator: " ")
    let html =
      direct ? "<html><body>Itinerary<br>\(paragraph)</body></html>" : "<p>\(paragraph)</p>"
    let view = try await loadedMessage(html)
    try await MessageLayout.apply(to: view, scale: 2, fitWide: !direct)
    _ = try await view.callAsyncJavaScript(
      "window.scrollTo(0, document.documentElement.scrollHeight / 2)", contentWorld: .defaultClient)
    for scale in [2.5, 2.0] {
      if direct {
        let directHit =
          try await view.callAsyncJavaScript(
            "return document.elementFromPoint(2, 1) === document.body", contentWorld: .defaultClient
          ) as? Bool
        #expect(directHit == true)
      }
      let before =
        try await view.callAsyncJavaScript(
          """
          const mark = document.caretRangeFromPoint(2, 1);
          mark.setEnd(mark.startContainer, mark.startOffset + 1);
          globalThis.mark = mark;
          return [mark.getBoundingClientRect().top, window.scrollY, mark.getBoundingClientRect().height];
          """, contentWorld: .defaultClient) as? [Double]
      let old = try #require(before)
      #expect(old[1] > 300)
      try await MessageLayout.apply(to: view, scale: scale, fitWide: !direct)
      let after =
        try await view.callAsyncJavaScript(
          "const box = globalThis.mark.getBoundingClientRect(); return [box.top,box.height];",
          contentWorld: .defaultClient) as? [Double]
      let new = try #require(after)
      #expect(abs(new[0] - old[0]) <= 2)
      #expect(new[1] != old[2])
    }
  }

  @MainActor private func loadedMessage(_ html: String) async throws -> WKWebView {
    let rich = try #require(readerBody(html: html, text: nil).rich)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let view = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 340, height: 320), configuration: configuration)
    view.loadHTMLString(rich.document, baseURL: nil)
    while view.isLoading { try await Task.sleep(for: .milliseconds(10)) }
    return view
  }

  @Test(.timeLimit(.minutes(1))) @MainActor
  func messageZoomFitsWideContentAndHoldsAnObjectInPlace() async throws {
    let view = try await loadedMessage("<p>Invoice</p>")
    // A wide inline image can exceed the viewport even at the smallest level.
    _ = try await view.callAsyncJavaScript(
      """
      window.scrollTo(0,0);
      const box = document.createElement('div');
      box.style.cssText = 'width:940px;height:400px';
      document.body.replaceChildren(box);
      """, contentWorld: .defaultClient)
    for scale in [0.5, 1, 3] {
      for fit in [true, false] {
        try await MessageLayout.apply(to: view, scale: scale, fitWide: fit)
        let width =
          try await view.callAsyncJavaScript(
            "return document.body.firstElementChild.getBoundingClientRect().width;",
            contentWorld: .defaultClient) as? Double
        let actual = try #require(width)
        // Without a trackpad, the Mac measures beside a 17 pt scroll bar that fitting can remove.
        #expect(fit ? (321...342).contains(actual) : abs(actual - 940 * scale) <= 2)
      }
    }

    // Retain the same point in a tall object when there is no visible text.
    _ = try await view.callAsyncJavaScript(
      """
      document.body.firstElementChild.style.cssText = 'height:3000px';
      window.scrollTo(0, 900);
      """, contentWorld: .defaultClient)
    try await MessageLayout.apply(to: view, scale: 1.5, fitWide: false)
    let offset =
      try await view.callAsyncJavaScript(
        "return window.scrollY", contentWorld: .defaultClient) as? Double
    let position = try #require(offset)
    #expect(abs(position - 450) <= 2)
  }

  @Test(.timeLimit(.minutes(1)), arguments: [false, true]) @MainActor
  func messageZoomKeepsTheVisiblePointOfAnImageBesideText(wrapped: Bool) async throws {
    let view = try await loadedMessage("<p>Invoice</p>")
    _ = try await view.callAsyncJavaScript(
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
      """, arguments: ["wrapped": wrapped], contentWorld: .defaultClient)
    try await MessageLayout.apply(to: view, scale: 2, fitWide: true)
    _ = try await view.callAsyncJavaScript(
      "window.scrollTo(0, 1200)", contentWorld: .defaultClient)
    for scale in [2.5, 2.0] {
      try await MessageLayout.apply(to: view, scale: scale, fitWide: true)
      let offset =
        try await view.callAsyncJavaScript(
          "return window.scrollY", contentWorld: .defaultClient) as? Double
      let position = try #require(offset)
      #expect(abs(position - 600 * scale) <= 2)
    }
  }
#endif
