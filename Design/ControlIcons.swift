// Editable artwork for the companion toolbar and mode picker.
// Run from the repository root on macOS to export all five styles and their off-state masks.
// swift Design/ControlIcons.swift Sources/Vela/Assets/ControlIcons

import AppKit

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift Design/ControlIcons.swift OUTPUT_DIRECTORY\n", stderr)
    exit(2)
}

// Vela's control artwork is drawn in a top-left 24 pt coordinate system.
typealias Point = (CGFloat, CGFloat)
let pixels = 256
let scale = CGFloat(pixels) / 24
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.translateBy(x: 0, y: CGFloat(pixels))
context.scaleBy(x: scale, y: -scale)

func point(_ p: Point) -> CGPoint { CGPoint(x: p.0, y: p.1) }

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

extension CGMutablePath {
    static func start(_ x: CGFloat, _ y: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: y))
        return path
    }
    func line(_ x: CGFloat, _ y: CGFloat) { addLine(to: CGPoint(x: x, y: y)) }
    func curve(_ a: Point, _ b: Point, _ c: Point) {
        addCurve(to: point(c), control1: point(a), control2: point(b))
    }
}

func rod(_ a: Point, _ b: Point, _ width: CGFloat) -> CGPath {
    let path = CGMutablePath.start(a.0, a.1)
    path.addLine(to: point(b))
    return line(path, width)
}

func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(
        roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius,
        transform: nil)
}

func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
}

func fill(_ path: CGPath, _ hex: Int, _ opacity: CGFloat = 1) {
    context.setFillColor(color(hex, opacity))
    context.addPath(path)
    context.fillPath()
}

func clipped(_ path: CGPath, _ draw: () -> Void) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    draw()
    context.restoreGState()
}

