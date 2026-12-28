import AVFoundation
import ImageIO
import Photos
import RawBoyEngine
import UIKit
import os

/** What is known of a photo's file without opening it: its size as it is turned, whether it says where it was shot, and when. */
struct PhotoFacts {
    let width: Int
    let height: Int
    let hasPlace: Bool
    let created: Date?
}

/** The gallery's side of the shots that stay in the app (`InAppLibrary`): reading them, deleting them, and their way into Photos. */
extension GalleryStore {
    private nonisolated static let log = Logger(subsystem: "app.rawboy", category: "InApp")

    /** A shot came into the app's own library. */
    func inAppChanged() { scheduleRefresh() }

    // MARK: - Reading

    /** Every shot, the videos with their length: it is measured once. */
    nonisolated static func inAppShots() async -> [InAppLibrary.Shot] {
        let library = InAppLibrary.shared
        var shots = library.shots()
        for i in shots.indices where shots[i].seconds == nil {
            guard let video = shots[i].video, let time = try? await AVURLAsset(url: video).load(.duration), time.isNumeric else { continue }
            shots[i].seconds = time.seconds
            library.setSeconds(shots[i].id, time.seconds)
        }
        return shots
    }

    func requestInApp(_ shot: InAppLibrary.Shot, targetSize: CGSize, fill: Bool, completion: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        let key = "\(shot.id)|\(shot.main.lastPathComponent)|\(Int(targetSize.width))x\(Int(targetSize.height))|\(fill)" as NSString
        if let cached = pairPictures.object(forKey: key) {
            completion(cached)
            return PHInvalidImageRequestID
        }
        return requestPicture({ await Self.picture(of: shot, targetSize: targetSize, fill: fill) }) { [weak self] image in
            // Thumbnails only, as for the pairs of Photos.
            if fill, let image { self?.pairPictures.setObject(image, forKey: key) }
            completion(image)
        }
    }

    nonisolated static func picture(of shot: InAppLibrary.Shot, targetSize: CGSize, fill: Bool) async -> UIImage? {
        if let video = shot.video {
            let maker = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            maker.appliesPreferredTrackTransform = true
            let side = max(targetSize.width, targetSize.height)
            // Covering a square takes more than its side of a long frame.
            maker.maximumSize = CGSize(width: side * (fill ? 2 : 1), height: side * (fill ? 2 : 1))
            return (try? await maker.image(at: .zero).image).map { UIImage(cgImage: TimelapseRender.asShown($0)) }
        }
        // Mapped: of a DNG only the picture inside it is read.
        guard let data = try? Data(contentsOf: shot.main, options: .mappedIfSafe) else { return nil }
        return shot.photo == nil ? rawPicture(data, targetSize: targetSize, fill: fill) : downsample(data, targetSize: targetSize, fill: fill)
    }

