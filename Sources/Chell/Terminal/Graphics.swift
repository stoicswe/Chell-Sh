import Foundation
import CoreGraphics
import ImageIO

/// Decoders for in-terminal image protocols: Kitty graphics, iTerm2 inline images and Sixel.
final class Graphics {
    unowned let terminal: Terminal

    // Kitty state
    private var kittyImages: [UInt32: CGImage] = [:]
    private var kittyChunk: (params: [String: String], data: [UInt8])?

    init(terminal: Terminal) { self.terminal = terminal }

    private var cellW: Double { max(1, terminal.cellPixelWidth) }
    private var cellH: Double { max(1, terminal.cellPixelHeight) }

    // MARK: - Shared

    static func decodeImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func makeImage(rgba: [UInt8], width: Int, height: Int, hasAlpha: Bool) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let bpp = hasAlpha ? 4 : 3
        guard rgba.count >= width * height * bpp else { return nil }
        var pixels = rgba
        if !hasAlpha {
            // Expand RGB to RGBA.
            var out = [UInt8](repeating: 255, count: width * height * 4)
            for i in 0..<(width * height) {
                out[i * 4] = rgba[i * 3]; out[i * 4 + 1] = rgba[i * 3 + 1]; out[i * 4 + 2] = rgba[i * 3 + 2]
            }
            pixels = out
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func cellsFor(width: Int, height: Int) -> (Int, Int) {
        (Int((Double(width) / cellW).rounded(.up)), Int((Double(height) / cellH).rounded(.up)))
    }

    // MARK: - iTerm2: OSC 1337 ; File=[args]:base64

    func handleITermFile(_ payload: [UInt8]) {
        guard let colon = payload.firstIndex(of: 0x3A) else { return }
        let argStr = String(decoding: payload[..<colon], as: UTF8.self)
        var args: [String: String] = [:]
        for kv in argStr.split(separator: ";") {
            let p = kv.split(separator: "=", maxSplits: 1)
            if p.count == 2 { args[String(p[0])] = String(p[1]) }
        }
        guard args["inline"] == "1" else { return }   // downloads are not supported
        guard let data = Data(base64Encoded: Data(payload[(colon + 1)...]), options: .ignoreUnknownCharacters),
              let img = Graphics.decodeImage(data) else { return }

        func dim(_ key: String, pixels: Int, cell: Double, avail: Int) -> Int? {
            guard let v = args[key], v != "auto" else { return nil }
            if v.hasSuffix("px"), let n = Double(v.dropLast(2)) { return Int((n / cell).rounded(.up)) }
            if v.hasSuffix("%"), let n = Double(v.dropLast()) { return max(1, Int(Double(avail) * n / 100)) }
            return Int(v)
        }
        var (c, r) = cellsFor(width: img.width, height: img.height)
        let wc = dim("width", pixels: img.width, cell: cellW, avail: terminal.cols)
        let hc = dim("height", pixels: img.height, cell: cellH, avail: terminal.rows)
        let keepAspect = args["preserveAspectRatio"] != "0"
        switch (wc, hc) {
        case let (w?, h?): c = w; r = h
        case let (w?, nil):
            c = w
            if keepAspect { r = Int((Double(w) * cellW * Double(img.height) / Double(img.width) / cellH).rounded(.up)) }
        case let (nil, h?):
            r = h
            if keepAspect { c = Int((Double(h) * cellH * Double(img.width) / Double(img.height) / cellW).rounded(.up)) }
        default: break
        }
        // Fit to the terminal width.
        if c > terminal.cols {
            r = max(1, r * terminal.cols / c)
            c = terminal.cols
        }
        terminal.placeImage(img, cols: c, rows: r)
    }

    // MARK: - Kitty graphics: APC G <key=value,...> ; <base64> ST

    func handleKitty(_ body: [UInt8]) {
        let semi = body.firstIndex(of: 0x3B)
        let ctrl = String(decoding: body[..<(semi ?? body.endIndex)], as: UTF8.self)
        let payload = semi.map { Array(body[($0 + 1)...]) } ?? []
        var params: [String: String] = [:]
        for kv in ctrl.split(separator: ",") {
            let p = kv.split(separator: "=", maxSplits: 1)
            if p.count == 2 { params[String(p[0])] = String(p[1]) }
        }

        // Chunked transfers: m=1 means more data follows. Later chunks carry only m=.
        if var chunk = kittyChunk {
            chunk.data.append(contentsOf: payload)
            if params["m"] == "1" { kittyChunk = chunk; return }
            kittyChunk = nil
            process(params: chunk.params, payload: chunk.data)
            return
        }
        if params["m"] == "1" {
            kittyChunk = (params, payload)
            return
        }
        process(params: params, payload: payload)
    }

    private func process(params: [String: String], payload: [UInt8]) {
        let action = params["a"] ?? "t"
        let id = UInt32(params["i"] ?? "") ?? 0
        let quiet = Int(params["q"] ?? "0") ?? 0

        func respond(_ msg: String) {
            guard id != 0 else { return }
            if msg == "OK" && quiet >= 1 { return }
            if msg != "OK" && quiet >= 2 { return }
            terminal.reply("\u{1b}_Gi=\(id);\(msg)\u{1b}\\")
        }

        switch action {
        case "d":
            let what = params["d"] ?? "a"
            if what == "i" || what == "I", id != 0 { kittyImages[id] = nil }
            if what == "a" || what == "A" { kittyImages.removeAll() }
            return
        case "p":
            guard let img = kittyImages[id] else { respond("ENOENT:image not found"); return }
            put(img, params: params)
            respond("OK")
            return
        default: break
        }

        // Transmit (t), transmit+display (T) or query (q).
        guard (params["t"] ?? "d") == "d" else { respond("EINVAL:only direct transmission is supported"); return }
        guard let raw = Data(base64Encoded: Data(payload), options: .ignoreUnknownCharacters) else {
            respond("EINVAL:bad base64"); return
        }
        var bytes = raw
        if params["o"] == "z" {
            guard let inflated = Graphics.inflate(bytes) else { respond("EINVAL:bad zlib data"); return }
            bytes = inflated
        }
        let format = params["f"] ?? "32"
        let image: CGImage?
        switch format {
        case "100": image = Graphics.decodeImage(bytes)
        case "24", "32":
            let w = Int(params["s"] ?? "") ?? 0, h = Int(params["v"] ?? "") ?? 0
            image = Graphics.makeImage(rgba: [UInt8](bytes), width: w, height: h, hasAlpha: format == "32")
        default: image = nil
        }
        guard let img = image else { respond("EINVAL:could not decode image"); return }
        if action == "q" { respond("OK"); return }
        if id != 0 { kittyImages[id] = img }
        if kittyImages.count > 128, let k = kittyImages.keys.first { kittyImages[k] = nil }
        if action == "T" { put(img, params: params) }
        respond("OK")
    }

    private func put(_ img: CGImage, params: [String: String]) {
        var source = img
        // Optional source rectangle.
        if let w = Int(params["w"] ?? ""), let h = Int(params["h"] ?? ""), w > 0, h > 0 {
            let x = Int(params["x"] ?? "0") ?? 0, y = Int(params["y"] ?? "0") ?? 0
            if let cropped = img.cropping(to: CGRect(x: x, y: y, width: w, height: h)) { source = cropped }
        }
        var (c, r) = cellsFor(width: source.width, height: source.height)
        if let cc = Int(params["c"] ?? ""), cc > 0 {
            c = cc
            if params["r"] == nil { r = Int((Double(cc) * cellW * Double(source.height) / Double(source.width) / cellH).rounded(.up)) }
        }
        if let rr = Int(params["r"] ?? ""), rr > 0 {
            r = rr
            if params["c"] == nil { c = Int((Double(rr) * cellH * Double(source.width) / Double(source.height) / cellW).rounded(.up)) }
        }
        terminal.placeImage(source, cols: c, rows: r, moveCursor: params["C"] != "1", kittyStyle: true)
    }

    static func inflate(_ data: Data) -> Data? {
        // zlib stream: skip the 2-byte header and use raw deflate via NSData.
        guard data.count > 2 else { return nil }
        return try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib) as Data
    }

