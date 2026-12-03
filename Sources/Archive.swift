import Foundation
import CoreFoundation
import Darwin
import zlib

struct WarError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension Data {
    func little(_ offset: Int, _ width: Int) -> UInt64 {
        var value: UInt64 = 0
        for position in 0..<width {
            value |= UInt64(self[startIndex + offset + position]) << (8 * position)
        }
        return value
    }

    var crc: UInt32 {
        withUnsafeBytes { bytes in
            UInt32(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count)))
        }
    }
}

private extension FileHandle {
    func readExactly(_ count: Int) throws -> Data {
        guard count >= 0 else { throw WarError("归档长度无效。") }
        guard count > 0 else { return Data() }
        var bytes = Data()
        while bytes.count < count {
            guard let chunk = try read(upToCount: count - bytes.count), !chunk.isEmpty else {
                throw WarError("归档意外结束，文件可能不完整。")
            }
            bytes.append(chunk)
        }
        return bytes
    }
}

struct WarEntry: Identifiable, Sendable {
    let path: String
    let nameBytes: Data
    let method: UInt16
    let flags: UInt16
    let crc: UInt32
    let size: UInt64
    let compressedSize: UInt64
    let offset: UInt64
    let externalAttributes: UInt32
    var id: String { path }
    var isDirectory: Bool { path.hasSuffix("/") }
    var isRegular: Bool {
        let kind = (externalAttributes >> 16) & 0o170000
        return !isDirectory && (kind == 0 || kind == 0o100000)
    }
    var isEncrypted: Bool { flags & 1 != 0 }
    var methodLabel: String {
        switch method {
        case 0: return "Stored"
        case 8: return "Deflate"
        default: return "ZIP \(method)"
        }
    }
}

struct WarArchive: Sendable {
    let url: URL
    let entries: [WarEntry]
    let byPath: [String: WarEntry]
    let comment: Data
    static let textLimit: UInt64 = 2 * 1024 * 1024

    init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length >= 22 else { throw WarError("这个文件不是完整的 WAR / ZIP 归档。") }
        try handle.seek(toOffset: 0)
        let first = try handle.readExactly(4).little(0, 4)
        guard first == 0x04034b50 || first == 0x06054b50 || first == 0x06064b50 else {
            throw WarError("这个 WAR 带有额外的文件头，或不是 ZIP 格式。")
        }

