import Foundation
import Photos

/**
 * Adds exported files to the Photos library, in an album named after OutputNaming.folder ("RawBoy"), keeping the
 * file name. The iOS counterpart of Android's MediaStoreOutput. With only add-only access (the user declined full
 * access) the photo still lands in the library, without the album.
 */
public enum PhotoLibraryOutput {
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /**
     * Moves [file] into Photos, as a video when [video] (the temporary file is deleted afterwards). Returns the created
     * asset's localIdentifier. With [keepOnFailure] the file stays where it is when Photos refuses it (no access, disk
     * full), so the caller can offer a retry; it is deleted only once Photos has it.
     */
    @discardableResult
    public static func save(_ file: URL, naming: OutputNaming = OutputNaming(), video: Bool = false,
                            keepOnFailure: Bool = false) async throws -> String? {
        var saved = false
        defer { if saved || !keepOnFailure { try? FileManager.default.removeItem(at: file) } }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        let fullAccess = status == .authorized || status == .limited
        if !fullAccess {
            var addOnly = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if addOnly == .notDetermined { addOnly = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
            guard addOnly == .authorized else { throw Failure(message: "RawBoy may not add photos (Settings › Privacy › Photos)") }
        }
        let album = fullAccess ? try await albumNamed(naming.folder) : nil
        var createdId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = file.lastPathComponent
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: video ? .video : .photo, fileURL: file, options: options)
            createdId = request.placeholderForCreatedAsset?.localIdentifier
            if let album, let placeholder = request.placeholderForCreatedAsset,
               let change = PHAssetCollectionChangeRequest(for: album) {
                change.addAssets([placeholder] as NSArray)
            }
        }
        saved = true
        return createdId
    }

    /** The album called [name], created on first use. */
    private static func albumNamed(_ name: String) async throws -> PHAssetCollection? {
        if let found = find(name) { return found }
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id else { return nil }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private static func find(_ name: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }
}
