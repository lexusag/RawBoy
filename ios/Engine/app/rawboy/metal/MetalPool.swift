import Foundation
import Metal

/** Buffers and textures of a video's frames, used again from frame to frame: making 50 MB anew takes longer than filling it. */
final class MetalPool: @unchecked Sendable {
    private let device = MetalContext.shared.device
    private let lock = NSLock()
    private var buffers: [MTLBuffer] = []
    private var textures: [MTLTexture] = []

    /** At least [length] bytes the CPU can write. */
    func buffer(_ length: Int) -> MTLBuffer? {
        let have = lock.withLock { buffers.firstIndex { $0.length == length }.map { buffers.remove(at: $0) } }
        return have ?? device.makeBuffer(length: length, options: .storageModeShared)
    }

    /** A half-float picture to render into and read. */
    func texture(_ width: Int, _ height: Int) -> MTLTexture? {
        if let have = lock.withLock({ textures.firstIndex { $0.width == width && $0.height == height }.map { textures.remove(at: $0) } }) { return have }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /** Only once nothing reads it any more. A few are kept, those of another size are let go. */
    func recycle(_ buffer: MTLBuffer) {
        lock.withLock {
            buffers.removeAll { $0.length != buffer.length }
            if buffers.count < 4 { buffers.append(buffer) }
        }
    }

    func recycle(_ texture: MTLTexture) {
        lock.withLock {
            textures.removeAll { $0.width != texture.width || $0.height != texture.height }
            if textures.count < 4 { textures.append(texture) }
        }
    }
}
