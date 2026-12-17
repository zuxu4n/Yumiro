import Foundation
import ImageIO

/// What a saved copy keeps of the opened photo's details: when it was taken, the camera and lens, and their settings.
/// Only the ones listed here are read, so where it was taken, the owner's name and serial numbers never reach the copy.
struct PhotoDetails: @unchecked Sendable {   // `kept` is never changed once it's read
    private static let exifKeys = [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
                                   kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized,
                                   kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifOffsetTimeDigitized,
                                   kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel, kCGImagePropertyExifLensSpecification,
                                   kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings,
                                   kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm]
    private static let tiffKeys = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel]

    private var kept: CGMutableImageMetadata?
    /// When the photo was taken, nil if its file doesn't say.
    private(set) var taken: Date?

    /// Reads them from a photo's file; nothing is kept if it has none.
    init(_ data: Data) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        if let all = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            let some = CGImageMetadataCreateMutable()
            for (group, keys) in [(kCGImagePropertyExifDictionary, Self.exifKeys), (kCGImagePropertyTIFFDictionary, Self.tiffKeys)] {
                for key in keys {
                    guard let tag = CGImageMetadataCopyTagMatchingImageProperty(all, group, key),
                          let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag) else { continue }
                    // The tag itself, not its value: numbers handed over as values lose everything after the point.
                    if CGImageMetadataSetTagWithPath(some, nil, "\(prefix):\(name)" as CFString, tag) { kept = some }
                }
            }
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        taken = Self.date(exif[kCGImagePropertyExifDateTimeOriginal] as? String, offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String)
            ?? Self.date(exif[kCGImagePropertyExifDateTimeDigitized] as? String, offset: exif[kCGImagePropertyExifOffsetTimeDigitized] as? String)
    }

    /// A date as cameras write it. Without its time zone it's taken to be in this phone's.
    private static func date(_ s: String?, offset: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        if let offset {
            f.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
            if let d = f.date(from: s + offset) { return d }
        }
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: s)
    }

    /// `picture` (a finished JPEG or PNG) with these details written in. The picture itself is copied as it is, not compressed
    /// again, and keeps its own size, orientation and colours. If the details can't be written it comes back unchanged.
    func added(to picture: Data) -> Data {
        let out = NSMutableData()
        guard let kept, let src = CGImageSourceCreateWithData(picture as CFData, nil), let type = CGImageSourceGetType(src),
              let dst = CGImageDestinationCreateWithData(out, type, 1, nil) else { return picture }
        let options = [kCGImageDestinationMetadata: kept, kCGImageDestinationMergeMetadata: true] as [CFString: Any]
        return CGImageDestinationCopyImageSource(dst, src, options as CFDictionary, nil) ? out as Data : picture
    }
}