    // MARK: - Sixel

    func handleSixel(params: CSIParams, data: [UInt8]) {
        guard let img = SixelDecoder.decode(data, transparentBackground: params.raw(1) == 1) else { return }
        let (c, r) = cellsFor(width: img.width, height: img.height)
        terminal.placeImage(img, cols: c, rows: r)
    }
}

/// Decodes DEC Sixel graphics into a CGImage.
enum SixelDecoder {
    static func decode(_ data: [UInt8], transparentBackground: Bool) -> CGImage? {
        var palette = [UInt32](repeating: 0xFF000000, count: 256)
        // VT340 default colors for the first 16 registers.
        let defaults: [(Int, Int, Int)] = [(0,0,0),(20,20,80),(80,13,13),(20,80,20),(80,20,80),(20,80,80),(80,80,20),(53,53,53),
                                           (26,26,26),(33,33,60),(60,26,26),(33,60,33),(60,33,60),(33,60,60),(60,60,33),(80,80,80)]
        for (i, c) in defaults.enumerated() { palette[i] = rgbaFromPercent(c.0, c.1, c.2) }

        var width = 0, height = 0
        var pixels: [UInt32] = []
        var cap = (w: 0, h: 0)
        var x = 0, band = 0
        var color = 0
        var i = 0
        let n = data.count

        func ensure(_ w: Int, _ h: Int) {
            if w <= cap.w && h <= cap.h { return }
            let nw = max(cap.w, w, 64) , nh = max(cap.h, h, 6)
            let newW = w > cap.w ? max(nw, cap.w * 2) : cap.w
            let newH = h > cap.h ? max(nh, cap.h * 2) : cap.h
            var np = [UInt32](repeating: 0, count: newW * newH)
            for y in 0..<cap.h { for xx in 0..<cap.w { np[y * newW + xx] = pixels[y * cap.w + xx] } }
            pixels = np
            cap = (newW, newH)
        }

        func readNum() -> Int {
            var v = 0
            while i < n, data[i] >= 0x30, data[i] <= 0x39 { v = v * 10 + Int(data[i] - 0x30); i += 1 }
            return v
        }

        func paint(_ ch: UInt8, repeatCount: Int) {
            let bits = Int(ch) - 63
            let top = band * 6
            ensure(x + repeatCount, top + 6)
            let c = palette[color & 0xff]
            for b in 0..<6 where bits & (1 << b) != 0 {
                let row = (top + b) * cap.w
                for k in 0..<repeatCount { pixels[row + x + k] = c }
                height = max(height, top + b + 1)
            }
            x += repeatCount
            width = max(width, x)
        }

        while i < n {
            let ch = data[i]
            switch ch {
            case 0x22: // " raster attributes Pan;Pad;Ph;Pv
                i += 1
                _ = readNum(); if i < n, data[i] == 0x3B { i += 1 }
                _ = readNum(); if i < n, data[i] == 0x3B { i += 1 }
                let ph = readNum(); if i < n, data[i] == 0x3B { i += 1 }
                let pv = readNum()
                if ph > 0, pv > 0, ph < 10_000, pv < 10_000 { ensure(ph, pv) }
            case 0x23: // # color
                i += 1
                let reg = readNum()
                if i < n, data[i] == 0x3B {
                    i += 1
                    let space = readNum(); i += (i < n && data[i] == 0x3B) ? 1 : 0
                    let a = readNum(); i += (i < n && data[i] == 0x3B) ? 1 : 0
                    let b = readNum(); i += (i < n && data[i] == 0x3B) ? 1 : 0
                    let c = readNum()
                    if space == 2 { palette[reg & 0xff] = rgbaFromPercent(a, b, c) }
                    else if space == 1 { palette[reg & 0xff] = hls(a, b, c) }
                }
                color = reg
            case 0x21: // ! repeat
                i += 1
                let count = readNum()
                if i < n, data[i] >= 63, data[i] <= 126 { paint(data[i], repeatCount: min(count, 10_000)); i += 1 }
            case 0x24: x = 0; i += 1                   // $ carriage return
            case 0x2D: x = 0; band += 1; i += 1        // - next line
            case 63...126: paint(ch, repeatCount: 1); i += 1
            default: i += 1
            }
            if band > 2000 || width > 10_000 { break }
        }
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for xx in 0..<width {
                var p = pixels[y * cap.w + xx]
                if p == 0 && !transparentBackground { p = 0xFF000000 }
                let o = (y * width + xx) * 4
                rgba[o] = UInt8(p & 0xff); rgba[o + 1] = UInt8(p >> 8 & 0xff)
                rgba[o + 2] = UInt8(p >> 16 & 0xff); rgba[o + 3] = UInt8(p >> 24 & 0xff)
            }
        }
        return Graphics.makeImage(rgba: rgba, width: width, height: height, hasAlpha: true)
    }

    private static func rgbaFromPercent(_ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        let R = UInt32(min(100, r) * 255 / 100), G = UInt32(min(100, g) * 255 / 100), B = UInt32(min(100, b) * 255 / 100)
        return 0xFF000000 | B << 16 | G << 8 | R
    }

    private static func hls(_ h: Int, _ l: Int, _ s: Int) -> UInt32 {
        // Sixel HLS: hue 0 = blue; convert to standard HSL (hue 0 = red).
        let H = Double((h + 240) % 360) / 360, L = Double(l) / 100, S = Double(s) / 100
        func f(_ p: Double, _ q: Double, _ t0: Double) -> Double {
            var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
            if t < 1/6 { return p + (q - p) * 6 * t }
            if t < 1/2 { return q }
            if t < 2/3 { return p + (q - p) * (2/3 - t) * 6 }
            return p
        }
        let q = L < 0.5 ? L * (1 + S) : L + S - L * S
        let p = 2 * L - q
        let r = S == 0 ? L : f(p, q, H + 1/3), g = S == 0 ? L : f(p, q, H), b = S == 0 ? L : f(p, q, H - 1/3)
        return rgbaFromPercent(Int(r * 100), Int(g * 100), Int(b * 100))
    }
}
