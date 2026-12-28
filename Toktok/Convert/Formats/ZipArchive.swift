import Compression
import CoreFoundation
import Foundation

/// 내장 ZIP 쓰기 (XLSX·PPTX·EPUB 컨테이너용). 외부 도구 없이 메모리에서 만든다.
/// - 항목은 넣은 순서대로 쓴다 (EPUB 은 "mimetype" 이 맨 앞, 무압축이어야 한다).
/// - deflate 결과가 원본보다 작지 않으면 그냥 저장(stored)한다. 빈 파일과 폴더("…/")도 저장.
/// - 같은 경로를 다시 넣으면 앞의 것을 바꾼다 (자리는 처음 넣은 곳).
/// - 이름에 ASCII 밖 글자가 있으면 UTF-8 플래그(비트 11)를 켠다. 시각은 DOS 형식(현지 시각, 2초 단위).
/// - ZIP64 는 쓰지 않는다: 4GB 넘는 크기·위치나 65,535개 넘는 항목은 `archiveTooLarge`.
struct ZipWriter: Sendable {
    private struct Entry: Sendable {
        var path: String
        var name: Data
        var payload: Data
        var method: UInt16
        var crc: UInt32
        var uncompressedSize: Int
        var time: UInt16
        var date: UInt16
        var isDirectory: Bool
    }

    private var entries: [Entry] = []

    init() {}

