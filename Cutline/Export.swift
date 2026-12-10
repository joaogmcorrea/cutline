// File › Export… (⌥⌘E): the design as a PDF, an SVG or a PNG, to use in other apps. All the artboards, the active one,
// or only the selection (cropped to its box). A PDF with several artboards has one page each; an SVG or a PNG of several
// artboards is one file each, with the artboard's name at the end. PDF and PNG are drawn like the print
// (`Printing.render`: the PDF in the document's CMYK, the PNG in the canvas's colors, in sRGB); the SVG is written here,
// as vectors in mm, with the canvas's colors. The cut-only lines (0 pt strokes, which don't print) can go on top, thin,
// in their color, as in the Finder's Quick Look (PagePreview.swift). Registration marks (and the print bleed with them)
// only when the document has them and the option is on.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf, svg, png

    var id: Self { self }
    var type: UTType {
        switch self {
        case .pdf: .pdf
        case .svg: .svg
        case .png: .png
        }
    }
    var title: String { rawValue.uppercased() }
}

nonisolated enum ExportScope: String, CaseIterable, Identifiable, Sendable {
    case allArtboards, activeArtboard, selection
    var id: Self { self }
}

/// What File › Export… writes. The choices the panel remembers are in the app's defaults (`exportFormat`…).
struct ExportOptions {
    var format = ExportFormat.pdf
    var scope = ExportScope.allArtboards
    /// The 0 pt strokes that only cut, drawn `cutLineWidth` mm wide in their color.
    var cutLines = true
    /// The Print & Cut marks (and the bleed), on documents that have them.
    var marks = false
    /// PNG only.
    var pixelsPerInch = 300
    var transparent = false

    static let resolutions = [72, 150, 300, 600]
    static let cutLineWidth = 0.25
    /// A PNG side never goes past this (in pixels): a big artboard at 600 ppi gets a lower resolution.
    static let maxPixelSide = 16_384.0
}

enum Exporter {
    /// One page (PDF), or one file (SVG, PNG): a box on the canvas, in mm, and what goes into it.
    struct Page {
        /// The artboard's name, for the file of each artboard (nil: a single file, or the selection).
        var name: String?
        var rect: CGRect
        /// The artboard whose marks go in (nil for the selection).
        var artboard: Artboard?
        /// Only these objects (the selection); nil = everything on the page.
        var only: Set<UUID>?
    }

    enum Failure: LocalizedError {
        case nothing
        case unwritable
        var errorDescription: String? {
            switch self {
            case .nothing: String(localized: "There’s nothing to export.")
            case .unwritable: String(localized: "The file couldn’t be written.")
            }
        }
    }

    static func pages(_ doc: Document, _ options: ExportOptions) -> [Page] {
        switch options.scope {
        case .allArtboards:
            let several = doc.artboards.count > 1
            return doc.artboards.enumerated().map { i, a in Page(name: several ? a.title(i) : nil, rect: a.rect, artboard: a) }
        case .activeArtboard:
            return [Page(name: nil, rect: doc.activeArtboard.rect, artboard: doc.activeArtboard)]
        case .selection:
            let chosen = doc.selectedObjects.filter { doc.visible($0) && !$0.emptyText }
            guard let box = chosen.map(reach).reduce(nil, { ($0 ?? $1).union($1) }), box.width > 0 || box.height > 0 else { return [] }
            // At least 1 mm each way: a straight line still has a page.
            return [Page(name: nil, rect: box.insetBy(dx: min(0, box.width - 1) / 2, dy: min(0, box.height - 1) / 2),
                         artboard: nil, only: Set(chosen.map(\.id)))]
        }
    }

    /// The object's outline box with its stroke (and, for a cut-only line, the drawn cut line).
    private static func reach(_ object: CanvasObject) -> CGRect {
        let width = object.strokeWidth / Printing.pointsPerMM
        let out = switch object.style.alignment {
        case .center: width / 2
        case .inside: 0.0
        case .outside: width
        }
        let box = object.shapePath.cgPath.boundingBoxOfPath
        return box.insetBy(dx: -max(out, ExportOptions.cutLineWidth / 2), dy: -max(out, ExportOptions.cutLineWidth / 2))
    }

