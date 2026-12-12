import Foundation

nonisolated struct ZmxIPCFrame: Equatable, Sendable {
  static let protocolVersion: UInt8 = 1
  static let reservedHeaderBytes: [UInt8] = [0, 0]
  static let tailRequest = ZmxIPCFrame(tag: ZmxIPCTag.tail, payload: [])

  let tag: UInt8
  let payload: [UInt8]

  var encoded: [UInt8] {
    let length = ZmxIPCFrameDecoder.littleEndianBytes(of: UInt32(payload.count))
    return [tag, Self.protocolVersion] + Self.reservedHeaderBytes + length + payload
  }
}

nonisolated enum ZmxIPCTag {
  static let output: UInt8 = 1
  static let tail: UInt8 = 23
}

nonisolated struct ZmxIPCFrameDecoder {
  static let headerSize = 8
  static let lengthOffsetInHeader = 4

  static let maxPayloadSize = 1 << 20

  enum DecodeError: Error, Equatable {
    case payloadTooLarge(UInt32)
  }

  private var buffer: [UInt8] = []

  mutating func decode(_ bytes: [UInt8]) throws -> [ZmxIPCFrame] {
    buffer.append(contentsOf: bytes)

    var frames: [ZmxIPCFrame] = []
    var offset = 0
    while buffer.count - offset >= Self.headerSize {
      let length = Self.readLittleEndianUInt32(buffer, at: offset + Self.lengthOffsetInHeader)
      guard length <= Self.maxPayloadSize else {
        throw DecodeError.payloadTooLarge(length)
      }

      let total = Self.headerSize + Int(length)
      guard buffer.count - offset >= total else { break }

      let payloadStart = offset + Self.headerSize
      frames.append(
        ZmxIPCFrame(
          tag: buffer[offset],
          payload: Array(buffer[payloadStart..<(payloadStart + Int(length))])
        )
      )

      offset += total
    }

    if offset > 0 { buffer.removeFirst(offset) }
    return frames
  }

  static func littleEndianBytes(of value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian, Array.init)
  }

  private static func readLittleEndianUInt32(_ bytes: [UInt8], at index: Int) -> UInt32 {
    bytes[index..<(index + 4)].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  }
}