    /// "/" 로 나눈 경로. 앞쪽 "/" 는 뗀다 (빈 경로는 무시). "…/" 로 끝나면 폴더 항목.
    /// compress 가 거짓이거나 deflate 가 줄이지 못하면 저장(stored)한다.
    mutating func addFile(_ path: String, data: Data, compress: Bool = true, modified: Date = Date()) {
        var path = path.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") { path.removeFirst() }
        guard !path.isEmpty else { return }
        let isDirectory = path.hasSuffix("/")
        let content = isDirectory ? Data() : data
        let deflated = compress ? ZipDeflate.compress(content) : nil
        let (time, date) = ZipWriter.dosDateTime(modified)
        let entry = Entry(
            path: path,
            name: Data(path.utf8),
            payload: deflated ?? content,
            method: deflated == nil ? 0 : 8,
            crc: ZipCRC32.checksum(content),
            uncompressedSize: content.count,
            time: time,
            date: date,
            isDirectory: isDirectory
        )
        if let index = entries.firstIndex(where: { $0.path == path }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    /// 다른 묶음의 항목을 풀지 않고 그대로 옮긴다: 큰 부품도 메모리에 풀리지 않고, 모르는 압축 방식이나 내용이 상한 항목도 그대로다.
    /// 폴더와, 자리를 찾을 수 없거나 암호가 걸린 항목은 건너뛴다.
    mutating func copyEntries(of reader: ZipReader, where isIncluded: (String) -> Bool) {
        var known = Set(entries.map(\.path))
        let (time, date) = ZipWriter.dosDateTime(.distantPast)
        for (index, entry) in reader.entries.enumerated() where !entry.isDirectory && isIncluded(entry.path) {
            guard let raw = reader.rawContent(at: index), known.insert(entry.path).inserted else { continue }
            entries.append(Entry(
                path: entry.path, name: Data(entry.path.utf8), payload: raw.payload, method: raw.method, crc: raw.crc,
                uncompressedSize: entry.uncompressedSize, time: time, date: date, isDirectory: false
            ))
        }
    }

    /// 로컬 헤더 + 데이터 … + 중앙 디렉터리 + 끝 레코드(EOCD)
    func archiveData() throws -> Data {
        guard entries.count <= 0xFFFF else { throw ContainerFormatError.archiveTooLarge }
        let limit = Int(UInt32.max)
        var archive = Data()
        archive.reserveCapacity(entries.reduce(22) { $0 + 30 + 46 + 2 * $1.name.count + $1.payload.count })
        var central = Data()
        for entry in entries {
            let offset = archive.count
            guard offset < limit, entry.payload.count < limit, entry.uncompressedSize < limit,
                  entry.name.count <= 0xFFFF else { throw ContainerFormatError.archiveTooLarge }
            let isASCII = entry.name.allSatisfy { $0 < 0x80 }
            let flags: UInt16 = isASCII ? 0 : 0x0800
            let versionNeeded: UInt16 = entry.method == 8 || entry.isDirectory ? 20 : 10

            archive.appendLE(UInt32(0x0403_4B50))
            archive.appendLE(versionNeeded)
            archive.appendLE(flags)
            archive.appendLE(entry.method)
            archive.appendLE(entry.time)
            archive.appendLE(entry.date)
            archive.appendLE(entry.crc)
            archive.appendLE(UInt32(entry.payload.count))
            archive.appendLE(UInt32(entry.uncompressedSize))
            archive.appendLE(UInt16(entry.name.count))
            archive.appendLE(UInt16(0))  // 확장 필드 없음 (EPUB mimetype 규칙)
            archive.append(entry.name)
            archive.append(entry.payload)

            // 만든 쪽 = UNIX(3), 바깥 속성 위 16비트 = 파일 모드 (풀었을 때 0644 / 0755)
            let externalAttributes: UInt32 = entry.isDirectory ? (0o040755 << 16) | 0x10 : 0o100644 << 16
            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(0x0314))
            central.appendLE(versionNeeded)
            central.appendLE(flags)
            central.appendLE(entry.method)
            central.appendLE(entry.time)
            central.appendLE(entry.date)
            central.appendLE(entry.crc)
            central.appendLE(UInt32(entry.payload.count))
            central.appendLE(UInt32(entry.uncompressedSize))
            central.appendLE(UInt16(entry.name.count))
            central.appendLE(UInt16(0))  // 확장 필드
            central.appendLE(UInt16(0))  // 설명
            central.appendLE(UInt16(0))  // 디스크 번호
            central.appendLE(UInt16(0))  // 내부 속성
            central.appendLE(externalAttributes)
            central.appendLE(UInt32(offset))
            central.append(entry.name)
        }
        let centralOffset = archive.count
        guard centralOffset < limit, central.count < limit, centralOffset + central.count < limit else {
            throw ContainerFormatError.archiveTooLarge
        }
        archive.append(central)
        archive.appendLE(UInt32(0x0605_4B50))
        archive.appendLE(UInt16(0))  // 이 디스크
        archive.appendLE(UInt16(0))  // 중앙 디렉터리가 시작하는 디스크
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(UInt32(central.count))
        archive.appendLE(UInt32(centralOffset))
        archive.appendLE(UInt16(0))  // 설명 길이
        return archive
    }

    func write(to url: URL) throws {
        try archiveData().write(to: url, options: .atomic)
    }

    /// DOS 날짜·시각 (현지 시각). 1980 년 전은 1980-01-01 00:00, 2107 년 뒤는 2107-12-31 23:59:58 로.
    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 1980
        if year < 1980 { return (0, UInt16(1 << 5 | 1)) }
        if year > 2107 { return (UInt16(23 << 11 | 59 << 5 | 29), UInt16(127 << 9 | 12 << 5 | 31)) }
        let time = (parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2
        let day = (year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1)
        return (UInt16(time), UInt16(day))
    }
}

/// 내장 ZIP 읽기. 파일은 메모리 매핑으로 열고 항목은 요청할 때 푼다.
/// - 끝 레코드(EOCD)를 뒤에서부터 찾는다 (설명 최대 64 KiB). 크기는 중앙 디렉터리 값을 쓰므로 데이터 기술자(비트 3)가 있어도 된다.
/// - 앞에 다른 데이터가 붙은 ZIP(자동 풀림 등)은 중앙 디렉터리 위치를 다시 맞춘다.
/// - 압축 방식은 stored(0)·deflate(8) 만. 푼 뒤 크기와 CRC-32 를 확인한다.
/// - ZIP64·분할 ZIP·암호 항목은 오류. 이름은 UTF-8 플래그가 있거나 UTF-8 로 읽히면 UTF-8, 아니면 CP437. "\" 는 "/" 로 바꾼다.
struct ZipReader: Sendable {
    struct Entry: Sendable {
        let path: String
        let compressedSize: Int
        let uncompressedSize: Int
        let isDirectory: Bool
    }

    private struct Record: Sendable {
        var method: UInt16
        var flags: UInt16
        var crc: UInt32
        var localHeaderOffset: Int
    }

    let entries: [Entry]
    private let archive: Data
    private let records: [Record]
    private let exactIndex: [String: Int]
    private let foldedIndex: [String: Int]

