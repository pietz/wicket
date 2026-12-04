import CryptoKit
import Foundation

struct CatalogIndex: Sendable {
  struct Index: Decodable, Sendable {
    let serial: UInt64
    let entries: [Catalog.Entry]
  }

  fileprivate struct Signed: Codable {
    let data: Data
    let signature: Data
  }

  let index: Index
  private let signed: Signed?
  static let empty = Self(index: Index(serial: 0, entries: []), signed: nil)

  private init(index: Index, signed: Signed?) {
    self.index = index
    self.signed = signed
  }

  fileprivate static let appVersionKey = CodingUserInfoKey(rawValue: "catalogAppVersion")!

  init(data: Data, appVersion: ExtensionVersion?) throws {
    self.init(index: try Self.decode(data, appVersion: appVersion), signed: nil)
  }

  private static func decode(_ data: Data, appVersion: ExtensionVersion?) throws -> Index {
    let decoder = JSONDecoder()
    decoder.userInfo[appVersionKey] = appVersion
    return try decoder.decode(Index.self, from: data)
  }

  func newest(_ other: Self) -> Self {
    other.index.serial > index.serial ? other : self
  }

  struct Feed: Sendable {
    static var official: Self? {
      guard Edition.current.updates,
        let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
        let raw = Data(base64Encoded: encoded),
        let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
      else { return nil }
      return Self(
        url: URL(string: "https://pietz.github.io/wicket/extensions/extensions.json")!, key: key)
    }

    let url: URL
    let key: Curve25519.Signing.PublicKey
    var appVersion: ExtensionVersion?
    var fetch: @Sendable (URL) async throws -> Data = { url in
      let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        throw URLError(.badServerResponse)
      }
      return data
    }

    private func verified(_ signed: Signed) -> CatalogIndex? {
      guard key.isValidSignature(signed.signature, for: signed.data),
        let index = try? CatalogIndex.decode(signed.data, appVersion: appVersion), index.serial > 0
      else { return nil }
      return CatalogIndex(index: index, signed: signed)
    }

    private func verified(data: Data, detached: Data) -> CatalogIndex? {
      guard
        let signature = Data(
          base64Encoded: String(decoding: detached, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines))
      else { return nil }
      return verified(Signed(data: data, signature: signature))
    }

    func bundled(at url: URL) -> CatalogIndex? {
      guard let data = try? Data(contentsOf: url),
        let detached = try? Data(contentsOf: url.appendingPathExtension("sig"))
      else { return nil }
      return verified(data: data, detached: detached)
    }

    func download() async -> CatalogIndex? {
      do {
        async let data = fetch(url)
        async let detached = fetch(url.appendingPathExtension("sig"))
        return try await verified(data: data, detached: detached)
      } catch {
        return nil
      }
    }

    private func cache(in folder: URL) -> URL { folder.appending(path: "extensions-cache.json") }

    func cached(in folder: URL) -> CatalogIndex? {
      guard let data = try? Data(contentsOf: cache(in: folder)),
        let signed = try? JSONDecoder().decode(Signed.self, from: data)
      else { return nil }
      return verified(signed)
    }

    /// Keep the signed bytes and signature in one atomic write. Recheck the serial under lock in
    /// case another Wicket using this folder saved a newer index during the fetch.
    func save(_ current: CatalogIndex, remote: CatalogIndex?, in folder: URL) -> CatalogIndex {
      guard current.signed != nil || remote != nil,
        (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
      else { return current }
      let descriptor = open(folder.path, O_RDONLY)
      guard descriptor >= 0 else { return current }
      defer { close(descriptor) }
      guard flock(descriptor, LOCK_EX) == 0 else { return current }
      let cached = cached(in: folder) ?? .empty
      let fallback = current.newest(cached)
      let latest = remote.map { fallback.newest($0) } ?? fallback
      if latest.index.serial > cached.index.serial, let signed = latest.signed {
        do {
          try JSONEncoder().encode(signed).write(to: cache(in: folder), options: .atomic)
        } catch {
          return fallback
        }
      }
      return latest
    }
  }
}

extension CatalogIndex.Index {
  private enum CodingKeys: String, CodingKey { case serial, entries }
  private enum EntryKeys: String, CodingKey { case id, minimumApp }

  init(from decoder: any Decoder) throws {
    let index = try decoder.container(keyedBy: CodingKeys.self)
    serial = try index.decode(UInt64.self, forKey: .serial)
    let appVersion = decoder.userInfo[CatalogIndex.appVersionKey] as? ExtensionVersion
    var rows = try index.nestedUnkeyedContainer(forKey: .entries)
    var ids: Set<String> = []
    var entries: [Catalog.Entry] = []
    while !rows.isAtEnd {
      let row = try rows.superDecoder()
      guard let header = try? row.container(keyedBy: EntryKeys.self),
        let id = try? header.decode(String.self, forKey: .id)
      else { continue }
      guard ids.insert(id).inserted else {
        throw DecodingError.dataCorruptedError(forKey: .id, in: header, debugDescription: "Duplicate ID")
      }
      do {
        if let minimum = try header.decodeIfPresent(ExtensionVersion.self, forKey: .minimumApp),
          appVersion.map({ $0.precedes(minimum) }) ?? true
        {
          continue
        }
        entries.append(try Catalog.Entry(from: row))
      } catch {
        // A manifest from a newer Wicket must not hide compatible entries.
        continue
      }
    }
    self.entries = entries
  }
}