func wash(_ colors: [Int], _ start: Point, _ end: Point, _ alpha: CGFloat = 1) {
    let gradient = CGGradient(colorsSpace: space, colors: colors.map { color($0, alpha) } as CFArray, locations: nil)!
    context.drawLinearGradient(
        gradient, start: point(start), end: point(end),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func light(
    _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ angle: CGFloat,
    _ tint: Int = 0xFFFFFF, _ intensity: CGFloat = 1
) {
    context.saveGState()
    context.translateBy(x: x, y: y)
    context.rotate(by: angle)
    context.scaleBy(x: rx, y: ry)
    let colors = [color(tint, intensity), color(tint, intensity * 0.44), color(tint, 0)]
    let stops: [CGFloat] = [0, 0.45, 1]
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
    context.drawRadialGradient(
        gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
    context.restoreGState()
}

// Move the silhouette off the canvas and offset only its shadow back into view.
// The context takes shadow offsets and blur in device pixels.
func shadow(_ path: CGPath, _ x: CGFloat, _ y: CGFloat, _ blur: CGFloat, _ tint: Int, _ opacity: CGFloat) {
    context.saveGState()
    let displacement: CGFloat = 48
    let offset = CGSize(width: (x + displacement) * scale, height: -y * scale)
    context.setShadow(offset: offset, blur: blur * scale, color: color(tint, opacity))
    context.translateBy(x: -displacement, y: 0)
    context.addPath(path)
    context.setFillColor(color(0))
    context.fillPath(using: .evenOdd)
    context.restoreGState()
}

func line(_ shape: CGPath, _ width: CGFloat) -> CGPath {
    shape.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
}

// Even-odd filling turns an outer shadow into an inset shadow along the rim.
func outside(_ path: CGPath) -> CGPath {
    let result = CGMutablePath()
    result.addRect(CGRect(x: -4, y: -4, width: 32, height: 32))
    result.addPath(path)
    return result
}

let background = disc(12, 12, 10.6)

func plate(_ top: Int, _ center: Int, _ base: Int, _ lightColor: Int, _ art: () -> Void) {
    clipped(background) {
        wash([top, center, base], (10.7, 1.5), (13.3, 22.5))
        light(6, 5, 14, 13, 0, 0xFFFFFF, 0.13)
        light(18.3, 22.1, 16.4, 12, -0.3, lightColor, 0.86)
        let rim = outside(background)
        shadow(rim, 0, -0.32, 1.33, 0x101343, 0.39)
        shadow(rim, 0, 0.14, 0.57, 0xFFFFFF, 0.37)
        art()
        clipped(line(disc(12, 12, 10.39), 0.23)) {
            light(8.8, 1.7, 12.3, 8.1, -0.12, 0xFFFFFF, 0.74)
            light(17.4, 21.1, 13.6, 6.1, -0.56, 0xFFFFFF, 0.49)
        }
    }
}

func raised(
    _ shape: CGPath, _ colors: [Int] = [0xFFFFFF, 0xFEFFFF, 0xF0F6FF],
    shade: Int = 0x151647, depth: CGFloat = 1
) {
    let shape = shape.normalized(using: .winding)
    let rect = shape.boundingBoxOfPath
    shadow(shape, 0, 0.91 * depth, 1.62 * depth, shade, 0.47)
    shadow(shape, 0, 0.25 * depth, 0.59 * depth, shade, 0.31)
    clipped(shape) {
        wash(colors, (rect.midX, rect.minY), (rect.midX, rect.maxY))
        let edge = outside(shape)
        shadow(edge, 0, -0.11, 0.32, shade, 0.3)
        shadow(edge, 0, 0.14, 0.24, 0xFFFFFF, 0.92)
    }
}

// AppKit tints the alpha channel of an inactive button. Cut the foreground out
// of the disc so the glyph follows the light or dark material underneath.
func mask(_ draw: () -> Void) {
    clipped(background) {
        fill(background, 0)
        context.setBlendMode(.destinationOut)
        light(9, 2, 17, 12, 0, 0, 0.25)
        light(17.9, 21, 14, 7, -0.26, 0, 0.16)
        fill(line(disc(12, 12, 10.21), 0.31), 0, 0.22)
        context.setBlendMode(.clear)
        draw()
    }
}

func power(active: Bool) {
    let ring = CGMutablePath()
    ring.addArc(
        center: CGPoint(x: 12, y: 12.71), radius: 5.92,
        startAngle: -0.932, endAngle: .pi + 0.932, clockwise: false)
    let glyph = CGMutablePath()
    glyph.addPath(line(ring, 2.14))
    glyph.addPath(rod((12, 5.29), (12, 11.56), 2.11))
    if active {
        plate(0x42DEA9, 0x02B383, 0x007873, 0x00ECA3) { raised(glyph, shade: 0x055D41) }
    } else {
        mask { fill(glyph, 0) }
    }
}

func agent(active: Bool) {
    let shell = CGMutablePath.start(12, 8.06)
    shell.curve((17.45, 8.06), (19.15, 9.66), (19.15, 13.46))
    shell.curve((19.15, 17.37), (16.65, 18.42), (12, 18.42))
    shell.curve((7.35, 18.42), (4.85, 17.37), (4.85, 13.46))
    shell.curve((4.85, 9.66), (6.55, 8.06), (12, 8.06))
    shell.closeSubpath()
    let visor = CGMutablePath.start(12, 9.95)
    visor.curve((16.39, 9.95), (17.56, 10.8), (17.56, 13.58))
    visor.curve((17.56, 16.69), (15.21, 16.87), (13.34, 16.46))
    visor.curve((12.23, 16.22), (11.77, 16.22), (10.66, 16.46))
    visor.curve((8.79, 16.87), (6.44, 16.69), (6.44, 13.58))
    visor.curve((6.44, 10.8), (7.61, 9.95), (12, 9.95))
    visor.closeSubpath()
    let stem = rod((12, 6), (12, 8.79), 1.29)
    let bulb = disc(12, 5.93, 1.48)
    let eyes = CGMutablePath()
    for x: CGFloat in [9.65, 14.35] {
        eyes.addPath(rod((x - 0.34, 12.33), (x + 0.34, 14.05), 1.92))
    }
    if active {
        plate(0xBE94FF, 0x8149F4, 0x4223BB, 0xEA60FF) {
            raised(stem, depth: 0.4)
            raised(bulb)
            raised(shell)
            clipped(visor) {
                wash([0x0F0B30, 0x3A2581, 0x15123A], (12, 10.2), (12, 16.6))
                light(8, 10.5, 5, 4, -0.2, 0x89BDFF, 0.68)
                light(16.5, 12.53, 4, 3, 0.33, 0xCE44FF, 0.62)
                shadow(eyes, 0, 0, 1.25, 0x83FFFF, 1)
                fill(eyes, 0xFFFFFF)
            }
        }
    } else {
        mask {
            fill(stem, 0)
            fill(bulb, 0)
            fill(shell, 0)
            context.setBlendMode(.normal)
            fill(eyes, 0)
        }
    }
}

func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    let path = CGMutablePath.start(x, y - r)
    path.curve((x + 0.26 * r, y - 0.26 * r), (x + 0.26 * r, y - 0.26 * r), (x + r, y))
    path.curve((x + 0.26 * r, y + 0.26 * r), (x + 0.26 * r, y + 0.26 * r), (x, y + r))
    path.curve((x - 0.26 * r, y + 0.26 * r), (x - 0.26 * r, y + 0.26 * r), (x - r, y))
    path.curve((x - 0.26 * r, y - 0.26 * r), (x - 0.26 * r, y - 0.26 * r), (x, y - r))
    return path
}

func horizon(day: Bool) {
    let ridge = CGMutablePath.start(0, 13.78)
    ridge.curve((5.96, 11.14), (10.7, 19.2), (17.76, 14.28))
    ridge.curve((20.4, 12.44), (21.61, 12.14), (24, 12.01))
    ridge.line(24, 24)
    ridge.line(0, 24)
    clipped(ridge) {
        wash(
            day ? [0x0155FC, 0x00BEFF, 0xE4FFFF] : [0x594AFE, 0x816BFF, 0xD4B3FF],
            (2, 20), (22, 15), 0.43)
    }
    let near = CGMutablePath.start(0, 14.36)
    near.curve((10, 14), (13.1, 21.91), (24, 15.13))
    near.line(24, 24)
    near.line(0, 24)
    clipped(near) {
        wash(day ? [0xB2F8FF, 0x237FFF] : [0xA29EFF, 0x251DBE], (5, 16), (18, 22), 0.44)
    }
}

func day() {
    plate(0x43AEFF, 0x0077F4, 0x0921C6, 0x07DBFF) {
        horizon(day: true)
        light(11.63, 10.84, 9, 9, 0, 0x8AF4FF, 0.34)
        let rays = CGMutablePath()
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4
            func ray(_ r: CGFloat) -> Point { (12 + cos(angle) * r, 11.94 + sin(angle) * r) }
            rays.addPath(rod(ray(5.46), ray(7.05), 1.49))
        }
        raised(rays, depth: 0.61)
        raised(disc(12, 11.94, 4.02), [0xFFFDAA, 0xFFDA3A, 0xFFA50D], shade: 0x824814)
    }
}

func crescent() -> CGPath {
    let moon = CGMutablePath.start(11.83, 5.82)
    moon.curve((8.41, 5.94), (5.67, 8.71), (5.67, 12.14))
    moon.curve((5.67, 15.77), (8.56, 18.37), (12.04, 18.37))
    moon.curve((14.71, 18.37), (17.01, 16.82), (18.02, 14.53))
    moon.curve((18.23, 14.09), (17.91, 13.8), (17.52, 13.9))
    moon.curve((12.4, 15.11), (9.58, 10.51), (12.21, 6.51))
    moon.curve((12.43, 6.17), (12.23, 5.8), (11.83, 5.82))
    moon.closeSubpath()
    return moon
}

func night() {
    plate(0x13194C, 0x322694, 0x4526BE, 0xBC73FF) {
        horizon(day: false)
        let moon = crescent()
        light(10, 12, 9, 9, 0, 0x9AABFF, 0.47)
        raised(moon, [0xFFFFFF, 0xFCFDFF, 0xCDD7FF])
        raised(star(15.85, 9.08, 2.76), depth: 0.5)
        fill(disc(18.99, 11.84, 0.5), 0xFFFFFF, 0.82)
        fill(disc(13.72, 5.01, 0.41), 0xFFFFFF, 0.75)
    }
}

func laptopLid(base: CGPath, hinge: Point, degrees: CGFloat, thickness: CGFloat) -> CGPath {
    // Count both round caps in the lid length and leave a small inset when closed.
    let length = base.boundingBoxOfPath.width * 0.96 - thickness
    let angle = degrees * .pi / 180
    let tip = (hinge.0 + length * cos(angle), hinge.1 - length * sin(angle))
    return rod(hinge, tip, thickness)
}

func lid() {
    plate(0xFFAC52, 0xFF6A1B, 0xE8331E, 0xFFBE09) {
        let base = CGMutablePath.start(5.32, 14.96)
        base.line(18.9, 14.96)
        base.curve((19.74, 14.96), (19.27, 17.25), (17.63, 17.25))
        base.line(6.04, 17.25)
        base.curve((4.48, 17.25), (4.18, 14.96), (5.32, 14.96))
        let lid = laptopLid(base: base, hinge: (5.68, 15.74), degrees: 30, thickness: 1.69)
        raised(lid, [0xFFFFFF, 0xFFF4E0], shade: 0x912310, depth: 0.85)
        raised(base, [0xFFFFFF, 0xFFF4DD, 0xF5D3BC], shade: 0x8A1709, depth: 0.8)
        fill(rod((15.69, 16.05), (17.28, 16.05), 0.81), 0xAF4517, 0.91)
        let arrow = CGMutablePath.start(7.16, 6.52)
        arrow.curve((9.06, 5.31), (11.18, 5.78), (12.16, 7.96))
        arrow.move(to: point((12.45, 5.51)))
        arrow.line(12.25, 8.29)
        arrow.line(9.43, 8.68)
        raised(line(arrow, 1.52), shade: 0x9F2C05, depth: 0.75)
    }
}

func blackout() {
    plate(0x414960, 0x1A1E34, 0x090D1E, 0x5775A8) {
        let stand = CGMutablePath.start(10.69, 15.39)
        stand.line(13.31, 15.39)
        stand.curve((13.24, 17.1), (13.76, 17.29), (15.22, 17.51))
        stand.curve((16.17, 17.62), (15.97, 18.62), (15.31, 18.62))
        stand.line(8.69, 18.62)
        stand.curve((8.03, 18.62), (7.83, 17.62), (8.78, 17.51))
        stand.curve((10.24, 17.29), (10.76, 17.1), (10.69, 15.39))
        raised(stand, [0x7888AD, 0xE5EDFF], depth: 0.55)
        let frame = box(5.14, 7.04, 13.72, 8.58, 1.48)
        raised(line(frame, 1.48), [0xFFFFFF, 0xE5F1FF], depth: 0.76)
        let slash = rod((5.35, 5.59), (18.65, 17.78), 2.28)
        raised(slash, [0xFF737B, 0xFF3A45, 0xFF3444], depth: 0.86)
    }
}

func gear() -> CGPath {
    let cog = CGMutablePath()
    for tooth in 0..<8 {
        let angle = CGFloat(tooth) * .pi / 4
        func polar(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: 12 + x * cos(angle) - y * sin(angle), y: 12 + x * sin(angle) + y * cos(angle))
        }
        if tooth == 0 { cog.move(to: polar(-2.172, -5.243)) }
        func curve(_ a: Point, _ b: Point, _ end: Point) {
            cog.addCurve(to: polar(end.0, end.1), control1: polar(a.0, a.1), control2: polar(b.0, b.1))
        }
        curve((-1.31, -5.60), (-1.63, -6.24), (-1.31, -6.97))
        curve((-1.16, -7.42), (-0.93, -7.55), (-0.52, -7.55))
        cog.addLine(to: polar(0.52, -7.55))
        curve((0.93, -7.55), (1.16, -7.42), (1.31, -6.97))
        curve((1.63, -6.24), (1.31, -5.60), (2.172, -5.243))
    }
    cog.closeSubpath()
    return cog
}

