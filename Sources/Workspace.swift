import Foundation
import Darwin
import zlib

final class ScratchDirectory: Sendable {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WAREditor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}

struct WarChange: Sendable {
    enum Content: Sendable {
        case file(URL)
        case text(Data)
    }

    let path: String
    let textEncoding: WarTextEncoding?
    let originalEncoding: WarTextEncoding?
    let content: Content
    let size: UInt64
    let crc: UInt32

    init(path: String, source: URL, scratch: ScratchDirectory) throws {
        self.path = path
        textEncoding = nil
        originalEncoding = nil
        let resolved = source.resolvingSymlinksInPath()
        guard try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw WarError("请选择一个普通文件。")
        }
        let copy = scratch.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: resolved, to: copy)
        do {
            let fingerprint = try Self.fingerprint(copy)
            content = .file(copy)
            size = fingerprint.size
            crc = fingerprint.crc
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    init(path: String, text: Data, encoding: WarTextEncoding, originalEncoding: WarTextEncoding?) {
        self.textEncoding = encoding
        self.originalEncoding = originalEncoding
        self.path = path
        self.content = .text(text)
        self.size = UInt64(text.count)
        self.crc = text.crc
    }

    private static func fingerprint(_ url: URL) throws -> (size: UInt64, crc: UInt32) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var total: UInt64 = 0
        var checksum: uLong = 0
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            total += UInt64(chunk.count)
            checksum = chunk.withUnsafeBytes { bytes in
                crc32(checksum, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
            }
        }
        return (total, UInt32(checksum))
    }

    func readText() throws -> Data {
        guard size <= WarArchive.textLimit else { throw WarError("内置编辑器支持 2 MiB 以内的文本。") }
        switch content {
        case .file(let url): return try Data(contentsOf: url)
        case .text(let bytes): return bytes
        }
    }

    func write(to url: URL) throws {
        switch content {
        case .file(let source): try FileManager.default.copyItem(at: source, to: url)
        case .text(let bytes): try bytes.write(to: url, options: .withoutOverwriting)
        }
    }

    func removeTemporaryFile() {
        if case .file(let url) = content { try? FileManager.default.removeItem(at: url) }
    }
}

struct WarSession: Sendable {
    let userURL: URL
    let scratch: ScratchDirectory
    let archive: WarArchive

