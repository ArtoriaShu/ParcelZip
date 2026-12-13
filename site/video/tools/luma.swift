// Per-frame luma samples of a video → stdout (one line per frame: 1-based index then 64*36 samples).
import AVFoundation
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = AVURLAsset(url: url)
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out); reader.startReading()
let GW = 96, GH = 54
var idx = 0
while let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
  CVPixelBufferLockBaseAddress(pb, .readOnly)
  let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
  let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
  var line = "\(idx)"
  for gy in 0..<GH { for gx in 0..<GW {
    let x = gx * w / GW + w / GW / 2, y = gy * h / GH + h / GH / 2
    let p = base + y * bpr + x * 4
    let l = (Int(p[2]) * 299 + Int(p[1]) * 587 + Int(p[0]) * 114) / 1000
    line += " \(l)"
  } }
  print(line)
  CVPixelBufferUnlockBaseAddress(pb, .readOnly); idx += 1
}