func settings() {
    plate(0xB8C4DA, 0x75859E, 0x3F4C69, 0xBACDE2) {
        clipped(disc(12, 12, 8.74)) {
            wash([0x2C3850, 0x73829F], (12, 3.26), (12, 20.74))
            light(12, 4, 10, 8, 0, 0xB8C9E9, 0.43)
        }
        raised(gear(), [0xFFFFFF, 0xF5F7FF, 0xC6CFDF], shade: 0x11172B)
        clipped(disc(12, 12, 3.68)) {
            wash([0x333E52, 0x6A758A], (12, 8.2), (12, 15.8))
            raised(disc(12, 12, 2.41), [0xF9FBFF, 0xB2BECE])
        }
    }
}

// MARK: - Flat artwork

enum FlatStyle: String, CaseIterable {
    case line, codex, duotone
}

func erase(_ path: CGPath) {
    context.saveGState()
    context.setBlendMode(.clear)
    fill(path, 0)
    context.restoreGState()
}

func enlarged(_ path: CGPath, by factor: CGFloat) -> CGPath {
    var transform = CGAffineTransform(translationX: 12, y: 12).scaledBy(x: factor, y: factor).translatedBy(
        x: -12, y: -12)
    return path.copy(using: &transform)!
}

func paint(_ shape: CGPath, _ top: Int, _ bottom: Int) {
    let bounds = shape.boundingBoxOfPath
    clipped(shape) { wash([top, bottom], (bounds.midX, bounds.minY), (bounds.midX, bounds.maxY)) }
}