    /** The developed picture inside a DNG; without one, or with only a small one (Pure RAW), the system's own develop. */
    nonisolated static func rawPicture(_ data: Data, targetSize: CGSize, fill: Bool) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = size(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]) else { return nil }
        let side = GalleryResources.decodeLongSide(width: size.width, height: size.height, orientation: 1, target: targetSize, fill: fill)
        func picture(_ how: CFString) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [
                how: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ] as CFDictionary)
        }
        let inside = picture(kCGImageSourceCreateThumbnailFromImageIfAbsent)
        let enough = min(Int(side), max(size.width, size.height)) / 2
        if let inside, max(inside.width, inside.height) >= enough { return UIImage(cgImage: inside) }
        return (picture(kCGImageSourceCreateThumbnailFromImageAlways) ?? inside).map { UIImage(cgImage: $0) }
    }

    /** As the picture is turned. */
    private nonisolated static func size(_ props: [CFString: Any]) -> (width: Int, height: Int)? {
        guard let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { return nil }
        let turned = (5...8).contains((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        return turned ? (h, w) : (w, h)
    }

    private nonisolated static func properties(_ file: URL) -> [CFString: Any] {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }

    func facts(_ shot: InAppLibrary.Shot, raw: Bool) -> PhotoFacts? {
        guard let file = raw ? shot.raw : shot.photo ?? shot.video else { return nil }
        if let known = inAppFacts[file] { return known }
        if file == shot.video {
            // Its size is asked for nowhere.
            let facts = PhotoFacts(width: 0, height: 0, hasPlace: VideoLocationEraser.hasPlace(file), created: shot.date)
            inAppFacts[file] = facts
            return facts
        }
        let props = Self.properties(file)
        let size = Self.size(props) ?? (0, 0)
        let facts = PhotoFacts(width: size.width, height: size.height, hasPlace: props[kCGImagePropertyGPSDictionary] != nil, created: shot.date)
        inAppFacts[file] = facts
        return facts
    }

    nonisolated static func readExif(_ shot: InAppLibrary.Shot, badge: String, storedIn: String) async -> GalleryExif {
        func text(_ file: URL) -> String { ByteCountFormatter.string(fromByteCount: Int64(PhotoExporter.bytes(file)), countStyle: .file) }
        let name = shot.main.lastPathComponent
        var out: GalleryExif
        if let video = shot.video {
            let track = try? await AVURLAsset(url: video).loadTracks(withMediaType: .video).first
            let frame = try? await track?.load(.naturalSize)
            out = GalleryExif(fileName: name, formatBadge: badge, capturedAt: shot.date,
                              dimensions: frame.map { "\(Int(abs($0.width))) × \(Int(abs($0.height)))" }, fileSize: text(video), camera: nil, lens: nil,
                              exposure: nil, duration: GalleryPairing.formatDuration(shot.seconds ?? 0), location: nil)
        } else {
            let props = properties(shot.main)
            let size = shot.photo != nil && shot.raw != nil ? "\(text(shot.photo!)) + \(text(shot.raw!)) RAW" : text(shot.main)
            out = exif(props, fileName: name, badge: badge, created: shot.date, dims: self.size(props).map { "\($0.width) × \($0.height)" },
                       sizeText: size, locText: place(props))
        }
        out.storedIn = storedIn
        return out
    }

    private nonisolated static func place(_ props: [CFString: Any]) -> String? {
        guard let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any], let lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              let lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue else { return nil }
        return String(format: "%.5f, %.5f", gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -lat : lat,
                      gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -lon : lon)
    }

    // MARK: - What is kept in the app

    /** How much the app keeps for itself, for Settings. */
    struct InAppUse: Equatable, Sendable {
        struct Part: Equatable, Sendable {
            var count = 0
            var bytes: Int64 = 0
        }

        var photos = Part(), videos = Part(), timelapses = Part()
        /** Photos and videos Photos doesn't have. */
        var withoutCopy = 0
        var bytes: Int64 { photos.bytes + videos.bytes + timelapses.bytes }
        /** Timelapses have always been here: by themselves they are no reason to speak of it. */
        var isEmpty: Bool { photos.count + videos.count == 0 }
    }

    func inAppUse() async -> InAppUse {
        let only = items.filter(\.onlyInRawBoy).count
        return await Task.detached(priority: .userInitiated) {
            var use = InAppUse()
            for shot in InAppLibrary.shared.shots() {
                let part = shot.video == nil ? \InAppUse.photos : \.videos
                use[keyPath: part].count += 1
                use[keyPath: part].bytes += shot.bytes
            }
            for timelapse in TimelapseStore.list() {
                use.timelapses.count += 1
                use.timelapses.bytes += TimelapseStore.bytes(of: timelapse.id)
            }
            use.withoutCopy = only
            return use
        }.value
    }

    /** Deletes the shots for good, with their edits and marks. */
    func deleteInApp(_ items: [GalleryItemGroup]) throws {
        for item in items {
            if let shot = InAppLibrary.shared.shot(item.id) { try InAppLibrary.shared.delete(shot) }
            for raw in [true, false] { editing.store.forget(.photo(item.id, raw: raw)) }
            if marks[item] != nil { mark(item, nil) }
        }
    }

    /** The question before deleting [items]; nil when only Photos' own is needed. */
    func deleteQuestion(_ items: [GalleryItemGroup]) -> (title: String, text: String)? {
        let inApp = items.filter(\.inApp)
        guard !inApp.isEmpty else { return nil }
        let videos = inApp.filter { $0.kind == .video }.count
        let title = inApp.count == 1 ? tr(videos == 1 ? "Delete the video?" : "Delete the photo?")
            : videos == 0 ? tr("Delete photos: %s?", inApp.count) : videos == inApp.count ? tr("Delete videos: %s?", inApp.count)
            : tr("Delete photos and videos: %s?", inApp.count)
        let only = inApp.filter(\.onlyInRawBoy).count
        let text: String
        if only == inApp.count {
            text = only == 1 ? tr("It is only in RawBoy and can't be restored.") : tr("They are only in RawBoy and can't be restored.")
        } else if only > 0 {
            text = tr("%s of them are only in RawBoy and can't be restored. Copies in Photos stay.", only)
        } else if hasLibraryReadAccess {
            text = tr("The copy in Photos stays.")
        } else {
            text = tr("RawBoy can't check whether the copy is still in Photos: it has no access.")
        }
        return (title, text)
    }

    // MARK: - To Photos

    /** What became of the shots on their way to Photos. */
    struct ToPhotosReport {
        var saved = 0
        var failed = 0
        /** Photos may not be used, or there is no space: the rest was not tried. */
        var error: Error?

        /** What to tell about it; nil when it was stopped before the first. */
        func notice() -> Notice? {
            if error is PhotoLibraryOutput.Failure || (error as NSError?)?.domain == PHPhotosErrorDomain && !isSpace {
                return Notice(tr("Allow Photos access in Settings to save there."), level: .critical, key: "toPhotos", action: NoticeAction(tr("Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                })
            }
            if isSpace { return Notice(tr("Not enough space on the phone to save to Photos."), level: .critical, key: "toPhotos") }
            if failed > 0 { return Notice(tr("Not saved to Photos: %s of %s.", failed, saved + failed), level: .critical, key: "toPhotos") }
            if saved == 0 { return nil }
            return Notice(saved == 1 ? tr("Saved to Photos › %s", Edition.album) : tr("Saved to Photos: %s", saved), key: "toPhotos")
        }

        private var isSpace: Bool {
            guard let e = error as NSError? else { return false }
            return e.domain == NSCocoaErrorDomain || e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.notEnoughSpace.rawValue
        }
    }

    /** Saves copies of [targets] into Photos, one after another, as the camera would have: the shots and their edits stay here. */
    func saveToPhotos(_ targets: [GalleryItemGroup]) async -> ToPhotosReport {
        var report = ToPhotosReport()
        let targets = targets.filter(\.onlyInRawBoy)
        guard toPhotos == nil, !targets.isEmpty else { return report }
        toPhotos = Batch(total: targets.count)
        let task = Task {
            for item in targets {
                if Task.isCancelled { break }
                do {
                    try await copyToPhotos(item)
                    report.saved += 1
                } catch where Task.isCancelled {
                    break
                } catch {
                    Self.log.error("to Photos: \(error.localizedDescription, privacy: .public)")
                    report.failed += 1
                    if error is PhotoLibraryOutput.Failure || UnsavedStore.stopsRetry(error) {
                        report.error = error
                        break
                    }
                }
                toPhotos?.done += 1
            }
        }
        toPhotosTask = task
        await task.value
        toPhotosTask = nil
        toPhotos = nil
        refresh()
        return report
    }

    private func copyToPhotos(_ item: GalleryItemGroup) async throws {
        let library = InAppLibrary.shared
        guard let shot = library.shot(item.id) else { throw OriginalError.missing }
        let folder = try newCopyFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Photos deletes the files it was given: it gets copies.
        let grace = BackgroundGrace("RawBoy to Photos")
        defer { grace.end() }
        let id = shot.id, date = shot.date
        if let video = shot.video {
            let file = try InAppLibrary.copy(of: video, into: folder)
            let asset = try await PhotoLibraryOutput.save(file, naming: CameraViewModel.jpegNaming, video: true, created: date) {
                library.setCopies(id, [$0], done: false)
            }
            return library.setCopies(id, [asset].compactMap { $0 }, done: true)
        }
        var photo = try shot.photo.map { try InAppLibrary.copy(of: $0, into: folder) }
        // The picture with its edits, beside the shot's own files: Photos gets those untouched, or deleting the shot here
        // afterwards ("The copy in Photos stays") would lose the photo as it was taken.
        var edited: URL?
        if editing.isEdited(item) {
            let work = folder.appendingPathComponent("edited", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let made = try await developed(item, into: work)
            let name = GalleryPairing.editedCopyName(of: shot.main.lastPathComponent, hasPhoto: shot.photo != nil, jpegSuffix: Edition.jpegSuffix)
            let to = work.appendingPathComponent(name).appendingPathExtension(made.pathExtension)
            if to != made { try FileManager.default.moveItem(at: made, to: to) }
            // A RAW alone has no photo of its own: the edited one is it, under the name the camera gives a photo.
            if shot.photo == nil { photo = to } else { edited = to }
        }
        let raw = try shot.raw.map { try InAppLibrary.copy(of: $0, into: folder) }
        var assets: [String] = []
        var paired = false
        if let photo, let raw {
            do {
                let asset = try await PhotoLibraryOutput.savePair(photo: photo, raw: raw, albums: [CameraViewModel.jpegNaming.folder, CameraViewModel.rawNaming.folder],
                                                                  created: date) { [more = edited != nil] in library.setCopies(id, [$0], done: false, partial: more) }
                if let asset { assets.append(asset) }
                paired = true
            } catch where !(error is PhotoLibraryOutput.Failure || UnsavedStore.stopsRetry(error)) {
                Self.log.error("pair refused, one by one: \(error.localizedDescription, privacy: .public)")
            }
        }
        // All or none: with only some of them there the shot still counts as only here, and the next try makes them again.
        var files: [(URL?, OutputNaming)] = paired ? [] : [(raw, CameraViewModel.rawNaming), (photo, CameraViewModel.jpegNaming)]
        files.append((edited, CameraViewModel.jpegNaming))
        let left = files.compactMap { file, naming in file.map { ($0, naming) } }
        for (i, (file, naming)) in left.enumerated() {
            let before = assets, more = i + 1 < left.count
            if let asset = try await PhotoLibraryOutput.save(file, naming: naming, created: date, onPlaceholder: {
                library.setCopies(id, before + [$0], done: false, partial: more)
            }) { assets.append(asset) }
        }
        library.setCopies(id, assets, done: true)
    }
}
