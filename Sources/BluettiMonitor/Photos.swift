// Official product photos, fetched on demand from BLUETTI's own web shops and
// cached in ~/Library/Caches/BluettiMonitor. They are BLUETTI's images, so they
// are not shipped with the app. The photo URL is read from the shop's product
// JSON, so it survives image updates.

import AppKit
import Foundation

private let US = "www.bluettipower.com"
private let EU = "www.bluettipower.eu"

/// model: (shop host, product handle, index of a clean shot in product.images)
private let productPages: [String: (String, String, Int)] = [
    "AC2A": (US, "ac2a", 0),
    "AC2P": (EU, "ac2p-portable-power-station", 0),
    "AC50B": (US, "ac50b", 0),
    "AC60": (US, "ac60", 0),
    "AC60P": (EU, "ac60p", 0),
    "AC70": (US, "ac70", 0),
    "AC70P": (US, "bluetti-ac70p", 0),
    "AC180": (US, "ac180", 0),
    "AC180T": (US, "ac180t", 0),
    "AC180P": (US, "ac180p", 0),
    "AC200L": (US, "ac200l-portable-power-station", 0),
    "AC200PL": (US, "ac200p-l", 0),
    "AC300": (US, "bluetti-ac300-b300", 0),
    "AC500": (US, "ac500-inverter-5000w-b300-or-b300s-required-ac500-cms", 0),
    "AP300": (US, "apex-300-home-battery-backup", 3),
    "EB3A": (US, "bluetti-eb3a-portable-power-station", 0),
    "EL10": (US, "elite-10-mini-portable-power-station", 1),
    "EL30V2": (US, "elite-30-v2-portable-power-station", 1),
    "EL100V2": (US, "elite-100-v2-portable-power-station", 1),
    "EP500": (US, "ep500-2000w-5100wh-solar-generator", 1),
    "EP500P": (US, "bluetti-ep500pro-home-battery-backup", 0),
    "EP800": (US, "bluetti-ep800-b500-home-battery-backup", 0),
    "Handsfree 1": (US, "handsfree1-portable-backpack-power", 0),
]

private let maxAge: TimeInterval = 30 * 24 * 3600

enum Photos {
    static func available(for model: String) -> Bool { productPages[model] != nil }

    private static func cacheURL(_ model: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BluettiMonitor", isDirectory: true)
        let name = model.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "_", options: .regularExpression)
        return dir.appendingPathComponent("\(name).v2.png")
    }

    /// A local image for `model`, downloading it once. nil if there is none.
    static func photo(for model: String) async -> NSImage? {
        guard let page = productPages[model] else { return nil }
        let url = cacheURL(model)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, Date().timeIntervalSince(modified) < maxAge, let image = NSImage(contentsOf: url) {
            return image
        }
        do {
            let png = clearBackground(try await download(page))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            return NSImage(data: png)
        } catch {
            NSLog("Bluetti Monitor: no product photo for %@: %@", model, error.localizedDescription)
            return modified != nil ? NSImage(contentsOf: url) : nil // a stale photo beats none
        }
    }

    private static func fetch(_ url: URL, accept: String) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("bluetti-monitor-macos", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BLEError("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) for \(url.absoluteString)")
        }
        return data
    }

    private struct ProductJSON: Decodable {
        struct Product: Decodable { let images: [Image] }
        struct Image: Decodable { let src: String }
        let product: Product
    }

    private static func download(_ page: (String, String, Int)) async throws -> Data {
        let (host, handle, index) = page
        let json = try await fetch(URL(string: "https://\(host)/products/\(handle).json")!, accept: "application/json")
        let images = try JSONDecoder().decode(ProductJSON.self, from: json).product.images
        guard let src = (images.indices.contains(index) ? images[index] : images.first)?.src else {
            throw BLEError("no product image")
        }
        // The CDN converts WebP sources to PNG/JPEG when asked.
        guard let url = URL(string: src + (src.contains("?") ? "&" : "?") + "width=256") else { throw BLEError("bad image URL") }
        return try await fetch(url, accept: "image/png,image/jpeg")
    }

    /// A few shop photos are JPEGs on plain white. Makes that white transparent
    /// by flood-filling from the borders, so white parts of the product stay.
    /// Returns PNG data, or the input unchanged if the corners are not light.
    static func clearBackground(_ data: Data) -> Data {
        guard let source = NSBitmapImageRep(data: data)?.cgImage else { return data }
        let w = source.width, h = source.height
        // The context owns the pixel buffer, so `px` stays valid while it lives.
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = ctx.data else { return data }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)

        let light = 236, soft = 190
        func isLight(_ k: Int) -> Bool {
            let i = k * 4
            return px[i + 3] > 0 && Int(px[i]) >= light && Int(px[i + 1]) >= light && Int(px[i + 2]) >= light
        }
        guard [0, w - 1, (h - 1) * w, h * w - 1].allSatisfy(isLight) else { return data }

        var cleared = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        func visit(_ x: Int, _ y: Int) {
            let k = y * w + x
            if !cleared[k] && isLight(k) {
                cleared[k] = true
                stack.append(k)
            }
        }
        for x in 0..<w { visit(x, 0); visit(x, h - 1) }
        for y in 0..<h { visit(0, y); visit(w - 1, y) }
        while let k = stack.popLast() {
            let x = k % w, y = k / w
            px[k * 4] = 0; px[k * 4 + 1] = 0; px[k * 4 + 2] = 0; px[k * 4 + 3] = 0
            if x > 0 { visit(x - 1, y) }
            if x < w - 1 { visit(x + 1, y) }
            if y > 0 { visit(x, y - 1) }
            if y < h - 1 { visit(x, y + 1) }
        }
        // Anti-alias: fade light pixels that touch the cleared background.
        for y in 0..<h {
            for x in 0..<w {
                let k = y * w + x
                if cleared[k] { continue }
                let touches = (x > 0 && cleared[k - 1]) || (x < w - 1 && cleared[k + 1])
                    || (y > 0 && cleared[k - w]) || (y < h - 1 && cleared[k + w])
                let i = k * 4
                let low = Int(min(px[i], px[i + 1], px[i + 2]))
                if touches && low > soft {
                    let f = Double(255 - low) / Double(255 - soft) // premultiplied: scale all channels
                    for c in 0..<4 { px[i + c] = UInt8(Double(px[i + c]) * f) }
                }
            }
        }
        guard let out = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else { return data }
        return png
    }
}
