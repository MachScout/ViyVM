import Foundation

/// One unit on the wire: 4 bytes of content length (big-endian), 1 byte of type, content.
public enum Frame: Equatable, Sendable {
    case json(Data)
    /// Part of a binary stream. An empty part ends the stream.
    case chunk(stream: UInt32, Data)

    /// Two outputs of a command, 1 MiB each, fit even when every byte has to be escaped.
    public static let maxJSON = 16 << 20
    public static let maxChunk = 64 << 10
    static let headerSize = 5

    public func encoded() throws -> Data {
        let type: UInt8, content: Data
        switch self {
        case .json(let d):
            guard d.count <= Self.maxJSON else { throw FrameError.tooLong(d.count) }
            (type, content) = (0, d)
        case .chunk(let stream, let d):
            guard d.count <= Self.maxChunk else { throw FrameError.tooLong(d.count) }
            (type, content) = (1, Self.bigEndian(stream) + d)
        }
        return Self.bigEndian(UInt32(content.count)) + [type] + content
    }

    /// Splits data into stream parts, with the ending empty part.
    public static func chunks(_ data: Data, stream: UInt32) -> [Frame] {
        var out: [Frame] = [], i = data.startIndex
        while i < data.endIndex {
            let j = data.index(i, offsetBy: maxChunk, limitedBy: data.endIndex) ?? data.endIndex
            out.append(.chunk(stream: stream, Data(data[i..<j])))
            i = j
        }
        return out + [.chunk(stream: stream, Data())]
    }

    static func bigEndian(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
}

/// The peer broke the framing; the connection has to be closed.
public enum FrameError: Error, Equatable {
    case tooLong(Int)
    case unknownType(UInt8)
    case shortChunk
}

/// Turns received bytes into frames, whatever way they were split.
public struct FrameDecoder: Sendable {
    private var buffer = Data()
    var isEmpty: Bool { buffer.isEmpty }

    public init() {}

    public mutating func push(_ data: Data) throws -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= Frame.headerSize {
            let head = [UInt8](buffer.prefix(Frame.headerSize))
            let length = head[0..<4].reduce(0) { $0 << 8 | Int($1) }
            // Checked before the content arrives, so a bad length never makes us wait or allocate.
            switch head[4] {
            case 0: guard length <= Frame.maxJSON else { throw FrameError.tooLong(length) }
            case 1:
                guard length >= 4 else { throw FrameError.shortChunk }
                guard length <= Frame.maxChunk + 4 else { throw FrameError.tooLong(length) }
            default: throw FrameError.unknownType(head[4])
            }
            guard buffer.count >= Frame.headerSize + length else { break }
            let content = Data(buffer.dropFirst(Frame.headerSize).prefix(length))
            buffer = Data(buffer.dropFirst(Frame.headerSize + length))
            if head[4] == 0 {
                frames.append(.json(content))
            } else {
                let stream = content.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                frames.append(.chunk(stream: stream, Data(content.dropFirst(4))))
            }
        }
        return frames
    }
}
