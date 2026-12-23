// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Pure CoreGraphics visual detector for square/circular chat avatars in left and right gutters.
/// Supports non-face avatars (anime, pets, landscapes, dark silhouettes) across Light, Dark, and wallpaper chats.
enum ChatAvatarDetector {

    fileprivate struct RGB {
        let r: Int
        let g: Int
        let b: Int
    }

    fileprivate struct Component {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int
        let pixelCount: Int
        let quadCounts: (Int, Int, Int, Int)
    }

    fileprivate struct Candidate {
        let rect: CGRect
        let isLeft: Bool
        let aspect: CGFloat
        let fillRatio: CGFloat
        let minQuadFill: CGFloat
    }

    fileprivate struct Grid {
        let width: Int
        let height: Int
        let pixels: [UInt8]
        let minSide: Int
        let maxSide: Int
    }

    /// Detects chat avatar rectangles in top-down normalized `[0, 1]` coordinates.
    static func detectAvatars(in cgImage: CGImage) -> [CGRect] {
        guard !Task.isCancelled, let grid = makeDownscaledGrid(from: cgImage) else { return [] }
        let leftRaw = scanGutter(grid: grid, isLeft: true)
        guard !Task.isCancelled else { return [] }
        let rightRaw = scanGutter(grid: grid, isLeft: false)
        guard !Task.isCancelled else { return [] }
        let leftKept = applyColumnConsensus(leftRaw)
        let rightKept = applyColumnConsensus(rightRaw)
        return (leftKept + rightKept).map { expandAndClamp($0.rect, fraction: 0.03) }
    }
}

// MARK: - Downscaling & Gutter Scanning

private extension ChatAvatarDetector {

    static func makeDownscaledGrid(from cgImage: CGImage) -> Grid? {
        let srcW = cgImage.width, srcH = cgImage.height
        guard srcW >= 40, srcH >= 40 else { return nil }
        let targetW = min(320, srcW)
        let scale = CGFloat(targetW) / CGFloat(srcW)
        let targetH = max(1, Int((CGFloat(srcH) * scale).rounded()))
        guard targetH >= targetW / 4 else { return nil }

        var pixels = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        let minSide = max(14, Int((CGFloat(targetW) * 0.068).rounded()))
        let maxSide = max(minSide + 4, Int((CGFloat(targetW) * 0.155).rounded()))
        return Grid(width: targetW, height: targetH, pixels: pixels, minSide: minSide, maxSide: maxSide)
    }

    static func scanGutter(grid: Grid, isLeft: Bool) -> [Candidate] {
        let gutterW = max(grid.maxSide + 8, Int((CGFloat(grid.width) * 0.21).rounded()))
        let xStart = isLeft ? 0 : max(0, grid.width - gutterW)
        let xEnd = isLeft ? min(grid.width, gutterW) : grid.width
        let localW = xEnd - xStart
        guard localW > grid.minSide else { return [] }

        let mask = buildForegroundMask(grid: grid, xStart: xStart, xEnd: xEnd, isLeft: isLeft)
        guard !mask.isEmpty, !Task.isCancelled else { return [] }
        let components = extractComponents(mask: mask, width: localW, height: grid.height, isLeft: isLeft)
        return components.compactMap { validate(component: $0, grid: grid, xStart: xStart, localW: localW, isLeft: isLeft) }
    }

