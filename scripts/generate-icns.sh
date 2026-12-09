#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_PNG="${1:-${ROOT_DIR}/assets/AppIcon-source.png}"
OUT_ICNS="${2:-${ROOT_DIR}/assets/AppIcon.icns}"
MASKED_1024="${ROOT_DIR}/assets/AppIcon-1024.png"

if [[ ! -f "$SRC_PNG" ]]; then
  echo "ERROR: source PNG not found: $SRC_PNG" >&2
  exit 1
fi

echo "==> Rendering Apple HIG 1024x1024 macOS squircle icon..."
swift - "$SRC_PNG" "$MASKED_1024" <<'SWIFT'
import AppKit

let args = CommandLine.arguments
let srcPath = args[1]
let outPath = args[2]

guard let srcImg = NSImage(contentsOfFile: srcPath) else {
    fputs("Failed to load image: \(srcPath)\n", stderr)
    exit(1)
}

let canvasSize: CGFloat = 1024
let inset: CGFloat = 100
let tileSize: CGFloat = canvasSize - inset * 2 // 824x824 per Apple macOS icon grid
let cornerRadius: CGFloat = tileSize * 0.2237  // ~184.3px

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvasSize),
    pixelsHigh: Int(canvasSize),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
cg.interpolationQuality = .high

NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: canvasSize, height: canvasSize).fill()

let tileRect = NSRect(x: inset, y: inset, width: tileSize, height: tileSize)
let roundedPath = NSBezierPath(roundedRect: tileRect, xRadius: cornerRadius, yRadius: cornerRadius)

// Soft standard macOS app icon drop shadow
cg.saveGState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.28)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 26
shadow.set()
NSColor.white.setFill()
roundedPath.fill()
cg.restoreGState()

// Draw artwork clipped to macOS rounded rect
cg.saveGState()
roundedPath.addClip()
srcImg.draw(in: tileRect, from: .zero, operation: .sourceOver, fraction: 1.0)
cg.restoreGState()

// Subtle hairline border so light icons stay crisp on light Finder backgrounds
NSColor(calibratedWhite: 0.0, alpha: 0.10).setStroke()
roundedPath.lineWidth = 2.0
roundedPath.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ICONSET="${TMP_DIR}/AppIcon.iconset"
mkdir -p "$ICONSET"

echo "==> Generating .iconset sizes..."
sips -z 16 16     "$MASKED_1024" --out "${ICONSET}/icon_16x16.png" >/dev/null
sips -z 32 32     "$MASKED_1024" --out "${ICONSET}/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$MASKED_1024" --out "${ICONSET}/icon_32x32.png" >/dev/null
sips -z 64 64     "$MASKED_1024" --out "${ICONSET}/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$MASKED_1024" --out "${ICONSET}/icon_128x128.png" >/dev/null
sips -z 256 256   "$MASKED_1024" --out "${ICONSET}/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$MASKED_1024" --out "${ICONSET}/icon_256x256.png" >/dev/null
sips -z 512 512   "$MASKED_1024" --out "${ICONSET}/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$MASKED_1024" --out "${ICONSET}/icon_512x512.png" >/dev/null
cp -f "$MASKED_1024" "${ICONSET}/icon_512x512@2x.png"

echo "==> Building ${OUT_ICNS}..."
iconutil -c icns "$ICONSET" -o "$OUT_ICNS"
echo "==> Done: ${OUT_ICNS}"