    init(opening url: URL) throws {
        guard url.pathExtension.lowercased() == "war" else { throw WarError("请选择一个 .war 文件。") }
        let resolved = url.resolvingSymlinksInPath()
        guard try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw WarError("请选择一个普通 WAR 文件。")
        }
        let scratch = try ScratchDirectory()
        let copy = scratch.root.appendingPathComponent("source.war")
        try FileManager.default.copyItem(at: resolved, to: copy)
        self.init(userURL: url, scratch: scratch, archive: try WarArchive(url: copy))
    }

    private init(userURL: URL, scratch: ScratchDirectory, archive: WarArchive) {
        self.userURL = userURL
        self.scratch = scratch
        self.archive = archive
    }

    func validate(_ input: String, changes: [String: WarChange], adding: Bool) throws -> String {
        let path = archive.byPath[input]?.path ?? changes[input]?.path ?? input
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.utf8.count > 255 }),
              path.utf8.count <= 4096, !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw WarError("请输入有效的包内文件路径，例如 WEB-INF/classes/application.yml。")
        }
        let existing = archive.byPath[path]
        let pending = changes[path]
        if adding {
            guard existing == nil, pending == nil else { throw WarError("该路径已有文件。请选择该条目后点「替换」。") }
        } else {
            guard pending != nil || existing?.isRegular == true else { throw WarError("请选择可以替换的普通文件。") }
        }
        var prefix = ""
        for part in parts.dropLast() {
            prefix += prefix.isEmpty ? String(part) : "/\(part)"
            if archive.byPath[prefix] != nil || changes[prefix] != nil {
                throw WarError("上级路径「\(prefix)」已经是文件。")
            }
        }
        guard !archive.entries.contains(where: { $0.path.hasPrefix(path + "/") }),
              !changes.keys.contains(where: { $0.hasPrefix(path + "/") }) else {
            throw WarError("该位置已经是目录。请在路径末尾填写具体文件名。")
        }
        return path
    }

    func save(changes: [String: WarChange], to destination: URL, replace: Bool) throws -> WarSession {
        guard !changes.isEmpty else { throw WarError("没有需要保存的修改。") }
        let scratch = try ScratchDirectory()
        let staging = scratch.root.appendingPathComponent("staging", isDirectory: true)
        let list = scratch.root.appendingPathComponent("files.txt")
        let result = scratch.root.appendingPathComponent("verified.war")
        let changesByPath = changes.values.sorted(by: { $0.path < $1.path })
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        for change in changesByPath {
            let file = staging.appendingPathComponent(change.path)
            do {
                try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try change.write(to: file)
            } catch {
                throw WarError("无法准备「\(change.path)」。\(error.localizedDescription)")
            }
        }
        // The prefix makes even a file named “-” literal to Info-ZIP.
        let names = changesByPath.map { "./\($0.path)" }.joined(separator: "\n") + "\n"
        try Data(names.utf8).write(to: list)
        try Self.run("/usr/bin/zip", ["-q", "-0", "-D", "-nw", "-MM", "-@",
                                     "--out", result.path, archive.url.path], directory: staging, input: list)
        let updated = try WarArchive(url: result)
        try verify(updated, changes: changes)
        try Self.run("/usr/bin/unzip", ["-tq", result.path], directory: staging)
        try Self.publish(result, to: destination, replace: replace)
        return WarSession(userURL: destination, scratch: scratch, archive: updated)
    }

    private func verify(_ updated: WarArchive, changes: [String: WarChange]) throws {
        guard Set(updated.byPath.keys) == Set(archive.byPath.keys).union(changes.keys), updated.comment == archive.comment else {
            throw WarError("输出的条目清单或归档备注有意外变化。请检查文件名与路径。")
        }
        for (path, change) in changes {
            guard let saved = updated.byPath[path], saved.path.utf8.elementsEqual(change.path.utf8),
                  saved.isRegular, saved.method == 0, saved.size == change.size, saved.crc == change.crc else {
                throw WarError("「\(path)」的内容或 Stored 压缩方式校验失败。")
            }
        }
        for original in archive.entries where changes[original.path] == nil {
            guard let saved = updated.byPath[original.path], saved.nameBytes == original.nameBytes,
                  saved.method == original.method, saved.size == original.size,
                  saved.compressedSize == original.compressedSize, saved.crc == original.crc,
                  saved.externalAttributes == original.externalAttributes else {
                throw WarError("未编辑的条目「\(original.path)」出现意外变化。")
            }
        }
    }

    private static func run(_ executable: String, _ arguments: [String], directory: URL, input: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // ZIPOPT and UNZIPOPT can change how these system programs interpret their arguments.
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        let inputHandle = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? inputHandle?.close() }
        process.standardInput = inputHandle ?? FileHandle.nullDevice
        let log = Pipe()
        process.standardOutput = log
        process.standardError = log
        try process.run()
        let output = log.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: output.suffix(2500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw WarError("\(process.executableURL?.lastPathComponent ?? "归档工具") 处理失败。\n\(detail)")
        }
    }

    static func publish(_ source: URL, to destination: URL, replace: Bool) throws {
        let nearby = destination.deletingLastPathComponent().appendingPathComponent(".war-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: nearby) }
        try FileManager.default.copyItem(at: source, to: nearby)
        let status = nearby.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                renamex_np(from, to, replace ? 0 : UInt32(RENAME_EXCL))
            }
        }
        if status != 0 {
            let code = errno
            throw WarError("无法保存到该位置。\(String(cString: strerror(code)))")
        }
    }
}
