import Foundation

/// Source-preview fallback for native Kindle and PDF conversion.
final class NativeBookConversion {
  private let documents: ManagedBookDocuments
  private let portableRoot: URL

  init(documents: ManagedBookDocuments, portableRoot: URL) throws {
    self.documents = documents
    self.portableRoot = portableRoot
  }

  func extractKindle(_ path: String, output: String) throws -> Any {
    try unavailable()
  }

  func extractPdf(_ path: String, output: String, name: String) throws {
    try unavailable()
  }

  private func unavailable() throws -> Never {
    throw BookDocumentFailure(
      code: "format_unavailable",
      message: "此构建未包含 Kindle 或 PDF 原生转换"
    )
  }
}