    static func buildForegroundMask(grid: Grid, xStart: Int, xEnd: Int, isLeft: Bool) -> [Bool] {
        let localW = xEnd - xStart
        let stripW = max(3, Int((CGFloat(grid.width) * 0.025).rounded()))
        let blockH = max(32, Int((CGFloat(grid.width) * 0.16).rounded()))
        var mask = [Bool](repeating: false, count: localW * grid.height)

        var y0 = 0
        while y0 < grid.height {
            if Task.isCancelled { return [] }
            let y1 = min(grid.height, y0 + blockH)
            let (bg, spread) = estimateBlockBackground(grid: grid, y0: y0, y1: y1, isLeft: isLeft, stripW: stripW)
            let solidBG = spread <= 18
            let distThreshold = solidBG ? max(28, Int((Double(spread) * 2.8).rounded())) : max(44, Int((Double(spread) * 1.9).rounded()))
            for y in y0..<y1 {
                let rowBase = y * localW
                for lx in 0..<localW {
                    let gx = xStart + lx
                    let p = pixelRGB(grid, x: gx, y: y)
                    let dist = abs(p.r - bg.r) + abs(p.g - bg.g) + abs(p.b - bg.b)
                    if solidBG {
                        mask[rowBase + lx] = dist > distThreshold
                    } else {
                        mask[rowBase + lx] = dist > distThreshold || sobelMagnitude(grid, x: gx, y: y) >= 42
                    }
                }
            }
            y0 = y1
        }
        return mask
    }

    static func estimateBlockBackground(
        grid: Grid,
        y0: Int,
        y1: Int,
        isLeft: Bool,
        stripW: Int
    ) -> (RGB, Int) {
        let sx0 = isLeft ? 0 : max(0, grid.width - stripW)
        let sx1 = isLeft ? min(grid.width, stripW) : grid.width
        var rs: [Int] = []; var gs: [Int] = []; var bs: [Int] = []
        let capacity = max(1, (y1 - y0) * (sx1 - sx0))
        rs.reserveCapacity(capacity); gs.reserveCapacity(capacity); bs.reserveCapacity(capacity)
        for y in stride(from: y0, to: y1, by: 2) {
            for x in sx0..<sx1 {
                let p = pixelRGB(grid, x: x, y: y)
                rs.append(p.r); gs.append(p.g); bs.append(p.b)
            }
        }
        guard !rs.isEmpty else { return (RGB(r: 255, g: 255, b: 255), 0) }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        let bg = RGB(r: rs[mid], g: gs[mid], b: bs[mid])
        var dists = rs.indices.map { abs(rs[$0] - bg.r) + abs(gs[$0] - bg.g) + abs(bs[$0] - bg.b) }
        dists.sort()
        let spread = dists[min(dists.count - 1, (dists.count * 3) / 4)]
        return (bg, spread)
    }

    static func pixelRGB(_ grid: Grid, x: Int, y: Int) -> RGB {
        let idx = (y * grid.width + x) * 4
        return RGB(r: Int(grid.pixels[idx]), g: Int(grid.pixels[idx + 1]), b: Int(grid.pixels[idx + 2]))
    }

    static func luminance(_ grid: Grid, x: Int, y: Int) -> Int {
        let p = pixelRGB(grid, x: x, y: y)
        return (p.r * 299 + p.g * 587 + p.b * 114) / 1000
    }

    static func sobelMagnitude(_ grid: Grid, x: Int, y: Int) -> Int {
        let x0 = max(0, x - 1), x1 = min(grid.width - 1, x + 1)
        let y0 = max(0, y - 1), y1 = min(grid.height - 1, y + 1)
        let gx = abs(luminance(grid, x: x1, y: y) - luminance(grid, x: x0, y: y))
        let gy = abs(luminance(grid, x: x, y: y1) - luminance(grid, x: x, y: y0))
        return gx + gy
    }
}

// MARK: - Component Extraction & Validation

private extension ChatAvatarDetector {

    static func extractComponents(mask: [Bool], width: Int, height: Int, isLeft: Bool) -> [Component] {
        var visited = [Bool](repeating: false, count: width * height)
        var queueX: [Int] = []; var queueY: [Int] = []
        var components: [Component] = []
        let innerEdgeX = isLeft ? width - 1 : 0

        for sy in 0..<height {
            if Task.isCancelled { return [] }
            for sx in 0..<width {
                let startIdx = sy * width + sx
                guard mask[startIdx], !visited[startIdx] else { continue }
                let comp = bfsComponent(
                    sx: sx, sy: sy, mask: mask, visited: &visited,
                    width: width, height: height, innerEdgeX: innerEdgeX,
                    queueX: &queueX, queueY: &queueY
                )
                if let comp { components.append(comp) }
            }
        }
        return components
    }

