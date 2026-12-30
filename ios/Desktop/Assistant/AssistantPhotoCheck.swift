import CryptoKit
import Darwin
import Foundation
import RawBoyEngine

/**
 * Snapshot of what the owner inspected on screen when marking a photo "OK for Claude" in RawBoy Pro.
 *
 * Stored ONLY on this Mac in Application Support (`photo-checks.json`), never in the XMP sidecar (which travels).
 *
 * Validity rules:
 * - File's resolved canonical path, size and nanosecond modification time must match.
 * - `macID` must match this Mac.
 * - Protected fields (Censor, healing, masks, portrait/face retouch, leaks, film leaks, flares, effects, imprint,
 *   depth blur, disabledSections, camera/recipe flags) AND geometry/lens fields (straighten, perspective, scale,
 *   lensProfile, lensDistortion, lensAnamorphic, lensFisheye*, lensCrop, caRed, caBlue, Lensfun profile) must match
 *   identically on BOTH raw `params` and `EditSections.effective(params, defaults:)`.
 * - Pure light, colour, detail, grain, film, LUT and vignette settings may change freely without invalidating.
 * - Quarter turns, flips and tighter crops stay valid iff the currently shown crop covers a subset of the marked
 *   region in image coordinates (when exact equivalence cannot be decided, e.g. turning/flipping with non-zero
 *   straighten or perspective, the mark is NOT valid).
 * - Changing back to the exact marked values makes the mark valid again; clicking Take Back removes it from storage.
 */
struct PhotoClaudeCheck: Codable, Equatable, Sendable {
    struct NormRect: Codable, Equatable, Sendable {
        var x0: Double
        var y0: Double
        var x1: Double
        var y1: Double
    }

    static let coordTolerance = 1e-5

    var macID: String
    var path: String
    var fileSize: Int64
    var fileModNanos: Int64
    /** SHA-256 hex digest of every protected + lens + straighten/perspective/scale field on raw AND effective params. */
    var protectedDigest: String
    /** Exact image-space rectangle covered by the marked crop when straighten == 0 && perspective == 0; nil otherwise. */
    var imageRegion: NormRect?
    /** Exact orientation/frame crop recorded when `imageRegion` is nil (straighten or perspective non-zero). */
    var rotation: Int
    var flipHorizontal: Bool
    var flipVertical: Bool
    var cropLeft: Float
    var cropTop: Float
    var cropRight: Float
    var cropBottom: Float
    var extendsFrame: Bool
    var updatedAt: Double

    static func normalizedTurns(_ turns: Int) -> Int {
        ((turns % 4) + 4) % 4
    }

    /**
     * Exact axis-aligned image-coordinate rectangle shown by `params.crop` after `rotation` and `flipHorizontal`/`flipVertical`,
     * when `straighten == 0`, `perspectiveVertical == 0`, and `perspectiveHorizontal == 0`.
     * Returns nil when straighten or perspective is non-zero (exact image-space axis-aligned comparison cannot be decided across turns/flips).
     *
     * Mirrors `LensTransform.rotationMatrix()` (`image = c_img + F * R(-90k) * (frame - c_frame)`).
     */
    static func imageSpaceRegion(for params: DevelopParams) -> NormRect? {
        guard params.straighten == 0,
              params.perspectiveVertical == 0,
              params.perspectiveHorizontal == 0
        else { return nil }

        let k = normalizedTurns(params.rotation)
        let fx: Double = params.flipHorizontal ? -1 : 1
        let fy: Double = params.flipVertical ? -1 : 1

        func mapCorner(_ u: Double, _ v: Double) -> (Double, Double) {
            let du = u - 0.5
            let dv = v - 0.5
            let rx: Double
            let ry: Double
            switch k {
            case 1: (rx, ry) = (dv, -du)
            case 2: (rx, ry) = (-du, -dv)
            case 3: (rx, ry) = (-dv, du)
            default: (rx, ry) = (du, dv)
            }
            return (0.5 + fx * rx, 0.5 + fy * ry)
        }

        let c = params.crop
        let p0 = mapCorner(Double(c.left), Double(c.top))
        let p1 = mapCorner(Double(c.right), Double(c.bottom))
        return NormRect(
            x0: min(p0.0, p1.0),
            y0: min(p0.1, p1.1),
            x1: max(p0.0, p1.0),
            y1: max(p0.1, p1.1)
        )
    }

