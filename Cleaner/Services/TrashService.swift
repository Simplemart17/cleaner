import Foundation

/// One place that moves a file to the Trash, capturing where it landed so the
/// deletion can be undone from history. On iOS, locations without Trash
/// support (some file providers) fall back to permanent deletion, reported.
enum TrashService {
    struct Outcome {
        var trashedURL: URL?
        var permanent: Bool
        var ok: Bool
    }

    nonisolated static func trash(_ url: URL) -> Outcome {
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            return Outcome(trashedURL: resulting as URL?, permanent: false, ok: true)
        } catch {
#if os(iOS)
            if (try? FileManager.default.removeItem(at: url)) != nil {
                return Outcome(trashedURL: nil, permanent: true, ok: true)
            }
#endif
            return Outcome(trashedURL: nil, permanent: false, ok: false)
        }
    }
}