// The two inks stay the same across the whole duotone family.
let iris = 0x6A5BE5
let jade = 0x13BAA4

func flatPower(_ style: FlatStyle) {
    let arc = CGMutablePath()
    arc.addArc(
        center: CGPoint(x: 12, y: 12.9), radius: style == .line ? 8.42 : 8.28, startAngle: -0.95,
        endAngle: .pi + 0.95, clockwise: false)
    let weight: CGFloat = style == .line ? 2.15 : 3.35
    let ring = line(arc, weight)
    let bar = rod((12, 3.25), (12, 10.89), weight)
    if style == .codex {
        paint(ring, 0x31DB8B, 0x009863)
        paint(bar, 0x20CA79, 0x009D65)
    } else {
        fill(ring, style == .line ? 0 : iris)
        fill(bar, style == .line ? 0 : jade)
    }
}

func agentEyes() -> CGPath {
    let eyes = CGMutablePath()
    for x: CGFloat in [8.9, 15.1] {
        eyes.addPath(rod((x - 0.48, 12.42), (x + 0.48, 15.15), 2.36))
    }
    return eyes
}

func flatAgent(_ style: FlatStyle) {
    let head = box(3.5, 7.5, 17, 13.25, 5.25)
    let eyes = agentEyes()
    let antenna = rod((12, 4.7), (12, 8), 1.84)
    let bulb = disc(12, 3.94, 1.95)
    let ears: [CGPath] = [2.67, 21.33].map { rod(($0, 12.5), ($0, 15.48), 1.98) }
    switch style {
    case .line:
        fill(rod((12, 4.7), (12, 7), 1.82), 0)
        fill(bulb, 0)
        fill(line(head, 1.94), 0)
        fill(eyes, 0)
        for ear in ears { fill(ear, 0) }
    case .codex:
        fill(antenna, 0x8352DE)
        fill(bulb, 0xBB6BFA)
        for ear in ears { fill(ear, 0x773DE9) }
        paint(box(3.4, 6.74, 17.2, 14.51, 5.35), 0xD087FF, 0x743CF3)
        fill(box(5.5, 9.35, 13, 9.15, 4.07), 0x5226B6)
        fill(eyes, 0xFFFFFF)
    case .duotone:
        fill(antenna, iris)
        fill(star(12, 4.25, 3.7), jade)
        fill(box(1.5, 11.72, 21, 5.42, 2.6), jade)
        fill(box(4, 7.45, 16, 13.55, 5.3), iris)
        erase(eyes)
    }
}

