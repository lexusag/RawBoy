import Foundation
import RawBoyEngine

// How covers look: the looks of Pro's Censor (develop/Censor.swift), made from what a cover keeps in the project file.

/** An ellipse in the displayed picture: centre and radii in fractions of its width and height. */
struct VideoCoverShape: Equatable {
    var x: Float
    var y: Float
    var rx: Float
    var ry: Float
}

/** A cover at one moment. */
struct VideoCoverDraw: Equatable {
    var kind: VideoCoverKind
    var shape: VideoCoverShape
    /** Where its light lies: about [shape], moving more evenly. */
    var light: VideoCoverShape
    /** 0...100. */
    var softness: Float = 50
    var blur: Float = 0.022
    var blades = 0
    var leak: FilmLeak?
    var flare: LensFlare?

    var x: Float { shape.x }
    var y: Float { shape.y }
    var rx: Float { shape.rx }
    var ry: Float { shape.ry }
}

extension VideoCover {
    /** The cover as it is drawn at source time [t], [light] being its path for the light; nil while there is nothing to cover. */
    func draw(at t: Double, light path: VideoTrack) -> VideoCoverDraw? {
        guard let p = at(t), !p.isAbsent else { return nil }
        func shape(_ p: VideoTrackPoint) -> VideoCoverShape {
            let k = size * Self.margin(sure: p.sure) * 0.5
            return VideoCoverShape(x: Float(p.x), y: Float(p.y), rx: Float(p.w * k), ry: Float(p.h * k))
        }
        var d = VideoCoverDraw(kind: kind, shape: shape(p), light: shape(path.at(t).flatMap { $0.isAbsent ? nil : $0 } ?? p))
        d.softness = Float(softness)
        d.blur = Float(blur)
        d.blades = blades
        if kind == .leak { d.leak = leak.film }
        if kind == .flare { d.flare = flare.lens }
        return d
    }

    /** A new cover of [kind], its light coming in from the nearer side of the picture at source time [t]. */
    static func new(_ kind: VideoCoverKind, _ track: VideoTrack, at t: Double) -> VideoCover {
        var c = VideoCover(kind: kind, track: track)
        c.leak = VideoCoverLeak(Censor.firstLeak())
        c.flare = VideoCoverFlare(Censor.flare(.ball))
        c.faceLight(at: t)
        return c
    }

    /**
     * What covers that are found by themselves start with. There are often several in one picture, where a beam each, which is
     * what a Light leak starts with, would fill it with bars, and three balls of light wash it out: a glow and out-of-focus
     * lights stay with what they cover.
     */
    static func automatic(_ kind: VideoCoverKind) -> VideoCover {
        var c = new(kind, VideoTrack(points: []), at: 0)
        c.leak = VideoCoverLeak(Censor.leak(.blob))
        c.leak.palette = FilmPalette.warm.rawValue
        c.flare = VideoCoverFlare(Censor.flare(.orbs))
        return c
    }

    /** The leaks and flares that leave the rest of the picture alone when it has several covers. */
    static let gentleLeaks: [FilmLeakType] = [.blob, .fog, .edge]
    static let gentleFlares: [FlareType] = [.orbs, .rays]

    /** Turns a beam that would come from the far side of the picture round. Only ever once: it mustn't jump while the clip plays. */
    mutating func faceLight(at t: Double) {
        guard let p = track.at(t) else { return }
        var l = CensorLayer(.leak)
        l.light = leak.film
        l.shapes = [CensorShape(cx: Float(p.x), cy: Float(p.y), rx: 0.05, ry: 0.05)]
        if let angle = Censor.facingCover(l).light?.angle { leak.angle = Double(angle) }
    }
}

extension VideoCoverLeak {
    init(_ l: FilmLeak) {
        self.init()
        type = l.type.rawValue
        palette = l.palette.rawValue
        seed = Double(l.seed)
        angle = Double(l.angle)
        brightness = Double(l.intensity)
        softness = Double(l.softness)
        texture = Double(l.texture)
    }

    var kind: FilmLeakType { FilmLeakType(rawValue: type) ?? .streak }
    var colours: FilmPalette { FilmPalette(rawValue: palette) ?? .warm }

    var film: FilmLeak {
        // What isn't kept (how much, which variant) belongs to the seed.
        var l = Censor.leak(kind, seed: seed)
        l.palette = colours
        l.angle = Float(angle)
        l.intensity = Float(brightness)
        l.softness = Float(softness)
        l.texture = Float(texture)
        return l
    }
}

extension VideoCoverFlare {
    init(_ f: LensFlare) {
        self.init()
        type = f.type.rawValue
        seed = f.seed
        angle = Double(f.angle)
        brightness = Double(f.intensity)
        softness = Double(f.softness)
        hue = Double(f.hue)
        tint = Double(f.tint)
    }

    var kind: FlareType { FlareType(rawValue: type) ?? .ball }

    var lens: LensFlare {
        var f = Censor.flare(kind, seed: seed)
        f.angle = Float(angle)
        f.intensity = Float(brightness)
        f.softness = Float(softness)
        f.hue = Float(hue)
        f.tint = Float(tint)
        return f
    }
}

/** What the renderer needs to know about covers: what is left of the picture under them, and the light over them. */
enum VideoCoverGround {
    /**
     * For the shader: 0 = lens blur or 1 = an average, its radius over the picture's long side, the iris's blades, and how
     * far it fades out past the outline. [blurred]: the cover lies on a blurred copy of the picture already.
     */
    static func look(_ c: VideoCoverDraw, width: Int, height: Int, blurred: Bool) -> SIMD4<Float> {
        let long = Float(max(width, height, 1))
        let cover = min(c.rx * Float(width), c.ry * Float(height))
        let fade = max(0.05, Censor.fadeMax * c.softness / 100)
        guard c.kind == .blur, !blurred else {
            // Nothing smaller than the cover itself is left under a light (as censor.frag's ground of the lights).
            return SIMD4(1, max(1.4 * cover / long, blurred ? 0.06 : 0.004), 0, fade)
        }
        // A face that fills the picture is still known at what a lens does to a photo: at least 40% of the cover's radius.
        return SIMD4(0, max(Censor.blurRadius(max(c.blur, Censor.sizeMin), cover: cover, long: long), 0.4 * cover) / long, Float(c.blades), fade)
    }

    /** The covers' leaks and flares, laid over them in a picture of [width] × [height] pixels. */
    static func lights(_ covers: [VideoCoverDraw], width: Int, height: Int) -> (leaks: [FilmLeak], flares: [LensFlare]) {
        let w = Float(width), h = Float(height), long = max(w, h, 1)
        var leaks: [FilmLeak] = [], flares: [LensFlare] = []
        for c in covers.prefix(VideoCover.most) where c.kind != .blur {
            var l = CensorLayer(c.kind == .leak ? .leak : .flare)
            l.light = c.leak
            l.flare = c.flare
            l.shapes = [CensorShape(cx: c.light.x, cy: c.light.y, rx: c.light.rx * w / long, ry: c.light.ry * h / long)]
            if let fitted = Censor.fitLeak(l, w, h), !FilmLeaks.isIdentity(fitted) { leaks.append(fitted) }
            if let fitted = Censor.fitFlare(l, w, h), !fitted.isIdentity { flares.append(fitted) }
        }
        return (leaks, flares)
    }
}
