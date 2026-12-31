import AppKit
import WebKit
// Each SVG drawn by WebKit and printed to a vector PDF the size of its own viewBox/width×height.
let src = URL(fileURLWithPath: CommandLine.arguments[1]), dst = URL(fileURLWithPath: CommandLine.arguments[2])
let files = try! FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).filter { $0.pathExtension == "svg" }.sorted { $0.path < $1.path }
let app = NSApplication.shared
final class Run: NSObject, WKNavigationDelegate {
    var queue: [URL]; let web: WKWebView
    init(_ q: [URL]) { queue = q; web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 800)); super.init(); web.setValue(false, forKey: "drawsBackground"); web.navigationDelegate = self; next() }
    func next() {
        guard let f = queue.first else { exit(0) }
        let svg = try! String(contentsOf: f, encoding: .utf8)
        let html = "<html><head><style>html,body{margin:0;padding:0;background:transparent}svg{display:block}</style></head><body>\(svg.replacingOccurrences(of: "<?xml", with: "<!--x").replacingOccurrences(of: "?>", with: "-->"))</body></html>"
        web.loadHTMLString(html, baseURL: nil)
    }
    func webView(_ w: WKWebView, didFinish _: WKNavigation!) {
        let f = queue.removeFirst()
        w.evaluateJavaScript("(()=>{const s=document.querySelector('svg');const r=s.getBoundingClientRect();return [r.width,r.height]})()") { v, e in
            guard let a = v as? [Double], a[0] > 0, a[1] > 0 else { print("FAIL size", f.lastPathComponent, e as Any); self.next(); return }
            // Big enough that WebKit lays it out without wrapping; printed at the SVG's own size.
            let k = max(1, 1200 / a[0])
            w.evaluateJavaScript("(()=>{const s=document.querySelector('svg');if(!s.getAttribute('viewBox')){s.setAttribute('viewBox','0 0 '+\(a[0])+' '+\(a[1]))};s.setAttribute('preserveAspectRatio','xMidYMid meet');s.setAttribute('width',\(a[0]*k));s.setAttribute('height',\(a[1]*k));return 1})()") { _, _ in
                w.frame = CGRect(x: 0, y: 0, width: a[0] * k, height: a[1] * k)
                let c = WKPDFConfiguration(); c.rect = CGRect(x: 0, y: 0, width: a[0] * k, height: a[1] * k)
                w.createPDF(configuration: c) { r in
                    switch r {
                    case .success(let d):
                        try! d.write(to: self.dst(f)); print("ok", f.lastPathComponent, Int(a[0] * k), "x", Int(a[1] * k), d.count, "B")
                    case .failure(let e): print("FAIL", f.lastPathComponent, e)
                    }
                    self.next()
                }
            }
        }
    }
    func dst(_ f: URL) -> URL { dst_.appending(path: f.deletingPathExtension().lastPathComponent + ".pdf") }
}
let dst_ = dst
let run = Run(files)
app.run()
