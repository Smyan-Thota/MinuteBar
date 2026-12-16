import AppKit

let size = 1024
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
let tile = CGPath(roundedRect: CGRect(x: 80, y: 80, width: 864, height: 864),
                  cornerWidth: 195, cornerHeight: 195, transform: nil)
context.addPath(tile)
context.clip()
let gradient = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    colors: [CGColor(red: 0.06, green: 0.19, blue: 0.38, alpha: 1),
             CGColor(red: 0.09, green: 0.46, blue: 0.75, alpha: 1)] as CFArray,
    locations: [0, 1]
)!
context.drawLinearGradient(gradient, start: CGPoint(x: 180, y: 100), end: CGPoint(x: 900, y: 980), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
context.setStrokeColor(CGColor(red: 0.85, green: 0.94, blue: 1, alpha: 0.87))
context.setLineWidth(39)
context.strokeEllipse(in: CGRect(x: 270, y: 270, width: 484, height: 484))
context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
context.setLineWidth(55)
context.setLineCap(.round)
context.setLineJoin(.round)
context.move(to: CGPoint(x: 398, y: 503))
context.addLine(to: CGPoint(x: 479, y: 423))
context.addLine(to: CGPoint(x: 631, y: 589))
context.strokePath()

let image = NSBitmapImageRep(cgImage: context.makeImage()!)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