    static func bfsComponent(
        sx: Int, sy: Int,
        mask: [Bool],
        visited: inout [Bool],
        width: Int,
        height: Int,
        innerEdgeX: Int,
        queueX: inout [Int],
        queueY: inout [Int]
    ) -> Component? {
        queueX.removeAll(keepingCapacity: true)
        queueY.removeAll(keepingCapacity: true)
        visited[sy * width + sx] = true
        queueX.append(sx); queueY.append(sy)

        var minX = sx, maxX = sx, minY = sy, maxY = sy
        var head = 0, touchesInnerEdge = false
        while head < queueX.count {
            let x = queueX[head], y = queueY[head]; head += 1
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
            if x == innerEdgeX { touchesInnerEdge = true }
            tryPush(x - 1, y, mask, &visited, width, height, &queueX, &queueY)
            tryPush(x + 1, y, mask, &visited, width, height, &queueX, &queueY)
            tryPush(x, y - 1, mask, &visited, width, height, &queueX, &queueY)
            tryPush(x, y + 1, mask, &visited, width, height, &queueX, &queueY)
        }
        let bw = maxX - minX + 1, bh = maxY - minY + 1
        if touchesInnerEdge && (bw > width / 2 || bh > width) { return nil }

        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        var q0 = 0, q1 = 0, q2 = 0, q3 = 0
        for i in 0..<queueX.count {
            let x = queueX[i], y = queueY[i]
            if y <= midY { if x <= midX { q0 += 1 } else { q1 += 1 } }
            else { if x <= midX { q2 += 1 } else { q3 += 1 } }
        }
        return Component(minX: minX, minY: minY, maxX: maxX, maxY: maxY, pixelCount: queueX.count, quadCounts: (q0, q1, q2, q3))
    }

