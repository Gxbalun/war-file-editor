import Foundation
import CoreFoundation
import SystemIconv

enum WarTextEncoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8（无 BOM）"
    case utf8BOM = "UTF-8 BOM"
    case gb18030 = "GB18030"
    case gbk = "GBK"
    case gb2312 = "GB2312"
    case big5 = "Big5"
    case utf16LE = "UTF-16 LE BOM"
    case utf16BE = "UTF-16 BE BOM"
    case utf16PlainLE = "UTF-16 LE（无 BOM）"
    case utf16PlainBE = "UTF-16 BE（无 BOM）"
    case utf32LE = "UTF-32 LE BOM"
    case utf32BE = "UTF-32 BE BOM"
    case utf32PlainLE = "UTF-32 LE（无 BOM）"
    case utf32PlainBE = "UTF-32 BE（无 BOM）"
    case latin1 = "ISO-8859-1"
    case windows1252 = "Windows-1252"
    case windows1251 = "Windows-1251"
    case ascii = "ASCII"
    case shiftJIS = "Shift_JIS"
    case eucJP = "EUC-JP"
    case eucKR = "EUC-KR"

    private var codec: String {
        switch self {
        case .utf8, .utf8BOM: return "UTF-8"
        case .utf16LE, .utf16PlainLE: return "UTF-16LE"
        case .utf16BE, .utf16PlainBE: return "UTF-16BE"
        case .utf32LE, .utf32PlainLE: return "UTF-32LE"
        case .utf32BE, .utf32PlainBE: return "UTF-32BE"
        default: return rawValue
        }
    }

    var bom: Data {
        switch self {
        case .utf8BOM: return Data([0xef, 0xbb, 0xbf])
        case .utf16LE: return Data([0xff, 0xfe])
        case .utf16BE: return Data([0xfe, 0xff])
        case .utf32LE: return Data([0xff, 0xfe, 0, 0])
        case .utf32BE: return Data([0, 0, 0xfe, 0xff])
        default: return Data()
        }
    }

    private static func convert(_ source: Data, from: String, to: String) -> Data? {
        if source.isEmpty { return Data() }
        let capacity = source.count * 4 + 16
        var output = Data(count: capacity)
        let count = source.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { target in
                war_convert(from, to, input.baseAddress, source.count, target.baseAddress, capacity)
            }
        }
        guard count >= 0 else { return nil }
        output.count = count
        return output
    }

    // CoreFoundation handles the full four-byte GB18030 range, including supplementary characters.
    private static let gb18030Codec = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    func decode(_ bytes: Data) -> String? {
        guard bytes.starts(with: bom) else { return nil }
        let payload = bytes.dropFirst(bom.count)
        if self == .gb18030 {
            guard let decoded = String(data: payload, encoding: Self.gb18030Codec),
                  decoded.data(using: Self.gb18030Codec) == payload else { return nil }
            return decoded
        }
        if codec == "UTF-8" { return String(data: payload, encoding: .utf8) }
        guard let decoded = Self.convert(payload, from: codec, to: "UTF-8") else { return nil }
        return String(data: decoded, encoding: .utf8)
    }

    func encode(_ text: String) throws -> Data {
        let utf8 = Data(text.utf8)
        if codec == "UTF-8" { return bom + utf8 }
        if self == .gb18030, let data = text.data(using: Self.gb18030Codec),
           let decoded = decode(data), decoded.utf8.elementsEqual(text.utf8) { return data }
        guard let result = Self.convert(utf8, from: "UTF-8", to: codec),
              Self.convert(result, from: codec, to: "UTF-8") == utf8 else {
            throw WarError("部分字符无法用" + rawValue + "无损保存。请更换编码或修改这些字符。")
        }
        return bom + result
    }

    static func candidates(for bytes: Data) -> [Self] {
        for signed in [Self.utf32LE, .utf32BE, .utf8BOM, .utf16LE, .utf16BE] where bytes.starts(with: signed.bom) {
            return [signed]
        }
        let sample = Array(bytes.prefix(512))
        if sample.contains(0) {
            // ASCII punctuation, spaces and newlines reveal the byte order in most configuration files.
            func containsPadding(stride width: Int, littleEndian: Bool) -> Bool {
                guard bytes.count % width == 0 else { return false }
                var markers = 0
                for index in stride(from: 0, through: sample.count - width, by: width) {
                    let low = littleEndian ? 0 : width - 1
                    if (1...127).contains(sample[index + low]),
                       (0..<width).allSatisfy({ $0 == low || sample[index + $0] == 0 }) { markers += 1 }
                }
                return markers > 0
            }
            var options: [Self] = []
            for (width, little, big) in [(4, Self.utf32PlainLE, Self.utf32PlainBE), (2, .utf16PlainLE, .utf16PlainBE)] {
                if containsPadding(stride: width, littleEndian: true) { options.append(little) }
                if containsPadding(stride: width, littleEndian: false) { options.append(big) }
            }
            return options
        }
        return [.utf8, .gb18030, .big5, .shiftJIS, .eucJP, .eucKR, .windows1252, .latin1, .windows1251]
    }
}
