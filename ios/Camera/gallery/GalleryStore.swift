import AVFoundation
import Combine
import CoreLocation
import Foundation
import ImageIO
import Photos
import UIKit

/** Structured EXIF and file details shown in the gallery's info sheet. */
struct GalleryExif: Sendable {
    let fileName: String
    let formatBadge: String
    let capturedAt: Date?
    let dimensions: String?
    let fileSize: String?
    let camera: String?
    let lens: String?
    let exposure: String?
    let duration: String?
    let location: String?
}

/**
 * Loads, pairs, caches, shares, and deletes RawBoy Camera's photos and videos from Photos
 * (`RawBoy Camera` and `RawBoy Camera RAW` albums). Falls back to an in-session preview list
 * when the user granted add-only Photos access.
 */
@MainActor
final class GalleryStore: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var items: [GalleryItemGroup] = []
    @Published private(set) var hasLibraryReadAccess: Bool = false
    @Published private(set) var loading: Bool = false

    private var assetsById: [String: PHAsset] = [:]
    private var sessionItems: [GalleryItemGroup] = []
    private var sessionImages: [String: UIImage] = [:]
    private var sessionImageOrder: [String] = []
    /** In-session pictures kept (add-only Photos access): about 24 x 12 MB at 2048 px. */
    private static let maxSessionImages = 24
    private let imageManager = PHCachingImageManager()
    private var observerRegistered = false
    private var refreshTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    /** Bumped by every refresh and startup load, so an older scan never overwrites newer results. */
    private var scanGeneration = 0
    /** True while the library changed (or a shot was saved) with nobody looking: refresh on becoming visible. */
    private var stale = false
    /** Original file names per asset: `PHAssetResource.assetResources` is slow, and names never change. */
    private var filenameCache: [String: AssetNames] = [:]

    /** An asset's file name, and its RAW alternate's when it holds a RAW+JPEG pair. */
    struct AssetNames: Sendable {
        let main: String
        let rawAlternate: String?
    }

    /** Set by the gallery screen. While false, saves and library changes only mark the list stale. */
    var isVisible = false {
        didSet {
            guard isVisible, !oldValue else { return }
            if stale { refresh() }
        }
    }

    override init() {
        super.init()
        try? FileManager.default.removeItem(at: Self.shareDirectory)
        updateAccessAndRegister()
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    /** Checks Photos read access and registers the change observer once authorized. */
    private func updateAccessAndRegister() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let readable = status == .authorized || status == .limited
        hasLibraryReadAccess = readable
        if readable && !observerRegistered {
            PHPhotoLibrary.shared().register(self)
            observerRegistered = true
        }
    }

    /** Re-queries RawBoy Camera's Photos albums and updates [items]. */
    func refresh() {
        updateAccessAndRegister()
        guard hasLibraryReadAccess else {
            items = sessionItems
            return
        }
        refreshTask?.cancel()
        debounceTask?.cancel()
        stale = false
        scanGeneration += 1
        let generation = scanGeneration
        loading = items.isEmpty
        let albumName = Edition.album
        let rawAlbumName = Edition.rawAlbum
        let suffix = Edition.jpegSuffix
        let names = filenameCache
        refreshTask = Task {
            // The detached scan doesn't inherit cancellation: forward it so a superseded scan stops early.
            let scan = Task.detached(priority: .userInitiated) {
                Self.fetchAlbumItems(albumName: albumName, rawAlbumName: rawAlbumName, jpegSuffix: suffix, knownNames: names)
            }
            let fetched = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            if Task.isCancelled || generation != self.scanGeneration { return }
            self.filenameCache.merge(fetched.names) { _, new in new }
            self.assetsById = fetched.assets
            self.items = fetched.groups
            self.loading = false
        }
    }

    /** Coalesces bursts of library changes (a shot saves a JPEG and a DNG) into one refresh. */
    private func scheduleRefresh() {
        guard isVisible else {
            stale = true
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            self?.refresh()
        }
    }

    /** Loads the newest item's thumbnail at app launch so the shutter thumbnail isn't blank. */
    func loadStartupThumbnail() async -> UIImage? {
        updateAccessAndRegister()
        guard hasLibraryReadAccess else { return nil }
        let albumName = Edition.album
        let rawAlbumName = Edition.rawAlbum
        let suffix = Edition.jpegSuffix
        let generation = scanGeneration
        let names = filenameCache
        let fetched = await Task.detached(priority: .utility) {
            Self.fetchAlbumItems(albumName: albumName, rawAlbumName: rawAlbumName, jpegSuffix: suffix, knownNames: names)
        }.value
        filenameCache.merge(fetched.names) { _, new in new }
        // A refresh that started meanwhile is newer: keep its results.
        if generation == scanGeneration {
            self.assetsById = fetched.assets
            self.items = fetched.groups
        }
        guard let newest = fetched.groups.first, let asset = fetched.assets[newest.primary.id] else { return nil }
        return await Self.requestSingleThumbnail(for: asset, targetSize: CGSize(width: 160, height: 160))
    }

    /**
     * Records a newly saved photo or video. With full/limited Photos access this refreshes from Photos;
     * with add-only access it appends an in-session preview so the user can still review shots taken now.
     */
    func recordSaved(
        id: String?,
        displayName: String,
        preview: UIImage?,
        isRaw: Bool,
        isVideo: Bool,
        fileExtension: String,
        rawAlternate: String? = nil
    ) {
        updateAccessAndRegister()
        if hasLibraryReadAccess {
            scheduleRefresh()
            return
        }
        let key = id ?? UUID().uuidString
        if let preview {
            sessionImages[key] = preview
            sessionImageOrder.append(key)
            // Add-only access can't read Photos back, so these are the only pictures of the session: keep the newest
            // few (the saver hands over a 2048 px picture, not the full photo) and let the rest fall back to blank.
            while sessionImageOrder.count > Self.maxSessionImages {
                sessionImages[sessionImageOrder.removeFirst()] = nil
            }
        }
        let entry = GalleryRawEntry(
            id: key,
            displayName: displayName,
            dateAddedSeconds: Date().timeIntervalSince1970,
            isRaw: isRaw,
            isVideo: isVideo,
            fileExtension: fileExtension,
            rawAlternate: rawAlternate
        )
        let rawList = sessionItems.flatMap { group -> [GalleryRawEntry] in
            if let r = group.raw, r.id != group.primary.id { return [group.primary, r] }
            return [group.primary]
        } + [entry]
        sessionItems = GalleryPairing.pair(rawList, jpegSuffix: Edition.jpegSuffix)
        // A RAW+JPEG pair shows its primary: the second picture of the same shot would halve what is kept.
        for group in sessionItems {
            if let raw = group.raw, raw.id != group.primary.id, sessionImages[group.primary.id] != nil {
                sessionImages[raw.id] = nil
                sessionImageOrder.removeAll { $0 == raw.id }
            }
        }
        items = sessionItems
    }

    /** Requests a cropped grid thumbnail for [item]. */
    @discardableResult
    func requestThumbnail(
        for item: GalleryItemGroup,
        targetSize: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) -> PHImageRequestID {
        guard let asset = assetsById[item.primary.id] else {
            completion(sessionImages[item.primary.id])
            return PHInvalidImageRequestID
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        return imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: opts
        ) { image, _ in
            DispatchQueue.main.async { completion(image) }
        }
    }

    /** Requests a full-resolution (or screen-fitted) image for the single-photo pager. */
    @discardableResult
    func requestFullImage(
        for item: GalleryItemGroup,
        targetSize: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) -> PHImageRequestID {
        guard let asset = assetsById[item.primary.id] else {
            completion(sessionImages[item.primary.id])
            return PHInvalidImageRequestID
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .exact
        opts.isNetworkAccessAllowed = true
        return imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: opts
        ) { image, _ in
            DispatchQueue.main.async { completion(image) }
        }
    }

    func cancelImageRequest(_ id: PHImageRequestID) {
        if id != PHInvalidImageRequestID {
            imageManager.cancelImageRequest(id)
        }
    }

    /** Loads an AVPlayerItem for inline video playback. */
    func loadPlayerItem(for item: GalleryItemGroup) async -> AVPlayerItem? {
        guard let asset = assetsById[item.primary.id], asset.mediaType == .video else { return nil }
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .automatic
            imageManager.requestPlayerItem(forVideo: asset, options: opts) { playerItem, _ in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: playerItem) }
            }
        }
    }

    /**
     * Exports one or more gallery items to temporary files for the system share sheet.
     * Passing `preferRaw: true` exports the paired DNG when available (so RawBoy Pro appears in Open In / Share).
     */
    func exportShareURLs(for targetItems: [GalleryItemGroup], preferRaw: Bool = false) async -> [URL] {
        // The last share's files go first. A folder per item, so two files of one name don't overwrite each other.
        try? FileManager.default.removeItem(at: Self.shareDirectory)
        var urls: [URL] = []
        for (index, item) in targetItems.enumerated() {
            let dir = Self.shareDirectory.appendingPathComponent("\(index)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let entry = (preferRaw ? item.raw : nil) ?? item.primary
            if let asset = assetsById[entry.id],
               let url = await Self.exportAsset(asset, fallbackName: entry.displayName, raw: entry.isRaw && item.rawInsidePrimary, into: dir) {
                urls.append(url)
            } else if let img = sessionImages[item.primary.id], let data = img.jpegData(compressionQuality: 0.95) {
                // The in-session picture is a JPEG whatever the entry is (add-only access: a raw's entry has a .dng name).
                let stem = (item.primary.displayName as NSString).deletingPathExtension
                let url = dir.appendingPathComponent((stem.isEmpty ? "photo" : stem) + ".jpg")
                try? FileManager.default.removeItem(at: url)
                if (try? data.write(to: url)) != nil { urls.append(url) }
            }
        }
        return urls
    }

    /** Where files for the share sheet are written; emptied at launch and before each share. */
    private static var shareDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gallery-share", isDirectory: true)
    }

    /** Deletes one or more items (both JPEG and DNG when paired). iOS shows its native confirmation dialog. */
    func delete(items targetItems: [GalleryItemGroup]) async throws {
        if !hasLibraryReadAccess {
            let dropIds = Set(targetItems.map(\.id))
            sessionItems.removeAll { dropIds.contains($0.id) }
            let dropImages = Set(targetItems.flatMap(\.allIds))
            for id in dropImages { sessionImages.removeValue(forKey: id) }
            sessionImageOrder.removeAll { dropImages.contains($0) }
            items = sessionItems
            return
        }
        let assets = targetItems.flatMap(\.allIds).compactMap { assetsById[$0] }
        guard !assets.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
        refresh()
    }

    /** Reads EXIF and file metadata for the info sheet. */
    func loadExif(for item: GalleryItemGroup) async -> GalleryExif {
        let badge = GalleryPairing.badge(for: item)
        guard let asset = assetsById[item.primary.id] else {
            return GalleryExif(
                fileName: item.primary.displayName,
                formatBadge: badge,
                capturedAt: Date(timeIntervalSince1970: item.dateAddedSeconds),
                dimensions: nil,
                fileSize: nil,
                camera: nil,
                lens: nil,
                exposure: nil,
                duration: item.kind == .video ? GalleryPairing.formatDuration(item.primary.durationSeconds) : nil,
                location: nil
            )
        }
        let rawAsset = item.raw.flatMap { assetsById[$0.id] }
        return await Task.detached(priority: .userInitiated) {
            Self.readExif(asset: asset, rawAsset: rawAsset, fileName: item.primary.displayName, badge: badge)
        }.value
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.scheduleRefresh()
        }
    }

    // MARK: - Background PhotoKit helpers

    private nonisolated static func fetchAlbumItems(
        albumName: String,
        rawAlbumName: String,
        jpegSuffix: String,
        knownNames: [String: AssetNames]
    ) -> (groups: [GalleryItemGroup], assets: [String: PHAsset], names: [String: AssetNames]) {
        var entries: [GalleryRawEntry] = []
        var assets: [String: PHAsset] = [:]
        var names: [String: AssetNames] = [:]

        func collect(from title: String, assumeRaw: Bool) {
            let albumOpts = PHFetchOptions()
            albumOpts.predicate = NSPredicate(format: "title = %@", title)
            guard let collection = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: albumOpts).firstObject else {
                return
            }
            let fetchOpts = PHFetchOptions()
            fetchOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let result = PHAsset.fetchAssets(in: collection, options: fetchOpts)
            result.enumerateObjects { asset, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                if assets[asset.localIdentifier] != nil { return }
                assets[asset.localIdentifier] = asset
                let known: AssetNames
                if let cached = knownNames[asset.localIdentifier] {
                    known = cached
                } else {
                    let resources = PHAssetResource.assetResources(for: asset)
                    let preferredResource = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .alternatePhoto }) ?? resources.first
                    // A photo with a RAW alternate: RawBoy's one-asset RAW+JPEG (or the system camera's).
                    let alternate = resources.first(where: { $0.type == .alternatePhoto && $0.originalFilename.lowercased().hasSuffix(".dng") })
                    known = AssetNames(main: preferredResource?.originalFilename ?? asset.localIdentifier,
                                       rawAlternate: preferredResource?.type == .photo ? alternate?.originalFilename : nil)
                }
                names[asset.localIdentifier] = known
                let filename = known.main
                let ext = (filename as NSString).pathExtension.lowercased()
                let isVideo = asset.mediaType == .video
                let isRaw = !isVideo && (assumeRaw || ext == "dng")
                let ts = (asset.creationDate ?? asset.modificationDate ?? Date.distantPast).timeIntervalSince1970
                entries.append(GalleryRawEntry(
                    id: asset.localIdentifier,
                    displayName: filename,
                    dateAddedSeconds: ts,
                    isRaw: isRaw,
                    isVideo: isVideo,
                    fileExtension: ext.isEmpty ? (isVideo ? "mov" : (isRaw ? "dng" : "jpg")) : ext,
                    durationSeconds: isVideo ? asset.duration : 0,
                    rawAlternate: isVideo || isRaw ? nil : known.rawAlternate
                ))
            }
        }

        collect(from: albumName, assumeRaw: false)
        collect(from: rawAlbumName, assumeRaw: true)
        let groups = GalleryPairing.pair(entries, jpegSuffix: jpegSuffix)
        return (groups, assets, names)
    }

    private nonisolated static func requestSingleThumbnail(for asset: PHAsset, targetSize: CGSize) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: opts
            ) { image, _ in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: image) }
            }
        }
    }

    /** Writes [asset]'s original file into [dir]; [raw]: its RAW alternate (the DNG of a one-asset RAW+JPEG). */
    private nonisolated static func exportAsset(_ asset: PHAsset, fallbackName: String, raw: Bool = false, into dir: URL) async -> URL? {
        let resources = PHAssetResource.assetResources(for: asset)
        let wanted = raw ? resources.first(where: { $0.type == .alternatePhoto }) : nil
        guard let resource = wanted ?? resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto }) ?? resources.first else {
            return nil
        }
        let name = resource.originalFilename.isEmpty ? fallbackName : resource.originalFilename
        let target = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        return await withCheckedContinuation { continuation in
            let opts = PHAssetResourceRequestOptions()
            opts.isNetworkAccessAllowed = true
            PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: opts) { error in
                // What was written before the failure is not the photo.
                if error != nil { try? FileManager.default.removeItem(at: target) }
                continuation.resume(returning: error == nil ? target : nil)
            }
        }
    }

    private nonisolated static func readExif(
        asset: PHAsset,
        rawAsset: PHAsset?,
        fileName: String,
        badge: String
    ) -> GalleryExif {
        let dims = asset.pixelWidth > 0 && asset.pixelHeight > 0 ? "\(asset.pixelWidth) × \(asset.pixelHeight)" : nil
        let sizeText = formatFileSize(primary: asset, raw: rawAsset)
        let locText = asset.location.map { loc in
            String(format: "%.5f, %.5f", loc.coordinate.latitude, loc.coordinate.longitude)
        }
        if asset.mediaType == .video {
            return GalleryExif(
                fileName: fileName,
                formatBadge: badge,
                capturedAt: asset.creationDate,
                dimensions: dims,
                fileSize: sizeText,
                camera: nil,
                lens: nil,
                exposure: nil,
                duration: GalleryPairing.formatDuration(asset.duration),
                location: locText
            )
        }

        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.deliveryMode = .fastFormat
        var props: [CFString: Any] = [:]
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
            guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let dict = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return }
            props = dict
        }

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]

        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let camera: String? = {
            if let model, !model.isEmpty {
                if let make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) {
                    return "\(make) \(model)"
                }
                return model
            }
            return make
        }()
        let lens = (exif?[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        var expParts: [String] = []
        if let focal35 = exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double, focal35 > 0 {
            expParts.append("\(Int(focal35.rounded())) mm")
        } else if let focal = exif?[kCGImagePropertyExifFocalLength] as? Double, focal > 0 {
            expParts.append(String(format: "%.1f mm", focal))
        }
        if let fNumber = exif?[kCGImagePropertyExifFNumber] as? Double, fNumber > 0 {
            expParts.append(String(format: "f/%.1f", fNumber))
        }
        if let shutter = exif?[kCGImagePropertyExifExposureTime] as? Double, shutter > 0 {
            if shutter >= 1.0 {
                expParts.append(String(format: "%.1f s", shutter))
            } else {
                let denom = max(1, Int((1.0 / shutter).rounded()))
                expParts.append("1/\(denom) s")
            }
        }
        if let isoList = exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let iso = isoList.first?.intValue, iso > 0 {
            expParts.append("ISO \(iso)")
        }

        return GalleryExif(
            fileName: fileName,
            formatBadge: badge,
            capturedAt: asset.creationDate,
            dimensions: dims,
            fileSize: sizeText,
            camera: camera,
            lens: lens,
            exposure: expParts.isEmpty ? nil : expParts.joined(separator: " · "),
            duration: nil,
            location: locText
        )
    }

    private nonisolated static func formatFileSize(primary: PHAsset, raw: PHAsset?) -> String? {
        func bytes(of asset: PHAsset, alternate: Bool = false) -> Int64? {
            let resources = PHAssetResource.assetResources(for: asset)
            let res = alternate ? resources.first(where: { $0.type == .alternatePhoto })
                : resources.first(where: { $0.type != .alternatePhoto }) ?? resources.first
            guard let res, let size = res.value(forKey: "fileSize") as? Int64, size > 0 else { return nil }
            return size
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        guard let primaryBytes = bytes(of: primary) else { return nil }
        let primaryText = formatter.string(fromByteCount: primaryBytes)
        if let raw, let rawBytes = bytes(of: raw, alternate: raw.localIdentifier == primary.localIdentifier) {
            return "\(primaryText) + \(formatter.string(fromByteCount: rawBytes)) RAW"
        }
        return primaryText
    }
}
