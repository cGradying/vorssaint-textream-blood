// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

/// Shared APFS copy-on-write clone helper (with fallback to `FileManager.copyItem`)
/// and single-pass POSIX `fts_open` directory size scanner.
enum FileClone {
    static func cloneOrCopy(from source: URL, to destination: URL,
                            manager: FileManager = .default) throws {
        let cloned = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return Int32(-1) }
                return clonefile(src, dst, 0)
            }
        }
        if cloned == 0 { return }
        try manager.copyItem(at: source, to: destination)
    }

    /// Single-pass POSIX `fts_open` allocated-byte sum for regular files, skipping
    /// symlinks without Objective-C `URL` allocations or duplicate `lstat` syscalls.
    static func directoryAllocatedSize(at url: URL) -> Int64 {
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { return 0 }
        if kind != S_IFDIR {
            return kind == S_IFREG ? info.st_blocks * Int64(S_BLKSIZE) : 0
        }
        guard let cPath = strdup(path) else { return 0 }
        defer { free(cPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(stream) }
        var total: Int64 = 0
        while let node = fts_read(stream) {
            if node.pointee.fts_info == FTS_F, let statPtr = node.pointee.fts_statp {
                total += statPtr.pointee.st_blocks * Int64(S_BLKSIZE)
            }
        }
        return total
    }
}
