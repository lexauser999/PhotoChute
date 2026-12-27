import Photos
import UIKit

/// Asks for a picture of a photo or video. iOS sometimes never answers, while it does answer when it is asked again.
/// So this asks again after a while, and says so if nothing came in the end.
final class PictureRequest: @unchecked Sendable {
    typealias Answer = (_ image: UIImage?, _ info: [AnyHashable: Any]) -> Void

    /// In the info of the last answer, if iOS gave none. The picture can still arrive after it.
    static let isSilentKey = "PhotoChuteSilent"
    /// How long to wait after each time it was asked, in seconds.
    private static let waits: [Double] = [8, 12, 20]
    private static let queue = DispatchQueue(label: "picture-watch", qos: .userInitiated, attributes: .concurrent)

    private let asset: PHAsset
    private let size: CGSize
    private let mode: PHImageContentMode
    private let options: PHImageRequestOptions
    private let manager: PHImageManager
    private let answer: Answer
    private let lock = NSLock()
    private var ids: [PHImageRequestID] = []
    private var hasAnswer = false
    private var isOver = false

    /// The answers come on the main thread, often a small picture first. Nothing comes after `cancel` or the full picture.
    init(
        _ asset: PHAsset, size: CGSize, mode: PHImageContentMode, options: PHImageRequestOptions,
        manager: PHImageManager = .default(), answer: @escaping Answer
    ) {
        self.asset = asset
        self.size = size
        self.mode = mode
        self.options = options
        self.manager = manager
        self.answer = answer
    }

    func start() { ask(0) }

    func cancel() {
        let old: [PHImageRequestID] = lock.withLock {
            isOver = true
            defer { ids = [] }
            return ids
        }
        old.forEach(manager.cancelImageRequest)
    }

    private func ask(_ round: Int) {
        guard !lock.withLock({ isOver }) else { return }
        // The answer can come before this returns.
        let id = manager.requestImage(for: asset, targetSize: size, contentMode: mode, options: options) { image, info in
            self.receive(image, info ?? [:])
        }
        let isLate: Bool = lock.withLock {
            if !isOver { ids.append(id) }
            return isOver
        }
        guard !isLate else { return manager.cancelImageRequest(id) }
        Self.queue.asyncAfter(deadline: .now() + Self.waits[round]) { self.check(round) }
    }

    /// Asked again without cancelling the first time, which may only be slow.
    private func check(_ round: Int) {
        guard !lock.withLock({ isOver || hasAnswer }) else { return }
        if round + 1 < Self.waits.count { return ask(round + 1) }
        DispatchQueue.main.async {
            guard !self.lock.withLock({ self.isOver || self.hasAnswer }) else { return }
            self.answer(nil, [Self.isSilentKey: true])
        }
    }

    private func receive(_ image: UIImage?, _ info: [AnyHashable: Any]) {
        guard info[PHImageCancelledKey] as? Bool != true else { return }
        let isDraft = info[PHImageResultIsDegradedKey] as? Bool == true
        var others: [PHImageRequestID] = []
        let isWanted: Bool = lock.withLock {
            guard !isOver else { return false }
            hasAnswer = true
            if image != nil, !isDraft {
                isOver = true
                others = ids.count > 1 ? ids : []
                ids = []
            }
            return true
        }
        guard isWanted else { return }
        others.forEach(manager.cancelImageRequest)
        answer(image, info)
    }

    // MARK: Waiting for one picture

    /// iOS didn't answer.
    struct Silence: Error {}

    /// Nil if it is only in iCloud, or damaged. The options must ask for one picture only, without a small one first.
    static func picture(of asset: PHAsset, side: CGFloat, options: PHImageRequestOptions) async throws -> UIImage? {
        let once = Once()
        return try await withCheckedThrowingContinuation { done in
            once.begin(done)
            let request = PictureRequest(
                asset, size: CGSize(width: side, height: side), mode: .aspectFit, options: options
            ) { image, info in
                once.finish(info[isSilentKey] == nil ? .success(image) : .failure(Silence()))
            }
            once.request = request
            // Asking can take as long as answering, if iOS is stuck.
            queue.async { request.start() }
        }
    }

    /// Everything here happens on the main thread, except for the beginning, which comes before all else.
    private final class Once: @unchecked Sendable {
        private var done: CheckedContinuation<UIImage?, Error>?
        var request: PictureRequest?

        func begin(_ done: CheckedContinuation<UIImage?, Error>) { self.done = done }

        func finish(_ result: Result<UIImage?, Error>) {
            done?.resume(with: result)
            done = nil
            request?.cancel()
            request = nil
        }
    }
}