func flatDay(_ style: FlatStyle) {
    let outline = style == .line
    let rays = CGMutablePath()
    let count = style == .duotone ? 12 : 8
    for i in 0..<count {
        let a = 2 * .pi * CGFloat(i) / CGFloat(count)
        func ray(_ radius: CGFloat) -> Point { (12 + cos(a) * radius, 12 + sin(a) * radius) }
        rays.addPath(rod(ray(outline ? 7.18 : 7.42), ray(outline ? 9.01 : 9.06), outline ? 1.9 : 2.28))
    }
    switch style {
    case .line:
        fill(rays, 0)
        fill(line(disc(12, 12, 4.67), 1.91), 0)
    case .codex:
        fill(rays, 0xFF9E14)
        paint(disc(12, 12, 5.69), 0xFFD84B, 0xFF870B)
    case .duotone:
        fill(rays, iris)
        fill(disc(12, 12, 5.68), jade)
    }
}

func flatNight(_ style: FlatStyle) {
    let path = enlarged(crescent(), by: style == .line ? 1.43 : 1.62)
    if style == .line {
        fill(line(path, 1.92), 0)
        fill(star(17.06, 7.76, 3.64), 0)
    } else if style == .codex {
        paint(path, 0x8296FF, 0x5146DC)
        fill(star(17.16, 8.59, 4.25), 0xAA85FF)
        fill(disc(14.64, 3.48, 0.92), 0x767AFF)
    } else {
        fill(path, iris)
        fill(star(17.3, 7.6, 4.72), jade)
    }
}

