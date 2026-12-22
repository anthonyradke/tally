import ImageIO
import PDFKit
import SwiftUI

struct ReceiptFrame: Identifiable, Sendable {
  let id = UUID()
  let data: Data
  let thumbnail: UIImage
  let pages: Int
  static let limit = 12 * 1024 * 1024

  static func read(_ url: URL) throws -> Self {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: limit + 1) else { throw Failure("This file is empty.") }
    return try prepare(data)
  }

  static func prepare(_ data: Data) throws -> Self {
    if data.starts(with: "%PDF-".utf8) {
      guard data.count <= limit else { throw Failure("Choose a PDF up to 12 MB.") }
      let pdf = try document(data)
      guard let cover = pdf.page(at: 0) else { throw Failure("This PDF has no pages.") }
      return Self(data: data, thumbnail: cover.thumbnail(of: CGSize(width: 260, height: 360), for: .cropBox),
                  pages: pdf.pageCount)
    }
    let image = try downsample(data, size: 2600)
    guard let jpeg = image.jpegData(compressionQuality: 0.85) else { throw Failure("Can’t read this photo.") }
    return Self(data: jpeg, thumbnail: try downsample(jpeg, size: 360), pages: 1)
  }

  static func downsample(_ data: Data, size: Int) throws -> UIImage {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: size,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw Failure("Choose a readable photo or PDF.") }
    return UIImage(cgImage: cg)
  }

  static func document(_ data: Data) throws -> PDFDocument {
    if data.starts(with: "%PDF-".utf8) {
      guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
        throw Failure("Choose a readable, unlocked PDF.")
      }
      return pdf
    }
    guard let page = PDFPage(image: try downsample(data, size: 3000)) else {
      throw Failure("This image can’t be displayed.")
    }
    let pdf = PDFDocument()
    pdf.insert(page, at: 0)
    return pdf
  }

  // The ledger stores one file per entry. Preserve a single PDF verbatim, including annotations.
  static func pack(_ frames: [Self]) throws -> Data {
    guard let first = frames.first else { throw Failure("Add a photo or file first.") }
    let file: Data
    if frames.count == 1 {
      file = first.data
    } else {
      let result = PDFDocument()
      for frame in frames {
        let source = try document(frame.data)
        for index in 0..<source.pageCount {
          guard let page = source.page(at: index), let copy = page.copy() as? PDFPage else {
            throw Failure("A page couldn’t be included. Check the original file.")
          }
          result.insert(copy, at: result.pageCount)
        }
      }
      guard let pdf = result.dataRepresentation(),
        PDFDocument(data: pdf)?.pageCount == frames.reduce(0, { $0 + $1.pages })
      else { throw Failure("Couldn’t combine all the pages. Your draft is still here.") }
      file = pdf
    }
    guard file.count <= limit else {
      throw Failure("This receipt is over 12 MB. Remove a frame or choose smaller files.")
    }
    return file
  }
}

struct ReceiptPreview: UIViewRepresentable {
  let document: PDFDocument
  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.document = document
    view.autoScales = true
    return view
  }
  func updateUIView(_ view: PDFView, context: Context) {
    if view.document !== document {
      view.document = document
      view.autoScales = true
    }
  }
}

extension Client {
  func changeReceipt(for entry: Entry, file: Data?) async throws -> Entry {
    let path = "transactions/\(entry.id)"
    var current = try await get(path, Entry.self)
    guard current == entry, let revision = current.revision else {
      throw Failure("This transaction changed. Review it before saving.", 409)
    }
    var request = try self.request(path + "/receipt", file == nil ? "DELETE" : "POST",
                                   query: ["expected_revision": revision])
    if let file {
      let pdf = file.starts(with: "%PDF-".utf8)
      let name = pdf ? "receipt.pdf" : "receipt.jpg"
      let type = pdf ? "application/pdf" : "image/jpeg"
      let boundary = UUID().uuidString
      request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
      var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(type)\r\n\r\n".utf8)
      body.append(file)
      body.append(Data("\r\n--\(boundary)--\r\n".utf8))
      request.httpBody = body
      struct Attachment: Decodable { let receipt: String }
      current.receipt = try await decode(request, Attachment.self).receipt
    } else {
      _ = try await send(request)
      current.receipt = nil
    }
    // Never reuse the old revision. Detail reloads the committed entry after dismissing.
    current.revision = nil
    return current
  }
}
