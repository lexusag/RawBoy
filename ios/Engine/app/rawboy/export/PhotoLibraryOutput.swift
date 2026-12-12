import Foundation
import Photos
import UIKit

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
        // The album is a nicety: a failure to make it doesn't cost the photo, which still lands in the library.
        let album = fullAccess ? await albumNamed(naming.folder) : nil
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

    /** Photos refused an export, and the file was moved to [folder] (in the app's Documents, shown in Files) instead. */
    public struct Rescued: LocalizedError {
        public let message: String
        public let rescuedURL: URL
        public var errorDescription: String? { message }
    }

    /** Folder in the app's Documents where files Photos refused are kept (visible in Files: both apps share Documents). */
    public static let rescueFolderName = "Not saved to Photos"

    /**
     * Like [save], for exports (Pro, Auto) where the file is minutes of work: when Photos refuses it (no access, disk full)
     * the file is moved into Documents/"Not saved to Photos" instead of being deleted, and [Rescued] is thrown with a
     * message saying where it is. If even the move fails, the original error is thrown and the file stays where it was.
     */
    @discardableResult
    public static func saveKeepingFile(_ file: URL, naming: OutputNaming = OutputNaming()) async throws -> String? {
        do {
            return try await save(file, naming: naming, keepOnFailure: true)
        } catch {
            guard let kept = rescue(file) else { throw error }
            let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "RawBoy"
            // "iPhone" or "iPad", as Files names the device's own storage.
            let device = await MainActor.run { UIDevice.current.model }
            throw Rescued(message: "Photos did not take it (\(error.localizedDescription)). Kept in Files › On My \(device) › \(app) › \(rescueFolderName)",
                          rescuedURL: kept)
        }
    }

    /** Moves [file] into Documents/[rescueFolderName] (a taken name gets -001, -002...); nil when that fails. */
    private static func rescue(_ file: URL) -> URL? {
        let fm = FileManager.default
        guard let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let folder = documents.appendingPathComponent(rescueFolderName, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let stem = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension
            var target = folder.appendingPathComponent(file.lastPathComponent)
            var n = 0
            while fm.fileExists(atPath: target.path) {
                n += 1
                target = folder.appendingPathComponent(String(format: "%@-%03d", stem, n)).appendingPathExtension(ext)
            }
            // The temporary folder and Documents are on one volume, so this is a rename, not a copy.
            try fm.moveItem(at: file, to: target)
            return target
        } catch {
            return nil
        }
    }

    /** The album called [name], created on first use; nil when it can't be made. */
    private static func albumNamed(_ name: String) async -> PHAssetCollection? {
        if let found = find(name) { return found }
        guard let id = await albums.create(name) else { return nil }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private static let albums = AlbumMaker()

    /**
     * Makes albums one at a time: two first saves at once both found no "RawBoy" album and each created one. A save
     * arriving while the album is being made waits for that one (by local identifier).
     */
    private actor AlbumMaker {
        private var pending: [String: Task<String?, Never>] = [:]

        func create(_ name: String) async -> String? {
            if let task = pending[name] { return await task.value }
            let task = Task<String?, Never> {
                if let found = PhotoLibraryOutput.find(name) { return found.localIdentifier }
                var id: String?
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                            .placeholderForCreatedAssetCollection.localIdentifier
                    }
                } catch {
                    return nil
                }
                return id
            }
            pending[name] = task
            let id = await task.value
            pending[name] = nil
            return id
        }
    }

    private static func find(_ name: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }
}
