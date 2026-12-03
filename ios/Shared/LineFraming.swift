import Foundation

/// Newline-delimited JSON framing for protocol v1.
///
/// Sending: every message is one JSON object followed by `\n`; the bytes of one
/// or more messages are concatenated and cut into chunks no larger than the
/// negotiated payload size (ATT MTU - 3). Receiving: chunks are appended to a
/// buffer and complete lines are split off on `\n`. A chunk may hold the end of
/// one message and the start of the next, or several whole messages.
public enum LineFraming {
    public static let newline: UInt8 = 0x0A

    /// Splits already-terminated bytes into chunks of at most `maxChunk` bytes.
    public static func chunk(_ bytes: Data, maxChunk: Int) -> [Data] {
        let size = max(1, maxChunk)
        guard !bytes.isEmpty else { return [] }
        var out: [Data] = []
        out.reserveCapacity(bytes.count / size + 1)
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes.index(start, offsetBy: size, limitedBy: bytes.endIndex) ?? bytes.endIndex
            out.append(Data(bytes[start..<end]))
            start = end
        }
        return out
    }

    /// Terminates each message with `\n`, concatenates, and chunks to `maxChunk`.
    /// Several short messages share a chunk; long ones span several chunks.
    public static func frame(_ messages: [Data], maxChunk: Int) -> [Data] {
        var all = Data()
        for m in messages {
            all.append(m)
            all.append(newline)
        }
        return chunk(all, maxChunk: maxChunk)
    }

    public static func frame<T: Encodable>(_ value: T, maxChunk: Int) throws -> [Data] {
        frame([try ProtocolJSON.encode(value)], maxChunk: maxChunk)
    }
}

/// Reassembles newline-delimited messages from arbitrary chunks.
public struct LineAssembler: Sendable {
    /// A single line longer than this is junk (or a lost newline); it is dropped
    /// so a broken sender cannot grow the buffer forever.
    public let maxLineBytes: Int
    private var buffer = Data()
    public private(set) var droppedBytes = 0

    public init(maxLineBytes: Int = 64 * 1024) {
        self.maxLineBytes = maxLineBytes
    }

    public var pendingByteCount: Int { buffer.count }

    /// Appends a chunk and returns every complete line it finished (without the
    /// `\n`, with a trailing `\r` trimmed). Empty lines are skipped.
    public mutating func append(_ chunk: Data) -> [Data] {
        buffer.append(chunk)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: LineFraming.newline) {
            var line = Data(buffer[buffer.startIndex..<nl])
            buffer = Data(buffer[buffer.index(after: nl)...])
            if line.last == 0x0D { line.removeLast() }
            if !line.isEmpty && line.count <= maxLineBytes { lines.append(line) }
            else if line.count > maxLineBytes { droppedBytes += line.count }
        }
        if buffer.count > maxLineBytes {
            droppedBytes += buffer.count
            buffer.removeAll()
        }
        return lines
    }

    /// Forgets a half-received line (call on disconnect: the rest will never come).
    public mutating func reset() {
        buffer.removeAll()
    }
}
