import Foundation
import Metal

public enum CubeLUTError: Error, LocalizedError {
    case fileReadFailed(URL)
    case missingLutSize(URL)
    case invalidEntryCount(expected: Int, actual: Int, url: URL)
    case metalTextureCreationFailed

    public var errorDescription: String? {
        switch self {
        case .fileReadFailed(let url):
            return "Could not read .cube LUT at \(url.lastPathComponent)"
        case .missingLutSize(let url):
            return "Missing LUT_3D_SIZE header in \(url.lastPathComponent)"
        case .invalidEntryCount(let expected, let actual, let url):
            return "LUT \(url.lastPathComponent) has \(actual) triplets; expected \(expected)"
        case .metalTextureCreationFailed:
            return "Failed to allocate 3D MTLTexture for LUT"
        }
    }
}

/// Fast parser and Metal 3D texture uploader for Adobe `.cube` 3D LUTs.
public final class CubeLUTLoader: @unchecked Sendable {
    public struct ParsedLUT: Sendable {
        public let size: Int
        public let domainMin: SIMD3<Float>
        public let domainMax: SIMD3<Float>
        /// Packed RGBA16F (Float16) values, length = size^3 * 4, R fastest, then G, then B.
        public let rgba16FData: [UInt16]
    }

    private let device: MTLDevice
    private var cache: [URL: MTLTexture] = [:]
    private let lock = NSLock()

    public init(device: MTLDevice) {
        self.device = device
    }

    /// Loads (or retrieves from cache) a 3D `rgba16Float` Metal texture for the `.cube` file.
    public func loadTexture(from url: URL) throws -> MTLTexture {
        lock.lock()
        if let existing = cache[url] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let parsed = try Self.parse(url: url)
        let texture = try makeTexture(from: parsed)

        lock.lock()
        cache[url] = texture
        lock.unlock()
        return texture
    }

    public func makeTexture(from parsed: ParsedLUT) throws -> MTLTexture {
        let n = parsed.size
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = n
        desc.height = n
        desc.depth = n
        desc.usage = [.shaderRead]
        #if os(macOS)
        desc.storageMode = .managed
        #else
        desc.storageMode = .shared
        #endif

        guard let texture = device.makeTexture(descriptor: desc) else {
            throw CubeLUTError.metalTextureCreationFailed
        }

        let bytesPerRow = n * 4 * MemoryLayout<UInt16>.size
        let bytesPerImage = bytesPerRow * n
        parsed.rgba16FData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, n, n, n),
                mipmapLevel: 0,
                slice: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerImage
            )
        }
        return texture
    }

    /// Creates an identity 3D LUT texture (useful for unit tests and fallbacks).
    public func makeIdentityTexture(size n: Int = 17) throws -> MTLTexture {
        var data = [UInt16]()
        data.reserveCapacity(n * n * n * 4)
        let denom = Float(max(1, n - 1))
        let oneHalf = Float16(1.0).bitPattern
        for b in 0..<n {
            let bf = Float(b) / denom
            for g in 0..<n {
                let gf = Float(g) / denom
                for r in 0..<n {
                    let rf = Float(r) / denom
                    data.append(Float16(rf).bitPattern)
                    data.append(Float16(gf).bitPattern)
                    data.append(Float16(bf).bitPattern)
                    data.append(oneHalf)
                }
            }
        }
        let parsed = ParsedLUT(
            size: n,
            domainMin: SIMD3<Float>(0, 0, 0),
            domainMax: SIMD3<Float>(1, 1, 1),
            rgba16FData: data
        )
        return try makeTexture(from: parsed)
    }

    /// Parses an Adobe `.cube` file into packed Float16 RGBA data using fast UTF-8 scanning.
    public static func parse(url: URL) throws -> ParsedLUT {
        guard let fileData = try? Data(contentsOf: url) else {
            throw CubeLUTError.fileReadFailed(url)
        }

        var size: Int?
        var domainMin = SIMD3<Float>(0, 0, 0)
        var domainMax = SIMD3<Float>(1, 1, 1)
        var rgba16: [UInt16] = []
        let oneHalf = Float16(1.0).bitPattern

        fileData.withUnsafeBytes { rawBuffer in
            guard let startPtr = rawBuffer.bindMemory(to: CChar.self).baseAddress else { return }
            let totalLen = rawBuffer.count
            var idx = 0

            while idx < totalLen {
                // Skip leading spaces/tabs/CR/LF
                while idx < totalLen && (startPtr[idx] == 32 || startPtr[idx] == 9 || startPtr[idx] == 13 || startPtr[idx] == 10) {
                    idx += 1
                }
                if idx >= totalLen { break }

                // Find end of line
                let lineStart = idx
                while idx < totalLen && startPtr[idx] != 10 && startPtr[idx] != 13 {
                    idx += 1
                }
                let lineLen = idx - lineStart
                if lineLen == 0 { continue }

                let firstChar = startPtr[lineStart]
                if firstChar == 35 { // '#'
                    continue
                }

                // Check numeric triplet fast-path: digit, '-', '+', or '.'
                if (firstChar >= 48 && firstChar <= 57) || firstChar == 45 || firstChar == 43 || firstChar == 46 {
                    var cursor = UnsafeMutablePointer<CChar>(mutating: startPtr.advanced(by: lineStart))
                    var endPtr: UnsafeMutablePointer<CChar>? = nil
                    let r = strtof(cursor, &endPtr)
                    guard let p1 = endPtr, p1 != cursor else { continue }
                    cursor = p1
                    let g = strtof(cursor, &endPtr)
                    guard let p2 = endPtr, p2 != cursor else { continue }
                    cursor = p2
                    let b = strtof(cursor, &endPtr)
                    guard let p3 = endPtr, p3 != cursor else { continue }

                    rgba16.append(Float16(r).bitPattern)
                    rgba16.append(Float16(g).bitPattern)
                    rgba16.append(Float16(b).bitPattern)
                    rgba16.append(oneHalf)
                } else {
                    let lineData = Data(bytes: startPtr.advanced(by: lineStart), count: lineLen)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    guard let keyword = parts.first?.uppercased() else { continue }
                    if keyword == "LUT_3D_SIZE", parts.count >= 2, let n = Int(parts[1]) {
                        size = n
                        rgba16.reserveCapacity(n * n * n * 4)
                    } else if keyword == "DOMAIN_MIN", parts.count >= 4,
                              let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                        domainMin = SIMD3<Float>(x, y, z)
                    } else if keyword == "DOMAIN_MAX", parts.count >= 4,
                              let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                        domainMax = SIMD3<Float>(x, y, z)
                    }
                }
            }
        }

        guard let n = size else {
            throw CubeLUTError.missingLutSize(url)
        }
        let expected = n * n * n
        let actual = rgba16.count / 4
        guard actual == expected else {
            throw CubeLUTError.invalidEntryCount(expected: expected, actual: actual, url: url)
        }
        return ParsedLUT(size: n, domainMin: domainMin, domainMax: domainMax, rgba16FData: rgba16)
    }
}
