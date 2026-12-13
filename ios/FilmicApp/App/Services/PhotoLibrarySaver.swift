import Foundation
import Photos

public enum PhotoSaveError: Error, LocalizedError {
    case permissionDenied
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Photos library add permission was denied. Enable it in Settings > Privacy > Photos."
        case .saveFailed(let msg):
            return "Could not save photo to Apple Photos: \(msg)"
        }
    }
}

/// Saves graded full-resolution JPEG/HEIF exports non-destructively as new assets in Apple Photos,
/// leaving the user's original RAW/DNG/ProRAW asset completely untouched.
enum PhotoLibrarySaver {
    static func saveImageData(_ data: Data, filename: String) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.permissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                request.addResource(with: .photo, data: data, options: options)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: PhotoSaveError.saveFailed(error?.localizedDescription ?? "Unknown Photos error")
                    )
                }
            })
        }
    }

    static func saveVideo(at fileURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.permissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: PhotoSaveError.saveFailed(error?.localizedDescription ?? "Unknown video save error")
                    )
                }
            })
        }
    }

    /// Saves a native Apple Live Photo (graded still JPEG + paired HEVC `.mov` sharing the same
    /// QuickTime Content Identifier & `MakerApple["17"]` UUID and `still-image-time` metadata track).
    static func saveLivePhoto(
        stillJPEGData: Data,
        pairedVideoURL: URL,
        stillFilename: String,
        videoFilename: String
    ) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.permissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()

                let photoOptions = PHAssetResourceCreationOptions()
                photoOptions.originalFilename = stillFilename
                request.addResource(with: .photo, data: stillJPEGData, options: photoOptions)

                let videoOptions = PHAssetResourceCreationOptions()
                videoOptions.originalFilename = videoFilename
                videoOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: pairedVideoURL, options: videoOptions)
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: PhotoSaveError.saveFailed(error?.localizedDescription ?? "Unknown Live Photo save error")
                    )
                }
            })
        }
    }
}