    init(url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        let bytes = ZipBytes(data)
        let count = data.count
        guard count >= 22 else { throw ContainerFormatError.corruptArchive }

        // 끝 레코드: 서명 뒤 설명 길이가 파일 끝을 넘지 않는 마지막 것
        let lowest = max(0, count - 22 - 0xFFFF)
        var found: Int?
        var position = count - 22
        while position >= lowest {
            if bytes.u32(position) == 0x0605_4B50, let commentLength = bytes.u16(position + 20),
               position + 22 + Int(commentLength) <= count {
                found = position
                break
            }
            position -= 1
        }
        guard let end = found else { throw ContainerFormatError.corruptArchive }
        if end >= 20, bytes.u32(end - 20) == 0x0706_4B50 { throw ContainerFormatError.zip64Unsupported }
        guard let disk = bytes.u16(end + 4), let centralDisk = bytes.u16(end + 6),
              let entriesOnDisk = bytes.u16(end + 8), let totalEntries = bytes.u16(end + 10),
              let centralSize = bytes.u32(end + 12), let centralOffset = bytes.u32(end + 16) else {
            throw ContainerFormatError.corruptArchive
        }
        if totalEntries == 0xFFFF || centralSize == 0xFFFF_FFFF || centralOffset == 0xFFFF_FFFF {
            throw ContainerFormatError.zip64Unsupported
        }
        guard disk == 0, centralDisk == 0, entriesOnDisk == totalEntries else { throw ContainerFormatError.corruptArchive }

        // 앞에 붙은 데이터만큼 밀린 위치 (보통 0)
        var shift = 0
        if totalEntries > 0, bytes.u32(Int(centralOffset)) != 0x0201_4B50 {
            let actual = end - Int(centralSize)
            guard actual >= 0, bytes.u32(actual) == 0x0201_4B50 else { throw ContainerFormatError.corruptArchive }
            shift = actual - Int(centralOffset)
        }
        guard Int(centralOffset) + shift + Int(centralSize) <= end else { throw ContainerFormatError.corruptArchive }

        var entries: [Entry] = []
        var records: [Record] = []
        var exactIndex: [String: Int] = [:]
        var foldedIndex: [String: Int] = [:]
        entries.reserveCapacity(Int(totalEntries))
        records.reserveCapacity(Int(totalEntries))
        var cursor = Int(centralOffset) + shift
        for _ in 0..<Int(totalEntries) {
            guard bytes.u32(cursor) == 0x0201_4B50,
                  let flags = bytes.u16(cursor + 8), let method = bytes.u16(cursor + 10),
                  let crc = bytes.u32(cursor + 16), let compressedSize = bytes.u32(cursor + 20),
                  let uncompressedSize = bytes.u32(cursor + 24), let nameLength = bytes.u16(cursor + 28),
                  let extraLength = bytes.u16(cursor + 30), let commentLength = bytes.u16(cursor + 32),
                  let localOffset = bytes.u32(cursor + 42),
                  let nameData = bytes.slice(cursor + 46, Int(nameLength)) else {
                throw ContainerFormatError.corruptArchive
            }
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                throw ContainerFormatError.zip64Unsupported
            }
            let path = ZipReader.decodeName(nameData, utf8Flag: flags & 0x0800 != 0)
            let index = entries.count
            entries.append(Entry(
                path: path,
                compressedSize: Int(compressedSize),
                uncompressedSize: Int(uncompressedSize),
                isDirectory: path.hasSuffix("/")
            ))
            records.append(Record(method: method, flags: flags, crc: crc, localHeaderOffset: Int(localOffset) + shift))
            if exactIndex[path] == nil { exactIndex[path] = index }
            let folded = path.lowercased()
            if foldedIndex[folded] == nil { foldedIndex[folded] = index }
            cursor += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
            guard cursor <= end else { throw ContainerFormatError.corruptArchive }
        }
        self.entries = entries
        self.records = records
        self.exactIndex = exactIndex
        self.foldedIndex = foldedIndex
        self.archive = data
    }

    /// 같은 경로가 있으면 참, 없으면 대소문자를 무시하고 찾는다 (OOXML 부품 이름은 대소문자를 가리지 않는다). 앞쪽 "/" 는 무시.
    func contains(_ path: String) -> Bool {
        index(of: path) != nil
    }

    /// 항목 내용. 폴더는 빈 데이터.
    func data(for path: String) throws -> Data {
        guard let index = index(of: path) else { throw ContainerFormatError.missingEntry(path) }
        let entry = entries[index]
        let record = records[index]
        if record.flags & 0x0001 != 0 { throw ContainerFormatError.encryptedEntry(entry.path) }
        guard record.method == 0 || record.method == 8 else {
            throw ContainerFormatError.unsupportedCompression(path: entry.path, method: Int(record.method))
        }
        guard let payload = payload(at: index) else { throw ContainerFormatError.corruptArchive }
        let content: Data
        if record.method == 0 {
            guard entry.compressedSize == entry.uncompressedSize else { throw ContainerFormatError.corruptEntry(entry.path) }
            content = payload
        } else {
            // deflate 는 많아야 약 1032:1 로 줄어든다. 그보다 큰 기록은 거짓 (메모리 폭탄 방지).
            guard entry.uncompressedSize <= entry.compressedSize * 1032 + 64,
                  let inflated = ZipDeflate.decompress(payload, expectedSize: entry.uncompressedSize) else {
                throw ContainerFormatError.corruptEntry(entry.path)
            }
            content = inflated
        }
        guard ZipCRC32.checksum(content) == record.crc else { throw ContainerFormatError.checksumMismatch(entry.path) }
        return content
    }