    /**
     * Deterministic SHA-256 digest of every `DevelopParams` field that is NOT a pure light/colour/detail/grain/film/LUT/vignette
     * setting (all protected fields plus lens corrections, perspective, scale and straighten), computed over BOTH raw `params`
     * and `EditSections.effective(params, defaults:)` so switching any section off (or masking a Censor/retouch/lens state)
     * always invalidates the digest.
     */
    static func fingerprintDigest(
        params: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?
    ) -> String {
        let eff = EditSections.effective(params, defaults: defaults)
        var out = ""
        out.reserveCapacity(1024)
        out.append("v1|")
        out.append("lensfun=\(lensfunLabel ?? "")|")
        appendProtectedPayload(params, into: &out, prefix: "raw")
        appendProtectedPayload(eff, into: &out, prefix: "eff")
        let digest = SHA256.hash(data: Data(out.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func f(_ v: Float) -> String {
        let n = v == 0 ? 0 : v
        return String(format: "%.7g", n)
    }

    private static func appendProtectedPayload(_ p: DevelopParams, into out: inout String, prefix: String) {
        out.append("\(prefix):[")
        // Disabled sections (sorted)
        out.append("dis=\(p.disabledSections.sorted().joined(separator: ","));")
        // Geometry & lens fields that invalidate the mark
        out.append("str=\(f(p.straighten));pv=\(f(p.perspectiveVertical));ph=\(f(p.perspectiveHorizontal));sc=\(f(p.scale));")
        out.append("lp=\(p.lensProfile);ld=\(f(p.lensDistortion));la=\(f(p.lensAnamorphic));")
        out.append("lf=\(f(p.lensFisheye));lff=\(f(p.lensFisheyeFov));lfa=\(p.lensFisheyeAuto);lfc=\(f(p.lensFisheyeCircle));lfx=\(f(p.lensFisheyeX));lfy=\(f(p.lensFisheyeY));")
        out.append("lc=\(f(p.lensCrop));car=\(f(p.caRed));cab=\(f(p.caBlue));")
        // Retouch, healing, depth blur
        out.append("sk=\(f(p.skinRetouch));bl=\(f(p.blemishRemoval));bm=\(f(p.bumpRemoval));pr=\(f(p.portraitRetouch));")
        out.append("rb=\(f(p.retouchBlemishes));rs=\(f(p.retouchSkinEven));rr=\(f(p.retouchRedness));ru=\(f(p.retouchUnderEye));rl=\(f(p.retouchLines));rh=\(f(p.retouchShine));")
        out.append("db=\(f(p.depthBlur));df=\(f(p.depthFocus));dfa=\(f(p.depthFalloff));de=\(f(p.depthEdge));")
        // Camera/internal flags
        out.append("mfx=\(p.monoFx);fh=\(f(p.filmHalo));\(p.extremeHalation ? "eh=true;" : "")ds=\(p.displaySource);cl=\(f(p.clipLevel));wc=\(p.wideColor);wf=\(p.wideFilm);ls=\(p.labSaturation);lpck=\(p.lookPick ?? "");")
        // Complex protected structures (canonical reflection/JSON serialization of full contents)
        out.append("censor=\(canonicalJSON(Censor.toJson(p.censor)));")
        out.append("heal=\(canonicalJSON(HealSpots.toJson(p.healSpots)));")
        out.append("masks=\(canonicalJSON(Masks.toJson(p.masks)));")
        out.append("leaks=\(canonicalJSON(LightLeaks.toJson(p.leaks)));")
        out.append("filmLeaks=\(canonicalJSON(FilmLeaks.toJson(p.filmLeaks)));")
        out.append("flares=\(canonicalJSON(LensFlares.toJson(p.flares)));")
        out.append("fx=\(canonicalJSON(LightEffects.toJson(p.fx)));")
        out.append("faces=\(String(reflecting: p.faces));")
        out.append("imprint=\(String(reflecting: p.imprint));")
        out.append("tone=\(String(reflecting: p.tone));")
        out.append("finish=\(String(reflecting: p.finish));")
        // Only where there are any: the marks made before there were colours stay good.
        if !p.colorEdits.isEmpty { out.append("colorEdits=\(canonicalJSON(ColorEdit.toJson(p.colorEdits)));") }
        out.append("]|")
    }

    private static func canonicalJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8)
        else { return String(reflecting: object) }
        return text
    }

    static func canonicalPath(for url: URL) -> String {
        (try? AssistantPaths.resolve(url.path).path) ?? url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func make(
        url: URL,
        params: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?,
        stamp: VideoFileStamp,
        macID: String,
        now: Date = Date()
    ) -> PhotoClaudeCheck {
        let c = params.crop
        return PhotoClaudeCheck(
            macID: macID,
            path: canonicalPath(for: url),
            fileSize: stamp.size,
            fileModNanos: stamp.modNanos,
            protectedDigest: fingerprintDigest(params: params, defaults: defaults, lensfunLabel: lensfunLabel),
            imageRegion: imageSpaceRegion(for: params),
            rotation: normalizedTurns(params.rotation),
            flipHorizontal: params.flipHorizontal,
            flipVertical: params.flipVertical,
            cropLeft: c.left,
            cropTop: c.top,
            cropRight: c.right,
            cropBottom: c.bottom,
            extendsFrame: c.extendsFrame,
            updatedAt: now.timeIntervalSince1970
        )
    }

    /** True iff this stored mark validates the photo with [params]/[defaults]/[lensfunLabel] and current [stamp] on [macID]. */
    func matches(
        url: URL,
        params: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?,
        stamp: VideoFileStamp?,
        macID: String
    ) -> Bool {
        guard let stamp else { return false }
        guard !macID.isEmpty, self.macID == macID else { return false }
        guard self.path == Self.canonicalPath(for: url) else { return false }
        guard self.fileSize == stamp.size, self.fileModNanos == stamp.modNanos else { return false }

        let currentDigest = Self.fingerprintDigest(params: params, defaults: defaults, lensfunLabel: lensfunLabel)
        guard currentDigest == protectedDigest else { return false }

        let curCrop = params.crop
        // Never allow a crop that extends outside the frame (canvas fill) unless the mark itself extended and contains it.
        if curCrop.extendsFrame && !self.extendsFrame { return false }

        if let markedRegion = self.imageRegion {
            guard let currentRegion = Self.imageSpaceRegion(for: params) else { return false }
            let eps = Self.coordTolerance
            return currentRegion.x0 >= markedRegion.x0 - eps
                && currentRegion.y0 >= markedRegion.y0 - eps
                && currentRegion.x1 <= markedRegion.x1 + eps
                && currentRegion.y1 <= markedRegion.y1 + eps
        }

        // Straighten or perspective was non-zero when marked: exact subset can only be decided in the exact same orientation/flip.
        guard Self.normalizedTurns(params.rotation) == self.rotation,
              params.flipHorizontal == self.flipHorizontal,
              params.flipVertical == self.flipVertical
        else { return false }

        let eps = Float(Self.coordTolerance)
        return curCrop.left >= self.cropLeft - eps
            && curCrop.top >= self.cropTop - eps
            && curCrop.right <= self.cropRight + eps
            && curCrop.bottom <= self.cropBottom + eps
    }
}

/**
 * Thread-safe, atomically persisted store of `PhotoClaudeCheck` marks in Application Support on this Mac
 * (one small JSON file capped at `maxEntries`, never in the photo's XMP sidecar).
 *
 * Ownership: all mutable in-memory state (`checks`, `loadedMtime`) and file I/O are guarded by `lock` (`NSLock`).
 * Callers that run on `@MainActor` should call `loadIfNeeded` / `mark` / `revoke` via `Task.detached` or keep
 * file-stamp reading off `@MainActor`.
 */
final class PhotoClaudeCheckStore: @unchecked Sendable {
    static let maxEntries = 500
    static let fileName = "photo-checks.json"

    private struct StoredFile: Codable {
        var version: Int
        var checks: [PhotoClaudeCheck]
    }

    private let lock = NSLock()
    let fileURL: URL
    private let limit: Int
    private var checks: [PhotoClaudeCheck] = []
    private var loadedStamp: VideoFileStamp?
    private var loadedOnce = false

    static func defaultFileURL() -> URL {
        AssistantSocketPath.defaultDirectory().appendingPathComponent(fileName)
    }

    init(fileURL: URL = PhotoClaudeCheckStore.defaultFileURL(), limit: Int = maxEntries) {
        self.fileURL = fileURL
        self.limit = max(1, limit)
    }

    /** Records (or replaces) the mark for `(check.path, check.macID)` and writes the file atomically. Must run off `@MainActor`. */
    func set(_ check: PhotoClaudeCheck) throws {
        try lock.withLock {
            reloadFromDiskLocked()
            checks.removeAll { $0.path == check.path && $0.macID == check.macID }
            checks.append(check)
            if checks.count > limit {
                checks.sort { $0.updatedAt < $1.updatedAt }
                checks.removeFirst(checks.count - limit)
            }
            try writeAtomicLocked()
        }
    }

    /** Removes every mark for [url] on [macID] and writes the file atomically. Must run off `@MainActor`. */
    @discardableResult
    func revoke(url: URL, macID: String) throws -> Bool {
        let canonical = PhotoClaudeCheck.canonicalPath(for: url)
        return try lock.withLock {
            reloadFromDiskLocked()
            let before = checks.count
            checks.removeAll { $0.path == canonical && $0.macID == macID }
            if checks.count != before {
                try writeAtomicLocked()
                return true
            }
            return false
        }
    }

    /** Returns true iff a valid stored mark exists for the given photo state on this Mac. Must run off `@MainActor`. */
    func isValid(
        url: URL,
        params: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?,
        stamp: VideoFileStamp?,
        macID: String
    ) -> Bool {
        guard let stamp else { return false }
        let canonical = PhotoClaudeCheck.canonicalPath(for: url)
        return lock.withLock {
            reloadFromDiskLocked()
            return checks.contains {
                $0.path == canonical && $0.macID == macID
                    && $0.matches(url: url, params: params, defaults: defaults, lensfunLabel: lensfunLabel, stamp: stamp, macID: macID)
            }
        }
    }

    /**
     * Checks whether a stored mark exists on [macID] matching [url]'s canonical path and current [stamp]
     * (for fast folder listing of photos that aren't open or analysed; `photo_look` always runs full `isValid`).
     * Must run off `@MainActor`.
     */
    func hasMarkMatchingFile(url: URL, stamp: VideoFileStamp?, macID: String) -> Bool {
        guard let stamp, !macID.isEmpty else { return false }
        let canonical = PhotoClaudeCheck.canonicalPath(for: url)
        return lock.withLock {
            reloadFromDiskLocked()
            return checks.contains {
                $0.path == canonical && $0.macID == macID
                    && $0.fileSize == stamp.size && $0.fileModNanos == stamp.modNanos
            }
        }
    }

    /**
     * Evaluates marks for many photos in one lock acquisition (e.g. Auto's grid of hundreds of photos),
     * reading file stamps off `@MainActor` outside the lock. Returns the set of item `id`s whose marks are valid.
     */
    func validIDs(
        for items: [(id: String, url: URL, params: DevelopParams, defaults: DevelopParams, lensfunLabel: String?)],
        macID: String
    ) -> Set<String> {
        guard !items.isEmpty, !macID.isEmpty else { return [] }
        let snapshot: [String: PhotoClaudeCheck] = lock.withLock {
            reloadFromDiskLocked()
            var byPath: [String: PhotoClaudeCheck] = [:]
            byPath.reserveCapacity(checks.count)
            for check in checks where check.macID == macID {
                byPath[check.path] = check
            }
            return byPath
        }
        guard !snapshot.isEmpty else { return [] }
        var valid = Set<String>()
        for item in items {
            let canonical = PhotoClaudeCheck.canonicalPath(for: item.url)
            guard let stored = snapshot[canonical] else { continue }
            guard let stamp = VideoFileStamp.read(atPath: item.url.path) else { continue }
            if stored.matches(
                url: item.url,
                params: item.params,
                defaults: item.defaults,
                lensfunLabel: item.lensfunLabel,
                stamp: stamp,
                macID: macID
            ) {
                valid.insert(item.id)
            }
        }
        return valid
    }

    /** Snapshot of all stored checks (for diagnostics / tests). Must run off `@MainActor`. */
    func allChecks() -> [PhotoClaudeCheck] {
        lock.withLock {
            reloadFromDiskLocked()
            return checks
        }
    }

    private func reloadFromDiskLocked() {
        let currentStamp = VideoFileStamp.read(atPath: fileURL.path)
        if loadedOnce && currentStamp == loadedStamp { return }
        loadedOnce = true
        loadedStamp = currentStamp
        guard currentStamp != nil,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(StoredFile.self, from: data)
        else {
            if currentStamp == nil { checks = [] }
            return
        }
        checks = Array(decoded.checks.suffix(limit))
    }

    private func writeAtomicLocked() throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let payload = StoredFile(version: 1, checks: checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        let temp = dir.appendingPathComponent(".photo-checks-\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var committed = false
        defer {
            Darwin.close(fd)
            if !committed { _ = Darwin.unlink(temp.path) }
        }
        guard AssistantWire.writeAll(fd: fd, data: data) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard Darwin.rename(temp.path, fileURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        committed = true
        loadedOnce = true
        loadedStamp = VideoFileStamp.read(atPath: fileURL.path)
    }
}
