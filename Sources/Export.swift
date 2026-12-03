import Foundation
import zlib

extension WarArchive {
    func extract(_ entry: WarEntry, to target: URL) throws {
        guard entry.isRegular, entry.method == 0 || entry.method == 8 else {
            throw WarError("导出支持 Stored 或 Deflate 的普通文件。")
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        try input.seek(toOffset: entry.offset)
        guard let header = try input.read(upToCount: 30), header.count == 30,
              header.little(0, 4) == 0x04034b50, header.little(8, 2) == entry.method,
              try input.read(upToCount: Int(header.little(26, 2))) == entry.nameBytes else {
            throw WarError("文件头与包内目录不符。")
        }
        try input.seek(toOffset: entry.offset + 30 + header.little(26, 2) + header.little(28, 2))
        try Data().write(to: target, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var checksum: uLong = 0
        var written: UInt64 = 0
        func emit(_ bytes: Data) throws {
            guard UInt64(bytes.count) <= entry.size - written else { throw WarError("解压后的文件长度异常。") }
            if bytes.isEmpty { return }
            try output.write(contentsOf: bytes)
            written += UInt64(bytes.count)
            checksum = bytes.withUnsafeBytes { crc32(checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count)) }
        }
        var stream = z_stream()
        if entry.method == 8 {
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw WarError("无法初始化解压。")
            }
        }
        defer { if entry.method == 8 { inflateEnd(&stream) } }
        var remaining = entry.compressedSize
        var finished = false
        while remaining > 0 {
            guard let chunk = try input.read(upToCount: Int(min(remaining, 65536))), !chunk.isEmpty else {
                throw WarError("条目数据不完整。")
            }
            remaining -= UInt64(chunk.count)
            if entry.method == 0 { try emit(chunk); continue }
            try chunk.withUnsafeBytes { bytes in
                stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(bytes.count)
                repeat {
                    var buffer = Data(count: 65536)
                    let status = buffer.withUnsafeMutableBytes { out in
                        stream.next_out = out.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_out = 65536
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let produced = 65536 - Int(stream.avail_out)
                    try emit(buffer.prefix(produced))
                    if status == Z_STREAM_END {
                        guard remaining == 0, stream.avail_in == 0 else { throw WarError("条目包含额外数据。") }
                        finished = true
                        break
                    }
                    if status == Z_BUF_ERROR && stream.avail_in == 0 && remaining > 0 { break }
                    guard status == Z_OK else { throw WarError("Deflate 解压失败。") }
                } while stream.avail_in > 0 || stream.avail_out == 0
            }
        }
        guard (entry.method == 0 || finished), written == entry.size, UInt32(checksum) == entry.crc else {
            throw WarError("导出内容校验失败。")
        }
        try output.synchronize()
    }
}

extension WarSession {
    func export(path: String, change: WarChange?, to destination: URL, replace: Bool) throws {
        guard destination.standardizedFileURL.resolvingSymlinksInPath() != userURL.standardizedFileURL.resolvingSymlinksInPath() else {
            throw WarError("请选择 WAR 以外的导出文件名。")
        }
        let temporary = scratch.root.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let change { try change.write(to: temporary) }
        else if let entry = archive.byPath[path] { try archive.extract(entry, to: temporary) }
        else { throw WarError("找不到所选文件。") }
        try Self.publish(temporary, to: destination, replace: replace)
    }

    func comparison(for change: WarChange) throws -> String {
        let edited = try WarText(bytes: change.readText(), encoding: change.textEncoding)
        let after = edited.text
        var before = ""
        var formatChanges: [String] = []
        if let entry = archive.byPath[change.path] {
            let original = try WarText(bytes: archive.textBytes(for: entry), encoding: change.originalEncoding)
            before = original.text
            if original.encoding != edited.encoding {
                formatChanges.append("编码　" + original.encoding.rawValue + " → " + edited.encoding.rawValue)
            }
            if original.lineEnding != edited.lineEnding {
                formatChanges.append("换行　" + original.lineEnding.rawValue + " → " + edited.lineEnding.rawValue)
            }
        }
        let summary = formatChanges.joined(separator: "\n")
        if before.utf8.elementsEqual(after.utf8) { return summary.isEmpty ? "两份文件解码后的文本相同。" : summary }
        let tmp = try ScratchDirectory()
        let left = tmp.root.appendingPathComponent("原内容"), right = tmp.root.appendingPathComponent("待保存")
        try Data(before.utf8).write(to: left)
        try Data(after.utf8).write(to: right)
        let proc = Process(), pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        proc.currentDirectoryURL = tmp.root
        proc.arguments = ["-u", left.lastPathComponent, right.lastPathComponent]
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus <= 1 else { throw WarError("无法比较文本内容。") }
        let limit = 120_000
        return (summary.isEmpty ? "" : summary + "\n\n") + String(decoding: data.prefix(limit), as: UTF8.self) + (data.count > limit ? "\n… 仅显示前 120 KB 差异" : "")
    }
}