    static func tryPush(
        _ x: Int, _ y: Int,
        _ mask: [Bool],
        _ visited: inout [Bool],
        _ width: Int,
        _ height: Int,
        _ queueX: inout [Int],
        _ queueY: inout [Int]
    ) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        let idx = y * width + x
        guard mask[idx], !visited[idx] else { return }
        visited[idx] = true
        queueX.append(x); queueY.append(y)
    }

    static func validate(component c: Component, grid: Grid, xStart: Int, localW: Int, isLeft: Bool) -> Candidate? {
        let bw = c.maxX - c.minX + 1, bh = c.maxY - c.minY + 1
        guard bw >= grid.minSide, bw <= grid.maxSide, bh >= grid.minSide, bh <= grid.maxSide else { return nil }
        let aspect = CGFloat(bw) / CGFloat(bh)
        guard (0.80...1.25).contains(aspect) else { return nil }

        let w = CGFloat(grid.width), h = CGFloat(grid.height)
        let gx0 = xStart + c.minX, gx1 = xStart + c.maxX + 1
        let normMinX = CGFloat(gx0) / w, normMaxX = CGFloat(gx1) / w
        if isLeft {
            guard (0.008...0.088).contains(normMinX), normMaxX <= 0.21 else { return nil }
        } else {
            guard (0.912...0.992).contains(normMaxX), normMinX >= 0.79 else { return nil }
        }

        let fillRatio = CGFloat(c.pixelCount) / CGFloat(max(1, bw * bh))
        guard (0.58...1.0).contains(fillRatio) else { return nil }

        let qArea = max(1, CGFloat(bw * bh) * 0.25)
        let minQuadFill = min(
            CGFloat(c.quadCounts.0), CGFloat(c.quadCounts.1),
            CGFloat(c.quadCounts.2), CGFloat(c.quadCounts.3)
        ) / qArea
        guard minQuadFill >= 0.40 else { return nil }

        guard hasVisualSubstance(grid: grid, gx0: gx0, gy0: c.minY, bw: bw, bh: bh, isLeft: isLeft) else { return nil }

        let rect = CGRect(x: normMinX, y: CGFloat(c.minY) / h, width: CGFloat(bw) / w, height: CGFloat(bh) / h)
        return Candidate(rect: rect, isLeft: isLeft, aspect: aspect, fillRatio: fillRatio, minQuadFill: minQuadFill)
    }

    static func hasVisualSubstance(grid: Grid, gx0: Int, gy0: Int, bw: Int, bh: Int, isLeft: Bool) -> Bool {
        let insetX = max(1, bw / 6), insetY = max(1, bh / 6)
        var sum = 0.0, sumSq = 0.0, count = 0.0
        for y in (gy0 + insetY)..<max(gy0 + insetY + 1, gy0 + bh - insetY) {
            for x in (gx0 + insetX)..<max(gx0 + insetX + 1, gx0 + bw - insetX) {
                let lum = Double(luminance(grid, x: x, y: y))
                sum += lum; sumSq += lum * lum; count += 1
            }
        }
        if count > 0 {
            let mean = sum / count
            let stdDev = sqrt(max(0, sumSq / count - mean * mean))
            if stdDev >= 6.0 { return true }
        }
        let stripX = isLeft ? max(0, gx0 - 3) : min(grid.width - 1, gx0 + bw + 2)
        let bg = pixelRGB(grid, x: stripX, y: min(grid.height - 1, gy0 + bh / 2))
        let center = pixelRGB(grid, x: min(grid.width - 1, gx0 + bw / 2), y: min(grid.height - 1, gy0 + bh / 2))
        let borderContrast = abs(center.r - bg.r) + abs(center.g - bg.g) + abs(center.b - bg.b)
        return borderContrast >= 28
    }

    static func applyColumnConsensus(_ candidates: [Candidate]) -> [Candidate] {
        guard !candidates.isEmpty else { return [] }
        if candidates.count == 1 {
            return isStrictSingleAvatar(candidates[0]) ? [candidates[0]] : []
        }

        var bestCluster: [Candidate] = []
        for seed in candidates {
            let anchor = seed.isLeft ? seed.rect.minX : seed.rect.maxX
            let seedSize = max(seed.rect.width, 0.01)
            let cluster = candidates.filter { cand in
                let candAnchor = cand.isLeft ? cand.rect.minX : cand.rect.maxX
                return abs(candAnchor - anchor) <= 0.025 && abs(cand.rect.width - seedSize) / seedSize <= 0.24
            }
            if cluster.count > bestCluster.count { bestCluster = cluster }
        }
        if bestCluster.count >= 2 { return bestCluster }

        // Fall back to the highest-confidence isolated avatar when distractors exist in another column.
        let strict = candidates.filter(isStrictSingleAvatar)
        guard let bestSingle = strict.max(by: { singleAvatarScore($0) < singleAvatarScore($1) }) else {
            return []
        }
        return [bestSingle]
    }

    private static func isStrictSingleAvatar(_ candidate: Candidate) -> Bool {
        (0.85...1.18).contains(candidate.aspect)
            && (0.64...1.0).contains(candidate.fillRatio)
            && candidate.minQuadFill >= 0.48
    }

    private static func singleAvatarScore(_ candidate: Candidate) -> CGFloat {
        let aspectPenalty = abs(1.0 - candidate.aspect)
        return candidate.fillRatio + candidate.minQuadFill - aspectPenalty
    }

    static func expandAndClamp(_ rect: CGRect, fraction: CGFloat) -> CGRect {
        let expanded = rect.insetBy(dx: -rect.width * fraction, dy: -rect.height * fraction)
        let minX = min(1, max(0, expanded.minX))
        let minY = min(1, max(0, expanded.minY))
        let maxX = min(1, max(minX, expanded.maxX))
        let maxY = min(1, max(minY, expanded.maxY))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
