import Foundation

/// Only fixed codes leave the extension. Transport errors may contain the entire request URL.
enum NetworkFailure: String, Error {
  case timeout, offline, connection, rateLimited, httpClient, httpServer, invalidResponse

  init(_ error: any Error) {
    switch error {
    case let failure as NetworkFailure: self = failure
    case let error as URLError:
      switch error.code {
      case .timedOut: self = .timeout
      case .notConnectedToInternet: self = .offline
      default: self = .connection
      }
    case is DecodingError: self = .invalidResponse
    default: self = .connection
    }
  }

  static func check(_ response: URLResponse) throws {
    switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
    case 200: return
    case 429: throw Self.rateLimited
    case 400...499: throw Self.httpClient
    case 500...599: throw Self.httpServer
    default: throw Self.invalidResponse
    }
  }

  func reporting(in view: String) -> String {
    #"{"diagnostic":"\#(rawValue)","# + view.dropFirst()
  }
}