    /// 부품 하나만 바꾼 묶음. 나머지는 풀지 않고 옮긴다 (`copyEntries`).
    func archiveData(replacing part: String, with data: Data, omitting isOmitted: (String) -> Bool = { _ in false }) throws -> Data {
        var writer = ZipWriter()
        writer.copyEntries(of: self) { !isOmitted($0) && $0.lowercased() != part.lowercased() }
        writer.addFile(part, data: data, compress: false)
        return try writer.archiveData()
    }

    /// 풀지 않은 내용. 암호 항목이거나 자리가 틀리면 nil.
    fileprivate func rawContent(at index: Int) -> (payload: Data, method: UInt16, crc: UInt32)? {
        let record = records[index]
        guard record.flags & 0x0001 == 0, let payload = payload(at: index) else { return nil }
        return (payload, record.method, record.crc)
    }

    /// 압축된 바이트 (로컬 헤더 바로 뒤)
    private func payload(at index: Int) -> Data? {
        let bytes = ZipBytes(archive)
        let local = records[index].localHeaderOffset
        guard bytes.u32(local) == 0x0403_4B50, let nameLength = bytes.u16(local + 26), let extraLength = bytes.u16(local + 28) else { return nil }
        return bytes.slice(local + 30 + Int(nameLength) + Int(extraLength), entries[index].compressedSize)
    }

    private func index(of path: String) -> Int? {
        var path = path.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") { path.removeFirst() }
        return exactIndex[path] ?? foldedIndex[path.lowercased()]
    }

    private static func decodeName(_ data: Data, utf8Flag: Bool) -> String {
        let name: String
        if let utf8 = String(data: data, encoding: .utf8) {
            name = utf8
        } else if utf8Flag {
            name = String(decoding: data, as: UTF8.self)
        } else {
            let cp437 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))
            name = String(data: data, encoding: String.Encoding(rawValue: cp437)) ?? String(decoding: data, as: UTF8.self)
        }
        return name.replacingOccurrences(of: "\\", with: "/")
    }
}

// MARK: - 바이트 도우미

/// 경계를 확인하며 읽는 작은 리틀 엔디언 뷰 (Data 조각의 startIndex 를 반영)
private struct ZipBytes {
    let data: Data
    let base: Int
    let count: Int

    init(_ data: Data) {
        self.data = data
        self.base = data.startIndex
        self.count = data.count
    }

    func u16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(data[base + offset]) | UInt16(data[base + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(data[base + offset]) | UInt32(data[base + offset + 1]) << 8
            | UInt32(data[base + offset + 2]) << 16 | UInt32(data[base + offset + 3]) << 24
    }

    func slice(_ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset + length <= count else { return nil }
        return data.subdata(in: (base + offset)..<(base + offset + length))
    }
}

extension Data {
    /// 정수를 리틀 엔디언으로 덧붙인다
    fileprivate mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

/// CRC-32 (IEEE 802.3, 다항식 0xEDB88320, 표 방식) — ZIP 항목 검사용
enum ZipCRC32 {
    static let table: [UInt32] = (0..<256).map { value -> UInt32 in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 != 0 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        return crc
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                for byte in buffer {
                    crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

/// raw DEFLATE (RFC 1951) — Compression 프레임워크의 COMPRESSION_ZLIB 는 헤더 없는 deflate 다
enum ZipDeflate {
    /// 압축 결과가 원본보다 작을 때만 돌려준다 (아니면 nil → 저장)
    static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(destinationBase, capacity, sourceBase, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        output.count = written
        return output
    }

    /// 정확히 `expectedSize` 바이트로 풀릴 때만 돌려준다
    static func decompress(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize >= 0 else { return nil }
        guard !data.isEmpty else { return expectedSize == 0 ? Data() : nil }
        // 한 바이트 더 받아 기록보다 길게 풀리는 것도 잡는다
        let capacity = expectedSize + 1
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return compression_decode_buffer(destinationBase, capacity, sourceBase, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { return nil }
        output.count = written
        return output
    }
}