    /// Writes the export to `url` (and, for several SVG or PNG pages, the files beside it with the artboard's name at the
    /// end). Returns the files written.
    @discardableResult
    static func write(_ doc: Document, _ options: ExportOptions, to url: URL) throws -> [URL] {
        let pages = pages(doc, options)
        guard !pages.isEmpty else { throw Failure.nothing }
        if options.format == .pdf {
            guard let data = pdf(doc, pages, options) else { throw Failure.unwritable }
            try data.write(to: url, options: .atomic)
            return [url]
        }
        var written: [URL] = []
        for page in pages {
            let target = page.name.map { name in
                let base = url.deletingPathExtension().lastPathComponent + " - " + name.replacingOccurrences(of: "/", with: "-")
                return url.deletingLastPathComponent().appendingPathComponent(base).appendingPathExtension(url.pathExtension)
            } ?? url
            let data: Data?
            switch options.format {
            case .svg: data = svg(doc, page, options).data(using: .utf8)
            case .png: data = png(doc, page, options)
            case .pdf: data = nil
            }
            guard let data else { throw Failure.unwritable }
            try data.write(to: target, options: .atomic)
            written.append(target)
        }
        return written
    }

    // MARK: PDF and PNG (as the print)

    /// The marks and the bleed of a page, when they go in.
    private static func marksAndBleed(_ doc: Document, _ page: Page, _ options: ExportOptions, screen: Bool) -> (marks: Bool, sheets: [SheetFrame], bleed: [PrintBleed.Piece]) {
        guard options.marks, doc.marks, let artboard = page.artboard else { return (false, [], []) }
        let bleed = PrintBleed.pieces(for: doc, on: artboard, pixelsPerMM: PrintBleed.printPixelsPerMM, colors: screen ? .screen : .print)
        return (true, [doc.sheetFrame(artboard)], bleed)
    }