func flatLid(_ style: FlatStyle) {
    let arrow = CGMutablePath.start(5.95, 4.33)
    arrow.curve((9.28, 3.49), (12.21, 4.25), (13.25, 7.36))
    arrow.move(to: point((13.73, 3.55)))
    arrow.line(13.35, 7.87)
    arrow.line(9.38, 8.27)
    let base = box(1.37, 18.03, 21.26, 3.4, 1.7)
    let panel = laptopLid(base: base, hinge: (3.07, 19.04), degrees: 33, thickness: style == .line ? 2.16 : 2.83)
    if style == .codex {
        paint(panel, 0x51BFFF, 0x327AF4)
        paint(base, 0x387CFB, 0x2358DF)
        paint(line(arrow, 2.58), 0x23C5FF, 0x1779FF)
    } else {
        fill(panel, style == .line ? 0 : iris)
        fill(base, style == .line ? 0 : iris)
        fill(line(arrow, style == .line ? 1.86 : 2.6), style == .line ? 0 : jade)
    }
    erase(rod((16.91, 19.73), (19.13, 19.73), 1.21))
}

func flatBlackout(_ style: FlatStyle) {
    let frame = box(2.7, 4.13, 18.6, 13.45, 2.7)
    let base = rod((7.85, 20.74), (16.15, 20.74), 1.85)
    let slash = ((2.96, 3.05) as Point, (21.13, 20.93) as Point)
    let ink = style == .line ? 0 : (style == .codex ? 0xE83A50 : iris)
    fill(rod((12, 17.89), (12, 20.43), 2.52), ink)
    fill(base, ink)
    if style == .line {
        fill(line(frame, 1.86), ink)
    } else if style == .codex {
        paint(frame, 0xFF7777, 0xE8264D)
    } else {
        fill(frame, iris)
    }
    erase(rod(slash.0, slash.1, style == .line ? 4.6 : 5.2))
    fill(rod(slash.0, slash.1, style == .line ? 1.97 : 2.49), style == .duotone ? jade : ink)
}

func flatSettings(_ style: FlatStyle) {
    let cog = enlarged(gear(), by: style == .line ? 1.2 : 1.35)
    if style == .line {
        fill(line(cog, 1.82), 0)
        fill(line(disc(12, 12, 3.14), 1.82), 0)
    } else if style == .codex {
        paint(cog, 0x91A1BB, 0x4F617C)
        erase(disc(12, 12, 4.85))
        fill(disc(12, 12, 3.32), 0x4399FF)
    } else {
        fill(cog, iris)
        erase(disc(12, 12, 4.98))
        fill(disc(12, 12, 3.52), jade)
    }
}