        let tailLength = Int(min(length, 22 + 65535))
        try handle.seek(toOffset: length - UInt64(tailLength))
        let tail = try handle.readExactly(tailLength)
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.little($0, 4) == 0x06054b50 && Int(tail.little($0 + 20, 2)) == tail.count - $0 - 22
        }) else { throw WarError("找不到 WAR 的目录记录。") }
        comment = tail.subdata(in: (end + 22)..<tail.count)
        let eocd = length - UInt64(tailLength) + UInt64(end)
        var directoryEnd = eocd
        let disk = tail.little(end + 4, 2)
        let directoryDisk = tail.little(end + 6, 2)
        guard disk == 0, directoryDisk == 0 else { throw WarError("此工具支持单卷 WAR。") }
        var count = tail.little(end + 10, 2)
        var directorySize = tail.little(end + 12, 4)
        var directoryOffset = tail.little(end + 16, 4)
        if eocd >= 20 {
            try handle.seek(toOffset: eocd - 20)
            let locator = try handle.readExactly(20)
            if locator.little(0, 4) == 0x07064b50 {
                let zip64Offset = locator.little(8, 8)
                guard eocd >= 76, zip64Offset <= eocd - 76,
                      locator.little(4, 4) == 0, locator.little(16, 4) == 1 else {
                    throw WarError("ZIP64 目录位置无效，或这是分卷归档。")
                }
                try handle.seek(toOffset: zip64Offset)
                let zip64 = try handle.readExactly(56)
                guard zip64.little(0, 4) == 0x06064b50,
                      zip64.little(4, 8) == eocd - 32 - zip64Offset,
                      zip64.little(16, 4) == 0, zip64.little(20, 4) == 0,
                      zip64.little(24, 8) == zip64.little(32, 8) else {
                    throw WarError("ZIP64 目录记录无效。")
                }
                directoryEnd = zip64Offset
                count = zip64.little(32, 8)
                directorySize = zip64.little(40, 8)
                directoryOffset = zip64.little(48, 8)
            }
        }
        guard directoryEnd != eocd || tail.little(end + 8, 2) == count,
              directoryOffset <= directoryEnd, directorySize == directoryEnd - directoryOffset,
              count <= directorySize / 46 else { throw WarError("WAR 目录记录无效或带有额外数据。") }
        try handle.seek(toOffset: directoryOffset)
        var cursor = directoryOffset
        var found: [WarEntry] = []
        var index: [String: WarEntry] = [:]
        for _ in 0..<count {
            guard directoryEnd - cursor >= 46 else { throw WarError("WAR 目录不完整。") }
            let header = try handle.readExactly(46)
            cursor += 46
            guard header.little(0, 4) == 0x02014b50 else { throw WarError("WAR 目录条目无效。") }
            let nameLength = Int(header.little(28, 2))
            let extraLength = Int(header.little(30, 2))
            let commentLength = Int(header.little(32, 2))
            let variableLength = nameLength + extraLength + commentLength
            guard nameLength > 0, UInt64(variableLength) <= directoryEnd - cursor else {
                throw WarError("WAR 条目长度无效。")
            }
            let name = try handle.readExactly(nameLength)
            let extra = try handle.readExactly(extraLength)
            cursor += UInt64(variableLength)
            if commentLength > 0 { try handle.seek(toOffset: cursor) }
            let fields = try Self.extraFields(extra)
            let flags = UInt16(header.little(8, 2))
            let path = try Self.filename(name, flags: flags, unicodePath: fields[0x7075])
            var size = header.little(24, 4)
            var compressedSize = header.little(20, 4)
            var offset = header.little(42, 4)
            var startDisk = header.little(34, 2)
            if size == 0xffffffff || compressedSize == 0xffffffff || offset == 0xffffffff || startDisk == 0xffff {
                guard let extra64 = fields[0x0001] else { throw WarError("ZIP64 条目缺少扩展字段。") }
                var position = 0
                func handleField(_ value: inout UInt64, sentinel: UInt64, width: Int) throws {
                    guard value == sentinel else { return }
                    guard position + width <= extra64.count else { throw WarError("ZIP64 条目长度无效。") }
                    value = extra64.little(position, width)
                    position += width
                }
                try handleField(&size, sentinel: 0xffffffff, width: 8)
                try handleField(&compressedSize, sentinel: 0xffffffff, width: 8)
                try handleField(&offset, sentinel: 0xffffffff, width: 8)
                try handleField(&startDisk, sentinel: 0xffff, width: 4)
            }
            guard startDisk == 0, offset <= directoryOffset, directoryOffset - offset >= 30,
                  compressedSize <= directoryOffset - offset - 30 else {
                throw WarError("WAR 条目指向无效的数据位置。")
            }
            let entry = WarEntry(path: path, nameBytes: name, method: UInt16(header.little(10, 2)),
                                 flags: flags, crc: UInt32(header.little(16, 4)), size: size,
                                 compressedSize: compressedSize, offset: offset,
                                 externalAttributes: UInt32(header.little(38, 4)))
            guard index.updateValue(entry, forKey: path) == nil else {
                throw WarError("包内有重名条目，无法安全修改：\(path)")
            }
            found.append(entry)
        }
        guard cursor == directoryEnd else { throw WarError("WAR 目录末尾带有不支持的记录。") }
        guard !found.contains(where: \.isEncrypted) else { throw WarError("此工具支持未加密的 WAR。") }
        entries = found
        byPath = index
    }

    private static func extraFields(_ bytes: Data) throws -> [UInt64: Data] {
        var fields: [UInt64: Data] = [:]
        var position = 0
        while position + 4 <= bytes.count {
            let identifier = bytes.little(position, 2)
            let length = Int(bytes.little(position + 2, 2))
            position += 4
            guard position + length <= bytes.count else { throw WarError("WAR 扩展字段长度无效。") }
            if identifier == 0x0001 || identifier == 0x7075 {
                fields[identifier] = bytes.subdata(in: position..<(position + length))
            }
            position += length
        }
        return fields
    }

    private static func filename(_ bytes: Data, flags: UInt16, unicodePath: Data?) throws -> String {
        let path: String?
        if flags & 0x0800 != 0 {
            path = String(data: bytes, encoding: .utf8)
        } else if let unicodePath, unicodePath.count >= 5, unicodePath.little(0, 1) == 1,
                  unicodePath.little(1, 4) == bytes.crc {
            path = String(data: unicodePath.dropFirst(5), encoding: .utf8)
        } else if let utf8 = String(data: bytes, encoding: .utf8) {
            path = utf8
        } else {
            let cp437 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))
            path = String(data: bytes, encoding: String.Encoding(rawValue: cp437))
        }
        guard let path, !path.contains("\0"), !path.isEmpty else { throw WarError("WAR 中有无法识别的文件名。") }
        return path
    }

    func textBytes(for entry: WarEntry) throws -> Data {
        guard entry.isRegular, entry.size <= Self.textLimit, entry.compressedSize <= Self.textLimit + 65536 else {
            throw WarError("内置编辑器支持 2 MiB 以内的普通文本文件。此条目可用本地文件替换。")
        }
        guard entry.method == 0 || entry.method == 8 else {
            throw WarError("这个条目的压缩方法不支持直接编辑，可以用本地文件替换。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.offset)
        let header = try handle.readExactly(30)
        guard header.little(0, 4) == 0x04034b50, header.little(8, 2) == entry.method else {
            throw WarError("WAR 的本地条目记录与目录不符。")
        }
        let localName = try handle.readExactly(Int(header.little(26, 2)))
        guard localName == entry.nameBytes else { throw WarError("WAR 的本地文件名与目录不符。") }
        try handle.seek(toOffset: entry.offset + 30 + header.little(26, 2) + header.little(28, 2))
        let payload = try handle.readExactly(Int(entry.compressedSize))
        let bytes = try entry.method == 0 ? payload : Self.inflate(payload, size: Int(entry.size))
        guard bytes.count == entry.size, bytes.crc == entry.crc else {
            throw WarError("条目内容校验失败。")
        }
        return bytes
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw WarError("无法初始化 ZIP 解压。")
        }
        defer { inflateEnd(&stream) }
        var output = Data(count: max(1, size))
        let outputSize = output.count
        let status = data.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(outputSize)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == size, stream.avail_in == 0 else {
            throw WarError("条目的 Deflate 数据无法完整解压。")
        }
        return output.prefix(size)
    }

    var hasJarSignatures: Bool {
        entries.contains {
            let path = $0.path.uppercased()
            guard path.hasPrefix("META-INF/") else { return false }
            let name = path.dropFirst("META-INF/".count)
            return !name.contains("/") && (name.hasPrefix("SIG-") ||
                [".SF", ".RSA", ".DSA", ".EC"].contains(where: { name.hasSuffix($0) }))
        }
    }
}

