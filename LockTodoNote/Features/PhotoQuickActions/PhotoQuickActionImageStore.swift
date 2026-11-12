import Foundation
import UIKit
import LockTodoNoteShared

/// Saves the circular button photos next to the existing Lock Screen images.
///
/// Each photo is cropped and downscaled once, here, to a 160 px square JPEG
/// (~10 KB): the Live Activity loads it as-is, and only the file name ever
/// travels in the activity payload.
struct PhotoQuickActionImageStore {
    static let pixelSize: CGFloat = 160
    static let filePrefix = "quick-"

    let store: AppGroupStore

    init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    /// `cropRect` is in the image's own (orientation-corrected) point space.
    func save(image: UIImage, cropRect: CGRect) throws -> String {
        guard let directory = store.lockScreenImageDirectory else {
            throw LockScreenImageStore.ImageStoreError.noContainer
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store.relaxFileProtection(at: directory)

        let target = CGSize(width: Self.pixelSize, height: Self.pixelSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let scale = target.width / max(cropRect.width, 1)
        let data = UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(
                x: -cropRect.minX * scale,
                y: -cropRect.minY * scale,
                width: image.size.width * scale,
                height: image.size.height * scale
            ))
        }
        let fileName = "\(Self.filePrefix)\(UUID().uuidString).jpg"
        let url = directory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        store.relaxFileProtection(at: url)
        return fileName
    }

    func image(fileName: String?) -> UIImage? {
        guard let fileName, !fileName.isEmpty, let url = store.lockScreenImageURL(fileName: fileName) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// Only ever removes this feature's own files.
    func remove(fileName: String?) {
        guard let fileName, fileName.hasPrefix(Self.filePrefix) else { return }
        store.removeLockScreenImage(fileName: fileName)
    }
}
