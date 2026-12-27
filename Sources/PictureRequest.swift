import Photos
import UIKit

/// Asks for a picture of a photo or video. iOS sometimes never answers, while it does answer when it is asked again.
/// So this asks again after a while, and says so if nothing came in the end.
final class PictureRequest: @unchecked Sendable {
    typealias Answer = (_ image: UIImage?, _ info: [AnyHashable: Any]) -> Void

    /// In the info of the last answer, if iOS gave none, or only a small picture. The full one can still arrive after it.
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
    /// Said that there is no picture, or gave the full one. A small one only means that more is to come.
    private var hasAnswer = false
    private var isOver = false
    /// Loading from iCloud goes on, so it only takes long.
    private var isArriving = false

    /// The answers come on the main thread, often a small picture first. Nothing comes after `cancel` or the full picture.
    init(
        _ asset: PHAsset, size: CGSize, mode: PHImageContentMode, options: PHImageRequestOptions,
        manager: PHImageManager = .default(), answer: @escaping Answer
    ) {
        self.asset = asset
        self.size = size
        self.mode = mode
        // The cache for tiles finds its pictures by their options, so those stay as they are.
        self.options = manager is PHCachingImageManager ? options : options.copy() as? PHImageRequestOptions ?? options
        self.manager = manager
        self.answer = answer
        if self.options !== options {
            self.options.progressHandler = { [weak self] _, _, _, _ in
                guard let self else { return }
                self.lock.withLock { self.isArriving = true }
            }
        }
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
        let isSilent = Patience.isSilent(.pictures)
        // The answer can come before this returns.
        let id = manager.requestImage(for: asset, targetSize: size, contentMode: mode, options: options) { image, info in
            // Only ever true in a test.
            if isSilent, info?[PHImageResultIsDegradedKey] as? Bool != true { return }
            self.receive(image, info ?? [:])
        }
        let isLate: Bool = lock.withLock {
            if !isOver { ids.append(id) }
            return isOver
        }
        guard !isLate else { return manager.cancelImageRequest(id) }
        Self.queue.asyncAfter(deadline: .now() + Self.waits[round] * Patience.scale) { self.check(round) }
    }

    /// Asked again without cancelling the first time, which may only be slow.
    private func check(_ round: Int) {
        let isArriving: Bool? = lock.withLock {
            defer { self.isArriving = false }
            return isOver || hasAnswer ? nil : self.isArriving
        }
        guard let isArriving else { return }
        if isArriving {
            return Self.queue.asyncAfter(deadline: .now() + Self.waits[round] * Patience.scale) { self.check(round) }
        }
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
            if !isDraft { hasAnswer = true }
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
