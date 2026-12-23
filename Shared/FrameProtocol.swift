// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Length-prefixed binary framing for the loopback TCP frame bridge.
///
/// Frames each message as a fixed 5-byte header followed by an exact-length payload so the
/// receiver can reassemble JPEG keyframes and control messages from an arbitrarily-chunked stream.
///
/// Wire format per message:
/// ```
/// [1 byte: type][4 bytes: payload length, big-endian UInt32][payload bytes...]
/// ```
enum FrameProtocol {

    /// Message kind. Kept as a raw `UInt8` so unknown future types fail loudly rather than silently.
    enum MessageType: UInt8 {
        case frame = 0x01    // payload is full-resolution JPEG bytes for one kept keyframe
        case control = 0x02  // payload is UTF-8 control text (e.g. "finished 12")
    }

    /// A fully-decoded message.
    struct Message: Equatable {
        let type: MessageType
        let payload: Data
    }

    /// Header size in bytes: 1 type + 4 length.
    static let headerSize = 5

    /// Safety cap on a single payload (32 MiB), accommodating noisy high-resolution iPhone / iPad
    /// JPEG frames while still rejecting corrupt/desynced length headers without huge allocations.
    static let maxPayloadSize: UInt32 = 32 * 1024 * 1024

    /// Safety cap on a single control message payload (4 KiB).
    static let maxControlPayloadSize: UInt32 = 4096

    /// Maximum allowed payload size for the given message type.
    static func maxPayloadSize(for type: MessageType) -> UInt32 {
        switch type {
        case .frame: return maxPayloadSize
        case .control: return maxControlPayloadSize
        }
    }

    // MARK: - Encoding

    /// Encodes one message into a self-delimiting byte blob ready for `NWConnection.send`.
    static func encode(type: MessageType, payload: Data) -> Data {
        let clampedCount = min(payload.count, Int(UInt32.max))
        let body = payload.count > clampedCount ? payload.prefix(clampedCount) : payload[...]
        var out = Data(capacity: headerSize + clampedCount)
        out.append(type.rawValue)
        var lengthBE = UInt32(clampedCount).bigEndian
        withUnsafeBytes(of: &lengthBE) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    /// Encodes one message only if `payload.count <= maxPayloadSize(for: type)`.
    static func encodeIfValid(type: MessageType, payload: Data) -> Data? {
        guard payload.count <= Int(maxPayloadSize(for: type)) else { return nil }
        return encode(type: type, payload: payload)
    }

    /// Encodes a control text line only if its UTF-8 bytes fit within `maxControlPayloadSize`.
    static func encodeControlIfValid(_ text: String) -> Data? {
        encodeIfValid(type: .control, payload: Data(text.utf8))
    }

    /// Convenience: encode a control text line, clamping oversized text on a valid UTF-8 boundary
    /// so the header length and payload bytes always match.
    static func encodeControl(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        if utf8.count <= Int(maxControlPayloadSize) {
            return encode(type: .control, payload: utf8)
        }
        return encode(type: .control, payload: truncateUTF8(text, maxBytes: Int(maxControlPayloadSize)))
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> Data {
        var out = Data()
        out.reserveCapacity(maxBytes)
        for scalar in text.unicodeScalars {
            let bytes = Array(scalar.utf8)
            guard out.count + bytes.count <= maxBytes else { break }
            out.append(contentsOf: bytes)
        }
        return out
    }

    // MARK: - Decoding

    /// Reasons a stream cannot be decoded. Surfaced so the receiver can reset rather than hang.
    enum DecodeError: Error, Equatable {
        case unknownType(UInt8)
        case payloadTooLarge(UInt32)
    }

    /// Incremental decoder over a chunked byte stream.
    ///
    /// Feed it whatever bytes arrive (`push`), get back zero or more complete `Message`s. Partial
    /// headers/payloads are buffered until the rest arrives. Not thread-safe; drive it from one
    /// queue (the connection's receive callback).
    final class Decoder {
        private var buffer = Data()

        /// Appends bytes and returns every complete message now available.
        /// - Throws: `DecodeError` if the stream declares an unknown type or an oversized payload;
        ///   the caller should treat that as fatal for the connection (drop it).
        func push(_ bytes: Data) throws -> [Message] {
            buffer.append(bytes)
            var messages: [Message] = []

            while true {
                guard buffer.count >= headerSize else { break }

                let typeByte = buffer[buffer.startIndex]
                guard let type = MessageType(rawValue: typeByte) else {
                    throw DecodeError.unknownType(typeByte)
                }

                let length = readLength(at: buffer.startIndex + 1)
                guard length <= FrameProtocol.maxPayloadSize(for: type) else {
                    throw DecodeError.payloadTooLarge(length)
                }

                let total = headerSize + Int(length)
                guard buffer.count >= total else { break } // payload not fully arrived yet

                let payloadStart = buffer.startIndex + headerSize
                let payload = buffer.subdata(in: payloadStart..<(payloadStart + Int(length)))
                messages.append(Message(type: type, payload: payload))

                buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + total))
                if buffer.isEmpty {
                    buffer.removeAll(keepingCapacity: false)
                }
            }

            return messages
        }

        /// Drops any buffered partial bytes (e.g. after an error or on reconnect).
        func reset() {
            buffer.removeAll(keepingCapacity: false)
        }

        /// Reads a big-endian UInt32 at an absolute index, independent of `Data`'s slice offset.
        private func readLength(at index: Data.Index) -> UInt32 {
            var value: UInt32 = 0
            for offset in 0..<4 {
                value = (value << 8) | UInt32(buffer[index + offset])
            }
            return value
        }
    }
}
