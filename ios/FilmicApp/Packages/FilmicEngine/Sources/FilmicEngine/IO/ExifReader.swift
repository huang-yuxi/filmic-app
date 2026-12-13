import Foundation
import ImageIO

/// Reads EXIF exposure properties and computes true scene EV100 matching `filmic/tone.py`.
public enum ExifReader {
    public static func read(from url: URL) -> (info: ExifExposureInfo, rawProperties: [CFString: Any]?) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return (.empty, nil)
        }
        return read(from: src)
    }

    public static func read(from data: Data) -> (info: ExifExposureInfo, rawProperties: [CFString: Any]?) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return (.empty, nil)
        }
        return read(from: src)
    }

    private static func read(from source: CGImageSource) -> (info: ExifExposureInfo, rawProperties: [CFString: Any]?) {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (.empty, nil)
        }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        var iso: Double?
        if let isoArray = exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = isoArray.first {
            iso = first.doubleValue
        } else if let isoNum = exif?[kCGImagePropertyExifISOSpeedRatings] as? NSNumber {
            iso = isoNum.doubleValue
        }

        let exposureTime = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let fNumber = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let lensModel = exif?[kCGImagePropertyExifLensModel] as? String
        let make = tiff?[kCGImagePropertyTIFFMake] as? String
        let model = tiff?[kCGImagePropertyTIFFModel] as? String

        var ev100: Double?
        if let iso, let exp = exposureTime, let fnum = fNumber, iso > 0, exp > 0, fnum > 0 {
            let computed = log2((fnum * fnum) / exp) - log2(iso / 100.0)
            ev100 = (computed * 100.0).rounded() / 100.0
        }

        let info = ExifExposureInfo(
            iso: iso,
            exposureTime: exposureTime,
            fNumber: fNumber,
            ev100: ev100,
            cameraMake: make,
            cameraModel: model,
            lensModel: lensModel
        )
        return (info, props)
    }
}
