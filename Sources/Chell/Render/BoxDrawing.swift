import CoreGraphics

/// Draws box-drawing (U+2500–257F), block elements (U+2580–259F) and Powerline glyphs
/// geometrically so lines join seamlessly across cells regardless of font.
enum BoxDrawing {
    /// Weights for up, down, left, right: 0 none, 1 light, 2 heavy, 3 double.
    private static let lines: [UInt32: (UInt8, UInt8, UInt8, UInt8)] = {
        var t: [UInt32: (UInt8, UInt8, UInt8, UInt8)] = [:]
        let spec: [(UInt32, String)] = [
            (0x2500, "0011"), (0x2501, "0022"), (0x2502, "1100"), (0x2503, "2200"),
            (0x250C, "0101"), (0x250D, "0102"), (0x250E, "0201"), (0x250F, "0202"),
            (0x2510, "0110"), (0x2511, "0120"), (0x2512, "0210"), (0x2513, "0220"),
            (0x2514, "1001"), (0x2515, "1002"), (0x2516, "2001"), (0x2517, "2002"),
            (0x2518, "1010"), (0x2519, "1020"), (0x251A, "2010"), (0x251B, "2020"),
            (0x251C, "1101"), (0x251D, "1102"), (0x251E, "2101"), (0x251F, "1201"),
            (0x2520, "2201"), (0x2521, "2102"), (0x2522, "1202"), (0x2523, "2202"),
            (0x2524, "1110"), (0x2525, "1120"), (0x2526, "2110"), (0x2527, "1210"),
            (0x2528, "2210"), (0x2529, "2120"), (0x252A, "1220"), (0x252B, "2220"),
            (0x252C, "0111"), (0x252D, "0121"), (0x252E, "0112"), (0x252F, "0122"),
            (0x2530, "0211"), (0x2531, "0221"), (0x2532, "0212"), (0x2533, "0222"),
            (0x2534, "1011"), (0x2535, "1021"), (0x2536, "1012"), (0x2537, "1022"),
            (0x2538, "2011"), (0x2539, "2021"), (0x253A, "2012"), (0x253B, "2022"),
            (0x253C, "1111"), (0x253D, "1121"), (0x253E, "1112"), (0x253F, "1122"),
            (0x2540, "2111"), (0x2541, "1211"), (0x2542, "2211"), (0x2543, "2121"),
            (0x2544, "2112"), (0x2545, "1221"), (0x2546, "1212"), (0x2547, "2122"),
            (0x2548, "1222"), (0x2549, "2221"), (0x254A, "2212"), (0x254B, "2222"),
            (0x2550, "0033"), (0x2551, "3300"), (0x2552, "0103"), (0x2553, "0301"),
            (0x2554, "0303"), (0x2555, "0130"), (0x2556, "0310"), (0x2557, "0330"),
            (0x2558, "1003"), (0x2559, "3001"), (0x255A, "3003"), (0x255B, "1030"),
            (0x255C, "3010"), (0x255D, "3030"), (0x255E, "1103"), (0x255F, "3301"),
            (0x2560, "3303"), (0x2561, "1130"), (0x2562, "3310"), (0x2563, "3330"),
            (0x2564, "0133"), (0x2565, "0311"), (0x2566, "0333"), (0x2567, "1033"),
            (0x2568, "3011"), (0x2569, "3033"), (0x256A, "1133"), (0x256B, "3311"),
            (0x256C, "3333"),
            (0x2574, "0010"), (0x2575, "1000"), (0x2576, "0001"), (0x2577, "0100"),
            (0x2578, "0020"), (0x2579, "2000"), (0x257A, "0002"), (0x257B, "0200"),
            (0x257C, "0012"), (0x257D, "1200"), (0x257E, "0021"), (0x257F, "2100"),
        ]
        for (k, s) in spec {
            let d = s.utf8.map { $0 - 48 }
            t[k] = (d[0], d[1], d[2], d[3])
        }
        return t
    }()

