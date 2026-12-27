import CryptoKit
import Darwin
import Foundation

/// Tells whether a file changed while it was being read.
struct VerifiedFileIdentity: Equatable, Sendable {
  let size: Int64
  let modificationNanoseconds: Int64
  let changeNanoseconds: Int64
  let inode: UInt64
  let device: UInt64
  static func read(_ file: FileHandle) throws -> Self {
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else {
      throw DemucsError.invalidCache("Could not read model file identity")
    }
    func nanos(_ time: timespec) throws -> Int64 {
      let product = Int64(time.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
      let sum = product.partialValue.addingReportingOverflow(Int64(time.tv_nsec))
      guard !product.overflow, !sum.overflow else {
        throw DemucsError.invalidCache("Model file timestamp exceeds receipt range")
      }
      return sum.partialValue
    }
    return try Self(
      size: info.st_size, modificationNanoseconds: nanos(info.st_mtimespec),
      changeNanoseconds: nanos(info.st_ctimespec), inode: info.st_ino,
      device: UInt64(UInt32(bitPattern: info.st_dev)))
  }
  static func read(_ url: URL) throws -> Self {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try read(file)
  }
}
func verifyModelFile(_ url: URL, digest: String) throws -> VerifiedFileIdentity {
  let file = try FileHandle(forReadingFrom: url)
  defer { try? file.close() }
  let identity = try VerifiedFileIdentity.read(file)
  var hash = SHA256()
  while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
    hash.update(data: data)
  }
  guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
    throw DemucsError.invalidCache("Safetensors SHA-256 mismatch for \(url.lastPathComponent)")
  }
  guard try VerifiedFileIdentity.read(file) == identity,
    try VerifiedFileIdentity.read(url) == identity
  else { throw DemucsError.invalidCache("Model file changed during validation") }
  return identity
}
