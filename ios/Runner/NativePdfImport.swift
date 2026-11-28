import Foundation

/// Shared path-extension and size policy for local book imports.
enum BookImportFormatPolicy {
  static let extensions: Set<String> = [
    "txt", "epub", "mobi", "azw", "azw3", "prc", "fb2", "pdf",
    "doc", "docx", "rtf", "html", "htm", "xhtml", "md", "markdown", "zip",
  ]

  static func byteLimit(_ extension: String) -> Int {
    switch `extension`.lowercased() {
    case "epub", "pdf", "docx", "zip":
      return 512 * 1024 * 1024
    case "mobi", "azw", "azw3", "prc":
      return 256 * 1024 * 1024
    case "html", "htm", "xhtml", "md", "markdown":
      return 32 * 1024 * 1024
    default:
      return 128 * 1024 * 1024
    }
  }
}