// Each sprite occupies the middle 14 cells of a 16-cell grid. One cell is
// exactly three physical pixels on a 2x display in the 24-point toolbar.
func pixelArt(_ name: String) {
    let rows: [String]
    let base: Int
    let bright: Int
    switch name {
    case "power":
        (base, bright) = (0x00996F, 0x2CE1AC)
        rows = [
            "......++......", "......++......", "..++..++..++..", ".+++..++..+++.",
            ".++...++...++.", "++....##....++", "++....##....++", "++..........++",
            "++..........++", "#++........++#", ".#++......++#.", "..#++++++++#..",
            "...##++++##...", ".....####.....",
        ]
    case "agent":
        (base, bright) = (0x704AD4, 0xC58CFF)
        rows = [
            "......++......", "......++......", "......##......", "...++++++++...",
            "..++++++++++..", "..++++++++++..", "##++..++..++##", "##++..++..++##",
            "##++..++..++##", "##++..++..++##", "..++++++++++..", "..##++++++##..",
            "...########...", "..............",
        ]
    case "display":
        (base, bright) = (0xF17A21, 0xFFC526)
        rows = [
            "......##......", ".##...##...##.", ".##........##.", ".....####.....",
            "....#++++#....", "...#++++++#...", "##.#++++++#.##", "##.#++++++#.##",
            "...#++++++#...", "....#++++#....", ".....####.....", ".##........##.",
            ".##...##...##.", "......##......",
        ]
    case "system":
        (base, bright) = (0x5D58D8, 0x9690FF)
        rows = [
            ".....++.......", "...+++.....*..", "..+++.....***.", ".#+++......*..",
            ".#++..........", "#+++....*.....", "#++++.........", "#+++++........",
            "#++++++......+", ".#++++++++++++", ".#++++++++++#.", "..##+++++++#..",
            "....#######...", "..............",
        ]
    case "lid":
        (base, bright) = (0x365AB5, 0x42A8FC)
        rows = [
            "..............", "....**........", "....**........", "..*.**.*......",
            "..******......", "...****...++..", "....**...++#..", ".......+++....",
            "......++#.....", "....+++#......", "...++#........", ".+++#.........",
            "++++++++++++++", "#############.",
        ]
    case "blackout":
        (base, bright) = (0x404865, 0x99B6F5)
        rows = [
            "**............", "#**###########", "#+**+++++++++#", "#++**++++++++#",
            "#+++**+++++++#", "#++++**++++++#", "#+++++**+++++#", "#++++++**++++#",
            "#+++++++**+++#", "#########**###", "......##..**..", "......##...**.",
            "...########.**", "..............",
        ]
    case "settings":
        (base, bright) = (0x495577, 0x96A6D7)
        rows = [
            ".....####.....", "..##.#++#.##..", ".#++#++++#++#.", ".#++++++++++#.",
            "..#++####++#..", "##++#....#++##", "#+++#....#+++#", "#+++#....#+++#",
            "##++#....#++##", "..#++####++#..", ".#++++++++++#.", ".#++#++++#++#.",
            "..##.#++#.##..", ".....####.....",
        ]
    default: fatalError("Unknown pixel icon: \(name)")
    }
    let accent = name == "blackout" ? 0xFF3347 : 0xFF972B
    precondition(rows.count == 14 && rows.allSatisfy { $0.count == 14 })
    for (y, row) in rows.enumerated() {
        for (x, cell) in row.enumerated() where cell != "." {
            context.setFillColor(color(cell == "#" ? base : cell == "+" ? bright : accent))
            context.fill(CGRect(x: CGFloat(x + 1) * 1.5, y: CGFloat(y + 1) * 1.5, width: 1.5, height: 1.5))
        }
    }
}

let icons: [(String, () -> Void)] = [
    ("power", { power(active: true) }), ("agent", { agent(active: true) }),
    ("power-off", { power(active: false) }), ("agent-off", { agent(active: false) }),
    ("display", day), ("system", night), ("lid", lid), ("blackout", blackout), ("settings", settings),
]
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func export(_ icons: [(String, () -> Void)], to folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, render) in icons {
        context.clear(CGRect(x: 0, y: 0, width: 24, height: 24))
        render()
        guard let image = context.makeImage(),
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else {
            fputs("Could not render \(name).png\n", stderr)
            exit(1)
        }
        try data.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }
}

try export(icons, to: folder)
let flatIcons: [(String, (FlatStyle) -> Void)] = [
    ("power", flatPower), ("agent", flatAgent), ("display", flatDay), ("system", flatNight),
    ("lid", flatLid), ("blackout", flatBlackout), ("settings", flatSettings),
]
for style in FlatStyle.allCases {
    var renders: [(String, () -> Void)] = flatIcons.map { name, draw in (name, { draw(style) }) }
    if style == .codex {
        renders.append(
            (
                "agent-off",
                {
                    flatAgent(.codex)
                    erase(agentEyes())
                }
            ))
    }
    try export(renders, to: folder.appendingPathComponent(style.rawValue))
}
try export(flatIcons.map { name, _ in (name, { pixelArt(name) }) }, to: folder.appendingPathComponent("pixel"))
