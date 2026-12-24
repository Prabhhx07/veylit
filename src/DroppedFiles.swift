// What arrives when something is dropped on the island.
//
// Most drops are files that stay where they are, and Veylit only remembers the path. Some
// aren't: the screenshot thumbnail hands over a temporary file that can vanish a moment
// later, and a picture dragged out of a browser has no file at all. Those get a copy of
// their own straight away, in Veylit's folder. That copy may be the only one, so it's
// never deleted outright: it goes to the Trash.

import AppKit
import UniformTypeIdentifiers

enum DroppedFiles {
    /// What the island says yes to.
    static let types: [UTType] = [.fileURL, .image]

    enum Place: String { case shelf = "Shelf", drop = "Drop files" }
    static func folder(_ place: Place) -> URL { P.support(place.rawValue) }

    static func isOurs(_ url: URL) -> Bool {
        [Place.shelf, .drop].contains { url.path.hasPrefix(folder($0).path + "/") }
    }

    /// In a folder macOS or an app cleans up on its own.
    static func isTemporary(_ url: URL) -> Bool {
        guard !isOurs(url) else { return false }
        let path = url.resolvingSymlinksInPath().path
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        return ([temp, "/tmp", "/private/tmp", "/var/folders", "/private/var/folders"].contains { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") })
            || path.contains("/TemporaryItems/")
    }

    /// The file to remember: itself, or a copy when it won't be around for long. Nil when it's already gone.
    static func keep(_ url: URL, for place: Place) -> URL? {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return isTemporary(url) ? copy(url, named: url.lastPathComponent, for: place) : url
    }

    static func copy(_ url: URL, named name: String, for place: Place) -> URL? {
        let dir = folder(place)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = free(name, in: dir)
        do { try FileManager.default.copyItem(at: url, to: target); return target } catch { return nil }
    }

    /// "Picture.png", then "Picture 2.png".
    private static func free(_ name: String, in dir: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 1
        while true {
            let u = dir.appendingPathComponent((n == 1 ? base : "\(base) \(n)") + (ext.isEmpty ? "" : ".\(ext)"))
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }

    /// Reads a drop. `done` gets the files to use and how many things couldn't be read.
    /// Files on the drag pasteboard are taken before this returns, so a temporary one can't vanish first.
    @MainActor
    static func read(_ providers: [NSItemProvider], pasteboard: NSPasteboard? = nil, for place: Place, done: @escaping @MainActor ([URL], Int) -> Void) {
        let quick = (pasteboard?.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).compactMap { keep($0, for: place) }
        if !quick.isEmpty, quick.count >= providers.count { return done(quick, 0) }
        let group = DispatchGroup(), lock = NSLock()
        nonisolated(unsafe) var found = [URL?](repeating: nil, count: providers.count)
        for (i, provider) in providers.enumerated() {
            group.enter()
            load(provider, for: place) { url in lock.withLock { found[i] = url }; group.leave() }
        }
        group.notify(queue: .main) {
            let urls = lock.withLock { found.compactMap { $0 } }
            MainActor.assumeIsolated { done(urls, providers.count - urls.count) }
        }
    }

    private static func load(_ provider: NSItemProvider, for place: Place, done: @escaping @Sendable (URL?) -> Void) {
        nonisolated(unsafe) let provider = provider
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return picture(provider, for: place, done: done) }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
            let url = (value as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (value as? URL)
            if let kept = url.flatMap({ keep($0, for: place) }) { done(kept) } else { picture(provider, for: place, done: done) }
        }
    }

    /// A picture with no file behind it. The one macOS writes for us lasts only as long as this call.
    private static func picture(_ provider: NSItemProvider, for place: Place, done: @escaping @Sendable (URL?) -> Void) {
        guard let id = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return done(nil) }
        let ext = UTType(id)?.preferredFilenameExtension ?? "png"
        let base = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? ""
        let name = (base.isEmpty ? "Picture" : base.replacingOccurrences(of: "/", with: "-")) + "." + ext
        provider.loadFileRepresentation(forTypeIdentifier: id) { url, _ in done(url.flatMap { copy($0, named: name, for: place) }) }
    }

    /// Done with it: Veylit's own copy goes to the Trash, anyone else's file is left alone.
    static func letGo(_ url: URL) {
        guard isOurs(url), FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Copies left from last time.
    static func waiting(_ place: Place) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder(place), includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?
            .map { $0.standardizedFileURL }.sorted { $0.path < $1.path } ?? []
    }
}
