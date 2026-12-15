import Foundation
import UniformTypeIdentifiers

nonisolated struct ArchiveEntry: Hashable, Sendable {
    let path: String
    let size: Int64
    let modified: Date?
    let isDirectory: Bool
    let isEncrypted: Bool
}

nonisolated enum ArchiveError: LocalizedError, Equatable {
    case cantOpen(String)
    case cantRead(String)
    case cantWrite(String)
    case needsPassword
    case wrongPassword

    var errorDescription: String? {
        switch self {
        case .cantOpen(let message): "Can't open this archive. \(message)"
        case .cantRead(let message): "Can't read this archive. \(message)"
        case .cantWrite(let message): "Can't save the files. \(message)"
        case .needsPassword: "This archive needs a password."
        case .wrongPassword: "Wrong password."
        }
    }
}

/// Reads and extracts zip, rar, 7z, tar and more with the system's libarchive.
nonisolated struct Archive: Sendable {
    let url: URL
    var password: String?

    static let contentTypes: [UTType] = [
        "public.zip-archive", "com.rarlab.rar-archive", "org.7-zip.7-zip-archive",
        "public.tar-archive", "org.gnu.gnu-tar-archive", "org.gnu.gnu-zip-archive",
        "org.gnu.gnu-zip-tar-archive", "public.bzip2-archive", "public.tar-bzip2-archive",
        "org.tukaani.xz-archive",
    ].compactMap { UTType($0) }

    // MARK: Listing

    func entries() throws -> [ArchiveEntry] {
        let reader = try openReader()
        defer { _ = archive_read_free(reader) }

        var result: [ArchiveEntry] = []
        var entry: OpaquePointer?
        while true {
            let status = archive_read_next_header(reader, &entry)
            if status == ARCHIVE_EOF { break }
            guard status >= ARCHIVE_WARN, let entry else { throw error(from: reader) }

            let path = Self.normalize(Self.pathname(of: entry))
            if !path.isEmpty && !Self.isJunk(path) {
                result.append(ArchiveEntry(
                    path: path,
                    size: archive_entry_size_is_set(entry) != 0 ? archive_entry_size(entry) : 0,
                    modified: Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry))),
                    isDirectory: Int32(archive_entry_filetype(entry)) & AE_IFMT == AE_IFDIR,
                    isEncrypted: archive_entry_is_encrypted(entry) != 0
                ))
            }
            _ = archive_read_data_skip(reader)
        }
        return result
    }

    // MARK: Extracting

    /// Extracts into `destination`. `selection` nil means everything.
    /// Paths inside `base` are written relative to it, so extracting "docs/a.txt" from inside "docs" gives "a.txt".
    /// Returns the top-level files and folders written.
    @discardableResult
    func extract(_ selection: Set<String>? = nil, base: String = "", to destination: URL) throws -> [URL] {
        let reader = try openReader()
        defer { _ = archive_read_free(reader) }
        guard let writer = archive_write_disk_new() else { throw ArchiveError.cantWrite("") }
        defer { _ = archive_write_free(writer) }
        _ = archive_write_disk_set_options(writer, ARCHIVE_EXTRACT_TIME | ARCHIVE_EXTRACT_PERM
            | ARCHIVE_EXTRACT_SECURE_SYMLINKS | ARCHIVE_EXTRACT_SECURE_NODOTDOT)

        var written: [URL] = []
        var entry: OpaquePointer?
        while true {
            let status = archive_read_next_header(reader, &entry)
            if status == ARCHIVE_EOF { break }
            guard status >= ARCHIVE_WARN, let entry else { throw error(from: reader) }

            let path = Self.normalize(Self.pathname(of: entry))
            // Skip junk, unselected files, and paths that would escape the destination ("../").
            guard !path.isEmpty, !Self.isJunk(path), Self.isSelected(path, in: selection),
                  let relative = Self.relative(path, to: base), Self.isSafe(relative) else {
                _ = archive_read_data_skip(reader)
                continue
            }

            let target = destination.appending(path: relative)
            archive_entry_set_pathname_utf8(entry, target.path)
            if let link = archive_entry_hardlink_utf8(entry) {
                let linkPath = Self.normalize(String(cString: link))
                if let linkRelative = Self.relative(linkPath, to: base), Self.isSafe(linkRelative) {
                    archive_entry_set_hardlink_utf8(entry, destination.appending(path: linkRelative).path)
                }
            }

            guard archive_write_header(writer, entry) >= ARCHIVE_WARN else {
                throw ArchiveError.cantWrite(Self.message(writer))
            }
            try copyData(from: reader, to: writer)
            _ = archive_write_finish_entry(writer)

            let top = destination.appending(path: String(relative.split(separator: "/").first ?? ""))
            if !written.contains(top) { written.append(top) }
        }
        return written
    }

    private func copyData(from reader: OpaquePointer, to writer: OpaquePointer) throws {
        var buffer: UnsafeRawPointer?
        var size = 0
        var offset: Int64 = 0
        while true {
            let status = archive_read_data_block(reader, &buffer, &size, &offset)
            if status == ARCHIVE_EOF { return }
            guard status >= ARCHIVE_WARN else { throw error(from: reader) }
            guard archive_write_data_block(writer, buffer, size, offset) >= Int(ARCHIVE_WARN) else {
                throw ArchiveError.cantWrite(Self.message(writer))
            }
        }
    }

    // MARK: Helpers

    private func openReader() throws -> OpaquePointer {
        guard let reader = archive_read_new() else { throw ArchiveError.cantOpen("") }
        _ = archive_read_support_filter_all(reader)
        _ = archive_read_support_format_all(reader)
        if let password, !password.isEmpty { _ = archive_read_add_passphrase(reader, password) }
        guard archive_read_open_filename(reader, url.path, 64 * 1024) == ARCHIVE_OK else {
            let message = Self.message(reader)
            _ = archive_read_free(reader)
            throw ArchiveError.cantOpen(message)
        }
        return reader
    }

    /// Turns libarchive's error into a password error when that's what it is.
    private func error(from reader: OpaquePointer) -> ArchiveError {
        let message = Self.message(reader)
        let lower = message.lowercased()
        if lower.contains("passphrase") || lower.contains("encrypt") || lower.contains("password") {
            return (password ?? "").isEmpty ? .needsPassword : .wrongPassword
        }
        return .cantRead(message)
    }

    private static func message(_ archive: OpaquePointer) -> String {
        archive_error_string(archive).map { String(cString: $0) } ?? ""
    }

    private static func pathname(of entry: OpaquePointer) -> String {
        if let utf8 = archive_entry_pathname_utf8(entry) { return String(cString: utf8) }
        if let raw = archive_entry_pathname(entry) { return String(cString: raw) }
        return ""
    }

    static func normalize(_ raw: String) -> String {
        var path = Substring(raw)
        while path.hasPrefix("./") { path = path.dropFirst(2) }
        while path.hasPrefix("/") { path = path.dropFirst() }
        while path.hasSuffix("/") { path = path.dropLast() }
        return String(path)
    }

    /// macOS zip leftovers nobody wants to see.
    static func isJunk(_ path: String) -> Bool {
        path == "__MACOSX" || path.hasPrefix("__MACOSX/") || path.hasSuffix(".DS_Store")
    }

    static func isSelected(_ path: String, in selection: Set<String>?) -> Bool {
        guard let selection else { return true }
        return selection.contains(path) || selection.contains { path.hasPrefix($0 + "/") }
    }

    static func relative(_ path: String, to base: String) -> String? {
        if base.isEmpty { return path }
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : nil
    }

    /// No "..", nothing empty: a file can't escape the destination folder.
    static func isSafe(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && !parts.contains { $0 == ".." || $0.isEmpty }
    }
}
