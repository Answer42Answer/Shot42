#if DEBUG
  import WebKit

  // Explicitly opt-in debug integration test. Never loaded by the installed app.
  @MainActor enum WebReview {
    static let html = """
      <!doctype html><meta charset="utf-8">
      <style>
      body {margin:0; padding:82px 42px; color:#142238; font:18px -apple-system}
      header,footer { position:fixed;left:0;right:0;background:#49359a;color:white;padding:0 42px;line-height:68px;z-index:1}
      header {top:0} footer {bottom:0;line-height:54px}
      p {border-bottom:1px solid #bfcadb;line-height:38px;margin:0}
      </style><header>Northwind · Sample itinerary</header><footer>Fictional data</footer>
      <script>
      for(let i=0;i<100;i++) {
        let p=document.createElement('p')
        p.textContent='NW '+(1717*i%9967)+'  /  '+['Osaka','Hangzhou','Paris','Seattle','Shenzhen','Reykjavik','Tokyo'][i%7]+'  '+(i*831%109)+' km'
        p.style.paddingLeft=(i*57%160)+'px'
        document.body.appendChild(p)
      }
      </script>
      """
    static func run(publicSite: Bool, log: (String) -> Void) async throws {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 850, height: 610), configuration: config)
      let panel = NSWindow(
        contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
      panel.contentView = web
      panel.center()
      panel.orderFront(nil)
      defer {
        web.stopLoading()
        panel.orderOut(nil)
      }
      let name = publicSite ? "swift.org/about" : "fixture"
      if publicSite {
        web.load(URLRequest(url: URL(string: "https://www.swift.org/about/")!, timeoutInterval: 12))
      } else {
        web.loadHTMLString(html, baseURL: nil)
      }
      for _ in 0..<130 {
        try await Task.sleep(for: .milliseconds(100))
        if !web.isLoading { break }
      }
      let height =
        try await web.evaluateJavaScript("document.documentElement.scrollHeight") as? Int ?? 0
      guard height > 1250 else {
        log("WEB \(name) unavailable (\(height))")
        return
      }
      try await Task.sleep(for: .milliseconds(450))
      var stitch: Stitcher?
      var last = 0
      var correct = 0
      for y in [0, 138, 317, 317, 557, 662] {
        _ = try await web.evaluateJavaScript("window.scrollTo({top:\(y),behavior:'instant'})")
        try await Task.sleep(for: .milliseconds(170))
        let actual = try await web.evaluateJavaScript("window.scrollY") as? Int ?? 0
        let snapshot = try await web.takeSnapshot(configuration: nil)
        guard let img = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
          throw ShotError.render
        }
        if let stitch {
          let expected = (actual - last) * img.height / 610
          let found = try stitch.add(img)
          log("WEB \(name) y=\(actual) expected=\(expected) observed=\(found)")
          if found >= 0 {
            guard found == expected else { throw ShotError.render }
            correct += 1
            last = actual
          }
        } else {
          stitch = try Stitcher(img)
          log("WEB \(name) \(img.width)x\(img.height)")
        }
      }
      let result = try stitch?.finish()
      log("WEB \(name) accepted=\(correct)/5 height=\(result?.height ?? 0)")
      if !publicSite && correct != 5 { throw ShotError.render }
    }
  }
#endif
