// 生成二维码 PNG：make_qr <text> <out.png> [size]
import Foundation
import CoreImage
import ImageIO

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: make_qr <text> <out.png> [size]")
    exit(1)
}
let text = args[1]
let outPath = args[2]
let size = args.count > 3 ? (Int(args[3]) ?? 600) : 600

guard let filter = CIFilter(name: "CIQRCodeGenerator") else { exit(2) }
filter.setValue(text.data(using: .utf8), forKey: "inputMessage")
filter.setValue("M", forKey: "inputCorrectionLevel")
guard let base = filter.outputImage else { exit(3) }

let scale = CGFloat(size) / base.extent.width
let image = base.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
let context = CIContext()
guard let cg = context.createCGImage(image, from: image.extent) else { exit(4) }

let url = URL(fileURLWithPath: outPath)
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { exit(5) }
CGImageDestinationAddImage(dest, cg, nil)
guard CGImageDestinationFinalize(dest) else { exit(6) }
print("wrote \(outPath) (\(Int(image.extent.width))x\(Int(image.extent.height)))")
