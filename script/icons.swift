// Run from the repository root after editing Resources/Mark.svg.
import AppKit

let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
let folder = resources.appendingPathComponent("Shot42.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let artwork = try Data(contentsOf: resources.appendingPathComponent("Mark.svg"))

// At Finder's smallest size give all 13 visible pixels to the two digits.
// At 32 px push the corners outward and align the cap height to the pixel grid.
func sourceImage(pixels: Int) throws -> NSImage {
  var svg = artwork
  if pixels <= 32 {
    let document = try XMLDocument(data: artwork)
    guard let frame = try document.nodes(forXPath: "//*[@id='finder']").first as? XMLElement,
      let digits = try document.nodes(forXPath: "//*[@id='monogram']").first as? XMLElement
    else { fatalError("Mark.svg must include the finder and monogram") }
    if pixels == 16 {
      frame.detach()
      digits.attribute(forName: "transform")?.stringValue = "translate(154.4 709.2) scale(.581)"
      digits.attribute(forName: "stroke-width")?.stringValue = "35"
    } else {
      frame.addAttribute(
        XMLNode.attribute(withName: "transform", stringValue: "translate(-51.2 -51.2) scale(1.1)")
          as! XMLNode)
      digits.attribute(forName: "transform")?.stringValue = "translate(214.1 676.3) scale(.484)"
      digits.attribute(forName: "stroke-width")?.stringValue = "26"
    }
    svg = document.xmlData
  }
  guard let image = NSImage(data: svg) else { fatalError("Cannot read the Shot42 artwork") }
  return image
}
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let width = size * scale
    let context = CGContext(
      data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let source = try sourceImage(pixels: width)
    source.draw(in: CGRect(x: 0, y: 0, width: width, height: width))
    NSGraphicsContext.restoreGraphicsState()
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    let suffix = scale == 1 ? "" : "@2x"
    try rep.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"), options: .atomic)
  }
}
