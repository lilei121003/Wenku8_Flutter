import Foundation

/// Safe source-preview fallback for the omitted folder scanner implementation.
/// Every state-changing action fails explicitly instead of reporting success.
final class BookFolderScanner {
  private let stateFile: URL
  private let documentsDirectory: URL

  init(stateFile: URL, documentsDirectory: URL) throws {
    self.stateFile = stateFile
    self.documentsDirectory = documentsDirectory
  }

  func info() throws -> [String: Any] {
    [
      "name": documentsDirectory.lastPathComponent,
      "automatic": false,
      "readable": false,
    ]
  }

  func selectApplicationDocuments() throws -> [String: Any] {
    try info()
  }

  func formats() throws -> [String] {
    ["txt", "epub"]
  }

  func setFormats(_ extensions: [String]) throws {}

  func setAutomatic(_ value: Bool) throws {
    if value { try unavailable() }
  }

  func disconnect() throws {}

  func scan() throws -> [String: Any] {
    try unavailable()
  }

  func select(_ url: URL) throws -> [String: Any] {
    try unavailable()
  }

  func stage(_ token: String, documents: ManagedBookDocuments) throws -> [String: Any] {
    try unavailable()
  }

  func link(_ token: String, documents: LinkedBookDocuments) throws -> [String: Any] {
    try unavailable()
  }

  func markImported(_ token: String) throws {}

  func finish() throws {}

  private func unavailable() throws -> Never {
    throw BookDocumentFailure(
      code: "folder_scan_unavailable",
      message: "此构建未包含文件夹自动扫描"
    )
  }
}