    /// Draws a page in a context in points with y down whose origin is the page's top-left corner.
    private static func draw(_ doc: Document, _ page: Page, _ options: ExportOptions, in cg: CGContext, screen: Bool) {
        let k = Printing.pointsPerMM
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: CGRect(x: 0, y: 0, width: page.rect.width * k, height: page.rect.height * k))
        cg.translateBy(x: -page.rect.minX * k, y: -page.rect.minY * k)
        let extras = marksAndBleed(doc, page, options, screen: screen)
        Printing.render(doc, in: cg, marks: extras.marks, sheets: extras.sheets, bleed: extras.bleed, screenColors: screen, only: page.only)
        guard options.cutLines else { return }
        cg.scaleBy(x: k, y: k)
        cg.setLineWidth(ExportOptions.cutLineWidth)
        cg.setRenderingIntent(doc.colors.intent)
        for object in cutOnly(doc, page) {
            cg.addPath(object.shapePath.cgPath)
            cg.setStrokeColor(screen ? doc.colors.screen(object.strokeColor) : doc.colors.printColor(object.strokeColor))
            cg.strokePath()
        }
    }

    /// The visible 0 pt strokes that cut, on the page.
    private static func cutOnly(_ doc: Document, _ page: Page) -> [CanvasObject] {
        doc.objectsInOrder.filter { o in
            doc.visible(o) && o.goesToCutter && o.strokeWidth == 0 && (page.only?.contains(o.id) ?? true)
                && o.shapePath.cgPath.boundingBoxOfPath.insetBy(dx: -1, dy: -1).intersects(page.rect)
        }
    }

    static func pdf(_ doc: Document, _ pages: [Page], _ options: ExportOptions) -> Data? {
        let k = Printing.pointsPerMM
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let cg = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for page in pages {
            var media = CGRect(x: 0, y: 0, width: page.rect.width * k, height: page.rect.height * k)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary
            cg.beginPDFPage(info)
            cg.translateBy(x: 0, y: media.height)
            cg.scaleBy(x: 1, y: -1)
            draw(doc, page, options, in: cg, screen: false)
            cg.endPDFPage()
        }
        cg.closePDF()
        return data as Data
    }

    /// The resolution a page gets (the chosen one, or less for a page too big for it).
    static func pixelsPerInch(_ page: Page, _ options: ExportOptions) -> Double {
        let side = max(page.rect.width, page.rect.height) / 25.4
        return min(Double(options.pixelsPerInch), ExportOptions.maxPixelSide / max(side, 0.001))
    }

    static func png(_ doc: Document, _ page: Page, _ options: ExportOptions) -> Data? {
        let ppi = pixelsPerInch(page, options)
        let width = max(1, Int((page.rect.width / 25.4 * ppi).rounded())), height = max(1, Int((page.rect.height / 25.4 * ppi).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        if !options.transparent {
            cg.setFillColor(.white)
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        cg.interpolationQuality = .high
        // y down, in points (Printing.render works in points).
        cg.translateBy(x: 0, y: Double(height))
        let scale = ppi / 72
        cg.scaleBy(x: scale, y: -scale)
        draw(doc, page, options, in: cg, screen: true)
        guard let image = cg.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // The resolution goes into the file, so other apps open it at its real size.
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: ppi, kCGImagePropertyDPIHeight: ppi] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: SVG

    static func svg(_ doc: Document, _ page: Page, _ options: ExportOptions) -> String {
        var writer = SVGWriter(doc: doc)
        let r = page.rect
        for run in doc.layerRuns {
            let objects = run.objects.filter { o in
                (page.only?.contains(o.id) ?? true) && reach(o).intersects(r)
            }
            guard !objects.isEmpty else { continue }
            let layer = run.layer
            if layer.isPlain {
                writer.body += "<g>\n"
            } else {
                // A layer with opacity or a blending mode mixes as a group, like the PDF's transparency group.
                var style = "isolation:isolate"
                if (layer.blend ?? .normal) != .normal { style += ";mix-blend-mode:\((layer.blend ?? .normal).css)" }
                writer.body += "<g opacity=\"\(SVGWriter.number(layer.alpha))\" style=\"\(style)\">\n"
            }
            for object in objects { writer.add(object) }
            writer.body += "</g>\n"
        }
        let extras = marksAndBleed(doc, page, ExportOptions(marks: options.marks), screen: true)
        if extras.marks, let sheet = extras.sheets.first {
            // The bleed is a bitmap band in the print: here it goes as one image under the marks.
            writer.addBleed(extras.bleed, in: r)
            var rects = doc.marksConfig.rectangles(on: sheet)
            if let check = doc.marksConfig.scaleCheck(on: sheet) { rects += check.rectangles.map { $0.applying(check.toCanvas) } }
            writer.body += "<g id=\"registration-marks\" fill=\"#000000\">\n"
            for rect in rects {
                writer.body += "<rect x=\"\(SVGWriter.number(rect.minX))\" y=\"\(SVGWriter.number(rect.minY))\" width=\"\(SVGWriter.number(rect.width))\" height=\"\(SVGWriter.number(rect.height))\"/>\n"
            }
            writer.body += "</g>\n"
        }
        if options.cutLines {
            let lines = cutOnly(doc, page)
            if !lines.isEmpty {
                writer.body += "<g id=\"cut-lines\" fill=\"none\" stroke-width=\"\(SVGWriter.number(ExportOptions.cutLineWidth))\">\n"
                for object in lines {
                    writer.body += "<path d=\"\(SVGWriter.pathData(object.shapePath.cgPath))\" stroke=\"\(writer.hex(object.strokeColor))\"/>\n"
                }
                writer.body += "</g>\n"
            }
        }
        let n = SVGWriter.number
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        text += "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" version=\"1.1\" "
        text += "width=\"\(n(r.width))mm\" height=\"\(n(r.height))mm\" viewBox=\"\(n(r.minX)) \(n(r.minY)) \(n(r.width)) \(n(r.height))\">\n"
        if !writer.defs.isEmpty { text += "<defs>\n" + writer.defs + "</defs>\n" }
        // Only what is on the page shows (an object half off it is cut at its edge, as in the PDF and the PNG).
        text += "<clipPath id=\"page\"><rect x=\"\(n(r.minX))\" y=\"\(n(r.minY))\" width=\"\(n(r.width))\" height=\"\(n(r.height))\"/></clipPath>\n"
        text += "<g clip-path=\"url(#page)\">\n" + writer.body + "</g>\n</svg>\n"
        return text
    }
}

/// Writes the objects as SVG elements in page mm (the canvas's coordinates: y down), with the canvas's colors in sRGB.
private struct SVGWriter {
    let doc: Document
    var defs = ""
    var body = ""
    private var nextID = 0

    init(doc: Document) { self.doc = doc }

    private mutating func id(_ prefix: String) -> String {
        nextID += 1
        return "\(prefix)\(nextID)"
    }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.3f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    static func pathData(_ path: CGPath) -> String {
        var parts: [String] = []
        let n = number
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: parts.append("M\(n(p[0].x)) \(n(p[0].y))")
            case .addLineToPoint: parts.append("L\(n(p[0].x)) \(n(p[0].y))")
            case .addQuadCurveToPoint: parts.append("Q\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y))")
            case .addCurveToPoint: parts.append("C\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y)) \(n(p[2].x)) \(n(p[2].y))")
            case .closeSubpath: parts.append("Z")
            @unknown default: break
            }
        }
        return parts.joined(separator: " ")
    }

    /// The canvas's color of a CMYK, as sRGB "#rrggbb".
    func hex(_ color: CMYK) -> String { Self.hex(doc.colors.screen(color)) }

    static func hex(_ color: CGColor) -> String {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB).flatMap { color.converted(to: $0, intent: .relativeColorimetric, options: nil) }
        let c = srgb?.components ?? [0, 0, 0, 1]
        let v = (0..<3).map { i in Int((min(max(Double(c.count > i ? c[i] : 0), 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", v[0], v[1], v[2])
    }

    static func matrix(_ t: CGAffineTransform) -> String {
        "matrix(\([t.a, t.b, t.c, t.d, t.tx, t.ty].map { number($0) }.joined(separator: " ")))"
    }

    mutating func add(_ object: CanvasObject) {
        let outline = object.shapePath.cgPath
        let d = Self.pathData(outline)
        guard !d.isEmpty else { return }
        if let fill = object.fill {
            if let gradient = object.gradient {
                let gradientID = addGradient(gradient.sorted, of: object, outline: outline)
                body += "<path d=\"\(d)\" fill=\"url(#\(gradientID))\" fill-rule=\"evenodd\"/>\n"
            } else {
                body += "<path d=\"\(d)\" fill=\"\(hex(fill))\" fill-rule=\"evenodd\"/>\n"
            }
        }
        if let image = object.image, let cgImage = doc.image(image.key) { addImage(cgImage, key: image.key, of: object, outline: outline, d: d) }
        if object.strokeWidth > 0 { addStroke(object, outline: outline, d: d) }
    }

    /// The gradient as an SVG gradient over the outline's box (before the object's rotation, turned with it), with the
    /// colors sampled along it: the canvas mixes the stops in CMYK, an SVG viewer in RGB.
    private mutating func addGradient(_ gradient: GradientFill, of object: CanvasObject, outline: CGPath) -> String {
        let gradientID = id("gradient")
        var box = outline.boundingBoxOfPath
        var transform = ""
        if object.rotation != 0 {
            var back = object.rotationTransform.inverted()
            box = outline.copy(using: &back)?.boundingBoxOfPath ?? object.frame.standardized
            transform = " gradientTransform=\"\(Self.matrix(object.rotationTransform))\""
        }
        let g = gradient.geometry(in: box)
        let n = Self.number
        let samples = 16
        var stops = ""
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let c = gradient.color(at: t)
            stops += "<stop offset=\"\(n(t))\" stop-color=\"\(hex(CMYK(c: c.c.rounded(), m: c.m.rounded(), y: c.y.rounded(), k: c.k.rounded())))\"/>\n"
        }
        switch gradient.kind {
        case .linear:
            defs += "<linearGradient id=\"\(gradientID)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(n(g.start.x))\" y1=\"\(n(g.start.y))\" x2=\"\(n(g.end.x))\" y2=\"\(n(g.end.y))\"\(transform)>\n\(stops)</linearGradient>\n"
        case .radial:
            defs += "<radialGradient id=\"\(gradientID)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(n(g.start.x))\" cy=\"\(n(g.start.y))\" r=\"\(n(g.radius))\"\(transform)>\n\(stops)</radialGradient>\n"
        }
        return gradientID
    }

    /// The image (placed, repeated for Tile, with its opacity) drawn into a PNG over the outline's box and clipped by the
    /// outline, at about the image's own resolution (4 to 24 pixels per mm, at most 4096 pixels a side).
    private mutating func addImage(_ cgImage: CGImage, key: String, of object: CanvasObject, outline: CGPath, d: String) {
        guard let placement = object.image else { return }
        let box = outline.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return }
        let pixels = doc.pixelSize(key, of: cgImage)
        let pixelToPage = placement.transform.cg.concatenating(object.frameToPage)
        let mmPerPixel = sqrt(abs(pixelToPage.a * pixelToPage.d - pixelToPage.b * pixelToPage.c)) * (pixels.width / max(Double(cgImage.width), 1))
        var ppm = min(max(1 / max(mmPerPixel, 0.0001), 4), 24)
        ppm = min(ppm, 4096 / max(box.width, box.height))
        let width = max(1, Int((box.width * ppm).rounded(.up))), height = max(1, Int((box.height * ppm).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        cg.interpolationQuality = .high
        cg.translateBy(x: 0, y: Double(height))
        cg.scaleBy(x: Double(width) / box.width, y: -Double(height) / box.height)
        cg.translateBy(x: -box.minX, y: -box.minY)
        cg.addPath(outline)
        cg.clip(using: .evenOdd)
        ImageFillDrawing.draw(cgImage, pixels: pixels, pixelToPage: pixelToPage, fitting: object.imageFit, in: cg)
        guard let drawn = cg.makeImage() else { return }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, drawn, nil)
        guard CGImageDestinationFinalize(destination) else { return }
        let clipID = id("clip")
        defs += "<clipPath id=\"\(clipID)\"><path d=\"\(d)\" clip-rule=\"evenodd\"/></clipPath>\n"
        let n = Self.number
        body += "<image x=\"\(n(box.minX))\" y=\"\(n(box.minY))\" width=\"\(n(box.width))\" height=\"\(n(box.height))\" preserveAspectRatio=\"none\" clip-path=\"url(#\(clipID))\" xlink:href=\"data:image/png;base64,\((data as Data).base64EncodedString())\"/>\n"
    }

    /// The stroke with its width, cap, join, dashes and alignment (inside: twice as wide, clipped by the outline;
    /// outside: twice as wide, masked out of it), as `Printing.render` draws it.
    private mutating func addStroke(_ object: CanvasObject, outline: CGPath, d: String) {
        let e = object.style
        var width = object.strokeWidth / Printing.pointsPerMM
        if e.alignment != .center { width *= 2 }
        let n = Self.number
        var attributes = "fill=\"none\" stroke=\"\(hex(object.strokeColor))\" stroke-width=\"\(n(width))\""
        attributes += " stroke-linecap=\"\(e.cap.svg)\" stroke-linejoin=\"\(e.join.svg)\" stroke-miterlimit=\"\(n(e.miterLimit))\""
        if let dashes = e.line.defaultValue { attributes += " stroke-dasharray=\"\(dashes.map { n($0) }.joined(separator: " "))\"" }
        switch e.alignment {
        case .center:
            body += "<path d=\"\(d)\" \(attributes)/>\n"
        case .inside:
            let clipID = id("clip")
            defs += "<clipPath id=\"\(clipID)\"><path d=\"\(d)\" clip-rule=\"evenodd\"/></clipPath>\n"
            body += "<path d=\"\(d)\" \(attributes) clip-path=\"url(#\(clipID))\"/>\n"
        case .outside:
            let maskID = id("mask")
            let box = outline.boundingBoxOfPath.insetBy(dx: -(50 + width), dy: -(50 + width))
            defs += "<mask id=\"\(maskID)\" maskUnits=\"userSpaceOnUse\" x=\"\(n(box.minX))\" y=\"\(n(box.minY))\" width=\"\(n(box.width))\" height=\"\(n(box.height))\">"
                + "<rect x=\"\(n(box.minX))\" y=\"\(n(box.minY))\" width=\"\(n(box.width))\" height=\"\(n(box.height))\" fill=\"#ffffff\"/>"
                + "<path d=\"\(d)\" fill=\"#000000\" fill-rule=\"evenodd\"/></mask>\n"
            body += "<path d=\"\(d)\" \(attributes) mask=\"url(#\(maskID))\"/>\n"
        }
    }

    /// The print bleed's bands (bitmaps in mm) as one PNG over the page.
    mutating func addBleed(_ pieces: [PrintBleed.Piece], in page: CGRect) {
        guard !pieces.isEmpty else { return }
        let ppm = min(PrintBleed.printPixelsPerMM, 4096 / max(page.width, page.height))
        let width = max(1, Int((page.width * ppm).rounded())), height = max(1, Int((page.height * ppm).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        cg.translateBy(x: 0, y: Double(height))
        cg.scaleBy(x: ppm, y: -ppm)
        cg.translateBy(x: -page.minX, y: -page.minY)
        PrintBleed.draw(pieces, in: cg)
        guard let drawn = cg.makeImage() else { return }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, drawn, nil)
        guard CGImageDestinationFinalize(destination) else { return }
        let n = Self.number
        // Under everything else, as in the print.
        body = "<image id=\"print-bleed\" x=\"\(n(page.minX))\" y=\"\(n(page.minY))\" width=\"\(n(page.width))\" height=\"\(n(page.height))\" preserveAspectRatio=\"none\" xlink:href=\"data:image/png;base64,\((data as Data).base64EncodedString())\"/>\n" + body
    }
}

private extension LineCap {
    var svg: String {
        switch self {
        case .straight: "butt"
        case .rounded: "round"
        case .projected: "square"
        }
    }
}

private extension LineJoin {
    var svg: String {
        switch self {
        case .sharp: "miter"
        case .round: "round"
        case .bevel: "bevel"
        }
    }
}

private extension LayerBlend {
    /// The CSS name (`mix-blend-mode`).
    var css: String {
        switch self {
        case .normal: "normal"
        case .darken: "darken"
        case .multiply: "multiply"
        case .colorBurn: "color-burn"
        case .lighten: "lighten"
        case .screen: "screen"
        case .colorDodge: "color-dodge"
        case .overlay: "overlay"
        case .softLight: "soft-light"
        case .hardLight: "hard-light"
        case .difference: "difference"
        case .exclusion: "exclusion"
        case .hue: "hue"
        case .saturation: "saturation"
        case .color: "color"
        case .luminosity: "luminosity"
        }
    }
}

// MARK: The panel

/// The save panel's choices, remembered between exports (format, cut lines, resolution, background).
@Observable
final class ExportChoices {
    var format: ExportFormat {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "exportFormat"); onFormat?(format) }
    }
    var scope: ExportScope
    var cutLines: Bool {
        didSet { UserDefaults.standard.set(cutLines, forKey: "exportCutLines") }
    }
    var marks = false
    var pixelsPerInch: Int {
        didSet { UserDefaults.standard.set(pixelsPerInch, forKey: "exportResolution") }
    }
    var transparent: Bool {
        didSet { UserDefaults.standard.set(transparent, forKey: "exportTransparent") }
    }
    @ObservationIgnored var onFormat: ((ExportFormat) -> Void)?

    let hasSelection: Bool
    let hasMarks: Bool
    let artboardCount: Int

    /// `format` overrides the remembered one without remembering it (the tests' hidden copy shares the app's defaults).
    init(doc: Document, format chosen: ExportFormat? = nil) {
        let defaults = UserDefaults.standard
        format = chosen ?? defaults.string(forKey: "exportFormat").flatMap(ExportFormat.init) ?? .pdf
        cutLines = defaults.object(forKey: "exportCutLines") as? Bool ?? true
        let ppi = defaults.integer(forKey: "exportResolution")
        pixelsPerInch = ExportOptions.resolutions.contains(ppi) ? ppi : 300
        transparent = defaults.bool(forKey: "exportTransparent")
        hasSelection = !doc.selection.isEmpty
        hasMarks = doc.marks
        artboardCount = doc.artboards.count
        // With a selection, the selection (as Illustrator's "Selection" checkbox); else all the artboards.
        scope = hasSelection ? .selection : .allArtboards
    }

    var options: ExportOptions {
        ExportOptions(format: format, scope: scope, cutLines: cutLines, marks: hasMarks && marks && scope != .selection,
                      pixelsPerInch: pixelsPerInch, transparent: transparent)
    }
}

/// The save panel's accessory: format, what to export and the options. AppKit controls, not a SwiftUI view: the save
/// panel runs in another process and forwards the clicks to the accessory's window, and SwiftUI controls hosted there
/// didn't take them (1.9.0 and 1.9.1: nothing in the options could be changed).
final class ExportAccessoryView: NSView {
    private let choices: ExportChoices
    private let format = NSSegmentedControl()
    private let scope = NSPopUpButton()
    private let cutLines = NSButton(checkboxWithTitle: String(localized: "Include cut lines"), target: nil, action: nil)
    private let marks = NSButton(checkboxWithTitle: String(localized: "Registration marks"), target: nil, action: nil)
    private let resolution = NSPopUpButton()
    private let transparent = NSButton(checkboxWithTitle: String(localized: "Transparent background"), target: nil, action: nil)
    private var grid = NSGridView()
    /// Resolution and the background: only for a PNG.
    private var pngRows: [NSGridRow] = []

    init(choices: ExportChoices) {
        self.choices = choices
        super.init(frame: .zero)

        format.segmentCount = ExportFormat.allCases.count
        format.trackingMode = .selectOne
        for (i, f) in ExportFormat.allCases.enumerated() { format.setLabel(f.title, forSegment: i) }
        format.selectedSegment = ExportFormat.allCases.firstIndex(of: choices.format) ?? 0
        format.target = self
        format.action = #selector(formatChanged)

        var scopes: [(ExportScope, String)] = [(.allArtboards, choices.artboardCount > 1
            ? String(localized: "All Artboards") : String(localized: "Artboard"))]
        if choices.artboardCount > 1 { scopes.append((.activeArtboard, String(localized: "Active Artboard"))) }
        if choices.hasSelection { scopes.append((.selection, String(localized: "Selection"))) }
        for (value, title) in scopes {
            scope.addItem(withTitle: title)
            scope.lastItem?.representedObject = value.rawValue
        }
        if let i = scopes.firstIndex(where: { $0.0 == choices.scope }) { scope.selectItem(at: i) }
        scope.target = self
        scope.action = #selector(scopeChanged)

        cutLines.state = choices.cutLines ? .on : .off
        cutLines.target = self
        cutLines.action = #selector(cutLinesChanged)
        marks.state = choices.marks ? .on : .off
        marks.target = self
        marks.action = #selector(marksChanged)

        for ppi in ExportOptions.resolutions {
            resolution.addItem(withTitle: String(localized: "\(ppi) ppi"))
            resolution.lastItem?.tag = ppi
        }
        resolution.selectItem(withTag: choices.pixelsPerInch)
        resolution.target = self
        resolution.action = #selector(resolutionChanged)
        transparent.state = choices.transparent ? .on : .off
        transparent.target = self
        transparent.action = #selector(transparentChanged)

        let checks = NSStackView(views: choices.hasMarks ? [cutLines, marks] : [cutLines])
        checks.orientation = .vertical
        checks.alignment = .leading
        checks.spacing = 6
        let label = { (text: String) in NSTextField(labelWithString: text) }
        grid = NSGridView(views: [
            [label(String(localized: "Format:")), format],
            [label(String(localized: "Export:")), scope],
            [NSGridCell.emptyContentView, checks],
            [label(String(localized: "Resolution:")), resolution],
            [NSGridCell.emptyContentView, transparent],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        pngRows = [grid.row(at: 3), grid.row(at: 4)]
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            // The panel stretches the accessory to its own width: the options stay in the middle.
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The PNG rows and the marks' state; then the size, which the panel follows.
    private func update() {
        for row in pngRows { row.isHidden = choices.format != .png }
        marks.isEnabled = choices.scope != .selection
        layoutSubtreeIfNeeded()
        setFrameSize(fittingSize)
    }

    @objc private func formatChanged() {
        choices.format = ExportFormat.allCases[max(0, format.selectedSegment)]
        update()
    }

    @objc private func scopeChanged() {
        if let raw = scope.selectedItem?.representedObject as? String, let value = ExportScope(rawValue: raw) { choices.scope = value }
        update()
    }

    @objc private func cutLinesChanged() { choices.cutLines = cutLines.state == .on }
    @objc private func marksChanged() { choices.marks = marks.state == .on }
    @objc private func resolutionChanged() { choices.pixelsPerInch = resolution.selectedTag() }
    @objc private func transparentChanged() { choices.transparent = transparent.state == .on }

    #if DEBUG
    /// CUTLINE_TEST_EXPORT_PANEL (DebugHooks.swift): a mouse click, as events sent to the accessory's window, on a
    /// format's segment (`png`…) or a checkbox (`cut`, `transparent`). Pop-up buttons are left out: their menu would show.
    func clickForTest(_ what: String) {
        guard let nsWindow = window else { return NSLog("CUTLINE_TEST export panel: the accessory has no window") }
        let point: NSPoint
        if let f = ExportFormat(rawValue: what), let i = ExportFormat.allCases.firstIndex(of: f) {
            let box = format.convert(format.bounds, to: nil)
            let width = box.width / Double(format.segmentCount)
            point = NSPoint(x: box.minX + width * (Double(i) + 0.5), y: box.midY)
        } else {
            let button = what == "transparent" ? transparent : cutLines
            let box = button.convert(button.bounds, to: nil)
            point = NSPoint(x: box.minX + 8, y: box.midY)
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { continue }
            // In the queue: the control tracks the mouse in a loop of its own after the press, and takes the release from there.
            NSApp.postEvent(event, atStart: false)
        }
    }

    var stateForTest: String {
        "format=\(choices.format.rawValue) scope=\(choices.scope.rawValue) cut=\(choices.cutLines) ppi=\(choices.pixelsPerInch) "
            + "transparent=\(choices.transparent) pngRows=\(!(pngRows.first?.isHidden ?? true)) size=\(Int(frame.width))x\(Int(frame.height)) "
            + "window=\(window.map { "\(type(of: $0)) \($0.windowNumber) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-")"
    }
    #endif
}

extension Exporter {
    /// File › Export…: the save panel as a sheet on the window, then the files. `scope` starts the panel on it (the
    /// canvas's right click, Export Selection…); without it, the selection when there is one, else all the artboards.
    static func run(_ doc: Document, in nsWindow: NSWindow, scope: ExportScope? = nil) {
        guard nsWindow.attachedSheet == nil else { return }
        doc.finishText()
        let choices = ExportChoices(doc: doc)
        if let scope, scope != .selection || choices.hasSelection { choices.scope = scope }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [choices.format.type]
        panel.canSelectHiddenExtension = true
        panel.isExtensionHidden = false
        panel.nameFieldLabel = String(localized: "Export As:")
        panel.prompt = String(localized: "Export")
        panel.nameFieldStringValue = Printing.jobTitle(nsWindow)
        panel.accessoryView = ExportAccessoryView(choices: choices)
        choices.onFormat = { [weak panel] format in
            guard let panel else { return }
            panel.allowedContentTypes = [format.type]
            let name = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = name + "." + (format.type.preferredFilenameExtension ?? format.rawValue)
        }
        panel.beginSheetModal(for: nsWindow) { response in
            choices.onFormat = nil
            guard response == .OK, let url = panel.url else { return }
            export(doc, choices.options, to: url)
        }
    }

    /// Writes and tells how it went in the window's notice.
    static func export(_ doc: Document, _ options: ExportOptions, to url: URL) {
        do {
            let written = try write(doc, options, to: url)
            var notice = written.count == 1
                ? String(localized: "Exported to “\(written[0].lastPathComponent)”.")
                : String(localized: "Exported \(written.count) files to “\(url.deletingLastPathComponent().lastPathComponent)”.")
            if options.format == .png, let page = pages(doc, options).first, pixelsPerInch(page, options) < Double(options.pixelsPerInch) - 0.5 {
                notice += " " + String(localized: "The artboard was too big for \(options.pixelsPerInch) ppi: it went at \(Int(pixelsPerInch(page, options))) ppi.")
            }
            doc.notice = notice
        } catch {
            doc.notice = String(localized: "The export failed: \(error.localizedDescription)")
        }
    }
}