    static func handles(_ c: UInt32) -> Bool {
        if lines[c] != nil { return true }
        return (0x2504...0x250B).contains(c) || (0x254C...0x254F).contains(c) || (0x256D...0x2573).contains(c)
            || (0x2580...0x259F).contains(c)
    }

    static func draw(_ c: UInt32, in r: CGRect, color: CGColor, ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        let light = max(1, (r.width / 8).rounded())
        let heavy = light * 2

        if let w = lines[c] {
            drawLines(w, r, light: light, heavy: heavy, ctx: ctx)
            return
        }
        switch c {
        case 0x2504...0x250B, 0x254C...0x254F:
            let isHeavy = [0x2505, 0x2507, 0x2509, 0x250B, 0x254D, 0x254F].contains(c)
            let vertical = [0x2506, 0x2507, 0x250A, 0x250B, 0x254E, 0x254F].contains(c)
            let segments: CGFloat = (0x254C...0x254F).contains(c) ? 2 : ((0x2504...0x2507).contains(c) ? 3 : 4)
            let t = isHeavy ? heavy : light
            let len = (vertical ? r.height : r.width) / segments
            for i in 0..<Int(segments) {
                let o = CGFloat(i) * len
                if vertical {
                    ctx.fill(CGRect(x: (r.midX - t / 2).rounded(), y: r.minY + o + len * 0.15, width: t, height: len * 0.7))
                } else {
                    ctx.fill(CGRect(x: r.minX + o + len * 0.15, y: (r.midY - t / 2).rounded(), width: len * 0.7, height: t))
                }
            }
        case 0x256D...0x2570:
            // Rounded corners: quarter arcs joining the cell edge midpoints.
            ctx.setLineWidth(light)
            let cx = (r.midX - light / 2).rounded() + light / 2, cy = (r.midY - light / 2).rounded() + light / 2
            let rad = min(r.width, r.height) / 2
            let p = CGMutablePath()
            switch c {
            case 0x256D: p.move(to: CGPoint(x: cx, y: r.maxY)); p.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: r.maxX, y: cy), radius: rad); p.addLine(to: CGPoint(x: r.maxX, y: cy))
            case 0x256E: p.move(to: CGPoint(x: cx, y: r.maxY)); p.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: r.minX, y: cy), radius: rad); p.addLine(to: CGPoint(x: r.minX, y: cy))
            case 0x256F: p.move(to: CGPoint(x: cx, y: r.minY)); p.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: r.minX, y: cy), radius: rad); p.addLine(to: CGPoint(x: r.minX, y: cy))
            default: p.move(to: CGPoint(x: cx, y: r.minY)); p.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: r.maxX, y: cy), radius: rad); p.addLine(to: CGPoint(x: r.maxX, y: cy))
            }
            ctx.addPath(p); ctx.strokePath()
        case 0x2571...0x2573:
            ctx.setLineWidth(light)
            if c != 0x2572 { ctx.move(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY)) }
            if c != 0x2571 { ctx.move(to: CGPoint(x: r.minX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY)) }
            ctx.strokePath()
        case 0x2580: ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2))
        case 0x2581...0x2588:
            let h = r.height * CGFloat(c - 0x2580) / 8
            ctx.fill(CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h))
        case 0x2589...0x258F:
            let w = r.width * CGFloat(8 - (c - 0x2588)) / 8
            ctx.fill(CGRect(x: r.minX, y: r.minY, width: w, height: r.height))
        case 0x2590: ctx.fill(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
        case 0x2591...0x2593:
            ctx.setFillColor(color.copy(alpha: color.alpha * CGFloat(c - 0x2590) * 0.25) ?? color)
            ctx.fill(r)
        case 0x2594: ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 8))
        case 0x2595: ctx.fill(CGRect(x: r.maxX - r.width / 8, y: r.minY, width: r.width / 8, height: r.height))
        case 0x2596...0x259F:
            // Quadrants: bit 0 UL, 1 UR, 2 LL, 3 LR
            let q: [UInt32: Int] = [0x2596: 4, 0x2597: 8, 0x2598: 1, 0x2599: 1 | 4 | 8, 0x259A: 1 | 8,
                                    0x259B: 1 | 2 | 4, 0x259C: 1 | 2 | 8, 0x259D: 2, 0x259E: 2 | 4, 0x259F: 2 | 4 | 8]
            let m = q[c] ?? 0
            let hw = r.width / 2, hh = r.height / 2
            if m & 1 != 0 { ctx.fill(CGRect(x: r.minX, y: r.minY, width: hw, height: hh)) }
            if m & 2 != 0 { ctx.fill(CGRect(x: r.midX, y: r.minY, width: hw, height: hh)) }
            if m & 4 != 0 { ctx.fill(CGRect(x: r.minX, y: r.midY, width: hw, height: hh)) }
            if m & 8 != 0 { ctx.fill(CGRect(x: r.midX, y: r.midY, width: hw, height: hh)) }
        case 0xE0B0: // right-pointing solid triangle
            ctx.move(to: CGPoint(x: r.minX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY)); ctx.closePath(); ctx.fillPath()
        case 0xE0B2:
            ctx.move(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.minX, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); ctx.closePath(); ctx.fillPath()
        case 0xE0B1:
            ctx.setLineWidth(light)
            ctx.move(to: CGPoint(x: r.minX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY)); ctx.strokePath()
        case 0xE0B3:
            ctx.setLineWidth(light)
            ctx.move(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: CGPoint(x: r.minX, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); ctx.strokePath()
        case 0xE0B4:
            ctx.addEllipse(in: CGRect(x: r.minX - r.width, y: r.minY, width: r.width * 2, height: r.height)); ctx.fillPath()
        case 0xE0B6:
            ctx.addEllipse(in: CGRect(x: r.minX, y: r.minY, width: r.width * 2, height: r.height)); ctx.fillPath()
        case 0xE0B5, 0xE0B7: break
        default: break
        }
    }

    private static func drawLines(_ w: (UInt8, UInt8, UInt8, UInt8), _ r: CGRect, light: CGFloat, heavy: CGFloat, ctx: CGContext) {
        let (up, down, left, right) = w
        let cx = (r.midX - light / 2).rounded() + light / 2
        let cy = (r.midY - light / 2).rounded() + light / 2
        func thick(_ v: UInt8) -> CGFloat { v == 2 ? heavy : light }
        let gap = light   // spacing for double lines
        // Half-extent of the vertical / horizontal strokes at the center, so joins overlap cleanly.
        let hExt = max(thick(max(up, down) == 3 ? 1 : max(up, down)) / 2, (up == 3 || down == 3) ? gap + light / 2 : 0)
        let vExt = max(thick(max(left, right) == 3 ? 1 : max(left, right)) / 2, (left == 3 || right == 3) ? gap + light / 2 : 0)

        func vSeg(from y0: CGFloat, to y1: CGFloat, weight: UInt8) {
            guard weight > 0 else { return }
            if weight == 3 {
                for dx in [-gap - light / 2, gap - light / 2 + light] {
                    ctx.fill(CGRect(x: cx + dx - light / 2, y: min(y0, y1), width: light, height: abs(y1 - y0)))
                }
            } else {
                let t = thick(weight)
                ctx.fill(CGRect(x: cx - t / 2, y: min(y0, y1), width: t, height: abs(y1 - y0)))
            }
        }
        func hSeg(from x0: CGFloat, to x1: CGFloat, weight: UInt8) {
            guard weight > 0 else { return }
            if weight == 3 {
                for dy in [-gap - light / 2, gap - light / 2 + light] {
                    ctx.fill(CGRect(x: min(x0, x1), y: cy + dy - light / 2, width: abs(x1 - x0), height: light))
                }
            } else {
                let t = thick(weight)
                ctx.fill(CGRect(x: min(x0, x1), y: cy - t / 2, width: abs(x1 - x0), height: t))
            }
        }
        vSeg(from: r.minY, to: cy + vExt, weight: up)
        vSeg(from: cy - vExt, to: r.maxY, weight: down)
        hSeg(from: r.minX, to: cx + hExt, weight: left)
        hSeg(from: cx - hExt, to: r.maxX, weight: right)
    }
}
