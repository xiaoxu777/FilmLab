import CoreGraphics
import Foundation
// Each PDF's page cut to its ink (alpha > 3 %) at 2400 px across; RICOH to its letters (above the tagline's gap).
let src = URL(fileURLWithPath: CommandLine.arguments[1]), dst = URL(fileURLWithPath: CommandLine.arguments[2])
for f in try! FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "pdf" }).sorted(by: { $0.path < $1.path }) {
    let page = CGPDFDocument(f as CFURL)!.page(at: 1)!
    let box = page.getBoxRect(.mediaBox)
    let k = 2400 / box.width
    let w = 2400, h = Int((box.height * k).rounded(.up))
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
    c.scaleBy(x: k, y: k); c.translateBy(x: -box.minX, y: -box.minY); c.drawPDFPage(page)
    let px = c.data!.bindMemory(to: UInt8.self, capacity: w * h)
    var rows = [Bool](repeating: false, count: h), cols = [Bool](repeating: false, count: w)
    for y in 0..<h { for x in 0..<w where px[y * w + x] > 8 { rows[y] = true; cols[x] = true } }
    // rows[0] is the bitmap's top (memory order).
    var top = rows.firstIndex(of: true)!, bottom = rows.lastIndex(of: true)!
    if f.lastPathComponent == "ricoh.pdf" {
        // The letters: from the top to the first empty row.
        var y = top; while y < h && rows[y] { y += 1 }; bottom = y - 1
        cols = [Bool](repeating: false, count: w)
        for yy in top...bottom { for x in 0..<w where px[yy * w + x] > 8 { cols[x] = true } }
    }
    let left = cols.firstIndex(of: true)!, right = cols.lastIndex(of: true)!
    _ = top
    // Back to PDF units (y up).
    let ink = CGRect(x: box.minX + CGFloat(left) / k, y: box.minY + CGFloat(h - 1 - bottom) / k,
                     width: CGFloat(right - left + 1) / k, height: CGFloat(bottom - top + 1) / k)
    var media = CGRect(origin: .zero, size: ink.size)
    let out = dst.appending(path: f.lastPathComponent)
    let pdf = CGContext(out as CFURL, mediaBox: &media, nil)!
    pdf.beginPDFPage(nil); pdf.clip(to: media); pdf.translateBy(x: -ink.minX, y: -ink.minY); pdf.drawPDFPage(page); pdf.endPDFPage(); pdf.closePDF()
    let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
    print(f.deletingPathExtension().lastPathComponent, String(format: "aspect %.3f", ink.width / ink.height), size, "B")
    top = 0
}
