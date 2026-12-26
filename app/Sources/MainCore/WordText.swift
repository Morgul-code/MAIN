import Foundation
import zlib

// Read only the bounded main XML part of an ordinary DOCX. Never expand an
// archive on disk, resolve relationships, evaluate fields or fetch resources.
final class WordText: NSObject, XMLParserDelegate {
    private var reading = false
    private var text = ""

    static func extract(_ zip: Data) throws -> String {
        func number(_ offset: Int, _ size: Int = 2) -> Int {
            zip[offset..<(offset + size)].reversed().reduce(0) { ($0 << 8) | Int($1) }
        }
        let end = zip.count - 22
        guard end >= 0, number(end, 4) == 0x06054b50, number(end + 10) <= 1024 else { throw AttachmentIssue.invalid }
        var entry = number(end + 16, 4)
        for _ in 0..<number(end + 10) {
            guard entry + 46 <= end, number(entry, 4) == 0x02014b50 else { throw AttachmentIssue.invalid }
            let start = entry + 46, stop = start + number(entry + 28)
            guard stop <= end else { throw AttachmentIssue.invalid }
            defer { entry = stop + number(entry + 30) + number(entry + 32) }
            guard zip[start..<stop].elementsEqual("word/document.xml".utf8) else { continue }
            let method = number(entry + 10), offset = number(entry + 42, 4)
            let packed = number(entry + 20, 4), length = number(entry + 24, 4)
            guard (1...2_000_000).contains(length), packed > 0, offset + 30 <= end,
                  number(offset, 4) == 0x04034b50, number(offset + 6) & 1 == 0 else { throw AttachmentIssue.invalid }
            let pos = offset + 30 + number(offset + 26) + number(offset + 28)
            guard pos + packed <= end else { throw AttachmentIssue.invalid }
            var xml = zip.subdata(in: pos..<(pos + packed))
            if method == 8 {
                var out = Data(count: length)
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                    else { throw AttachmentIssue.invalid }
                defer { inflateEnd(&stream) }
                let status = xml.withUnsafeMutableBytes { source in
                    out.withUnsafeMutableBytes { dest in
                        stream.next_in = source.bindMemory(to: UInt8.self).baseAddress
                        stream.next_out = dest.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_in = UInt32(packed)
                        stream.avail_out = UInt32(length)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard status == Z_STREAM_END, stream.total_out == length else { throw AttachmentIssue.invalid }
                xml = out
            } else if method != 0 { throw AttachmentIssue.unsupported }
            guard xml.count == length else { throw AttachmentIssue.invalid }
            let checksum = xml.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(length)) }
            guard checksum == number(entry + 16, 4),
                  let utf8 = String(data: xml, encoding: .utf8), !utf8.contains("\0"),
                  !utf8.contains("<!DOCTYPE"), !utf8.contains("<!ENTITY") else { throw AttachmentIssue.invalid }
            let reader = WordText()
            let parser = XMLParser(data: xml)
            parser.delegate = reader
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse() else { throw AttachmentIssue.invalid }
            return reader.text
        }
        throw AttachmentIssue.invalid
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        reading = name == "w:t"
        if name == "w:tab" { text += "\t" }
        if name == "w:br" { text += "\n" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if reading { text += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        reading = false
        if name == "w:p" { text += "\n" }
    }
}