enum WarLineEnding: String, CaseIterable, Sendable {
    case lf = "LF"
    case crlf = "CRLF"
    case cr = "CR"
    case mixed = "混合"

    var label: String {
        switch self {
        case .lf: return "LF（Unix/Linux）"
        case .crlf: return "CRLF（Windows）"
        case .cr: return "CR"
        case .mixed: return "保留混合换行"
        }
    }
}

struct WarText: Sendable {
    let text: String
    let encoding: WarTextEncoding
    let lineEnding: WarLineEnding
    private let originalEndings: [Character]

    init(bytes: Data, encoding preferred: WarTextEncoding? = nil) throws {
        let candidates = preferred.map { [$0] } ?? WarTextEncoding.candidates(for: bytes)
        var decoded: (WarTextEncoding, String)?
        for candidate in candidates {
            guard let source = candidate.decode(bytes),
                  !source.unicodeScalars.contains(where: {
                      ($0.value < 32 && ![9, 10, 13].contains($0.value)) || (127...159).contains($0.value)
                  }) else { continue }
            decoded = (candidate, source)
            break
        }
        guard let (encoding, source) = decoded else { throw WarError("无法按当前编码读取文本，或文件含有二进制控制字符。") }
        self.encoding = encoding
        // Swift treats a CRLF pair as a single Character.
        let endings = source.lazy.filter { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        if let first = endings.first, !endings.allSatisfy({ $0 == first }) {
            lineEnding = .mixed
            originalEndings = Array(endings)
        } else {
            lineEnding = endings.first == "\r\n" ? .crlf : endings.first == "\r" ? .cr : .lf
            originalEndings = []
        }
        text = Self.normalized(source)
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    func encoded(_ edited: String, encoding: WarTextEncoding, ending: WarLineEnding) throws -> Data {
        let normalized = Self.normalized(edited)
        let result: String
        switch ending {
        case .lf: result = normalized
        case .cr: result = normalized.replacingOccurrences(of: "\n", with: "\r")
        case .crlf: result = normalized.replacingOccurrences(of: "\n", with: "\r\n")
        case .mixed:
            var index = 0
            var restored = ""
            for character in normalized {
                if character == "\n" {
                    restored.append(index < originalEndings.count ? originalEndings[index] : originalEndings.last ?? "\n")
                    index += 1
                } else { restored.append(character) }
            }
            result = restored
        }
        return try encoding.encode(result)
    }
}
