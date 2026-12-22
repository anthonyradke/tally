import PDFKit
import UIKit
import XCTest

@testable import Tally

final class ReceiptTests: XCTestCase {
  @MainActor private func frame(_ width: CGFloat, _ height: CGFloat) throws -> ReceiptFrame {
    let size = CGSize(width: width, height: height)
    let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { renderer in
      UIColor.white.setFill()
      renderer.fill(CGRect(origin: .zero, size: size))
    }
    return try ReceiptFrame.prepare(data)
  }

  @MainActor func testFrameOrderRemovalAndUndo() throws {
    let portrait = try frame(80, 140)
    let landscape = try frame(140, 80)
    let square = try frame(100, 100)
    var draft = ReceiptDraft()
    draft.frames = [portrait, landscape, square]
    draft.move(square.id, to: 0)
    draft.move(square.id, to: -1)
    draft.move(UUID(), to: 1)
    XCTAssertEqual(draft.frames.map(\.id), [square.id, portrait.id, landscape.id])
    draft.remove(portrait.id)
    XCTAssertEqual(draft.frames.map(\.id), [square.id, landscape.id])
    draft.remove(landscape.id)
    draft.undo()
    draft.undo()
    draft.undo()
    XCTAssertFalse(draft.canUndo)
    draft.move(square.id, to: 2)
    XCTAssertEqual(draft.frames.map(\.id), [portrait.id, landscape.id, square.id])
  }

  @MainActor func testPDFKeepsEveryFrameInOrderAndSingleFilesArePreserved() throws {
    let portrait = try frame(80, 140)
    let landscape = try frame(140, 80)
    XCTAssertEqual(try ReceiptFrame.pack([portrait]), portrait.data)
    let pair = try ReceiptFrame.prepare(ReceiptFrame.pack([landscape, portrait]))
    XCTAssertEqual(pair.pages, 2)
    XCTAssertEqual(try ReceiptFrame.pack([pair]), pair.data)
    let pdf = try ReceiptFrame.document(ReceiptFrame.pack([portrait, pair]))
    XCTAssertEqual(pdf.pageCount, 3)
    let orientations = try (0..<pdf.pageCount).map { index in
      let bounds = try XCTUnwrap(pdf.page(at: index)).bounds(for: .mediaBox)
      return bounds.width > bounds.height
    }
    XCTAssertEqual(orientations, [false, true, false])
    XCTAssertThrowsError(try ReceiptFrame.pack([]))
    XCTAssertThrowsError(try ReceiptFrame.prepare(Data("%PDF-invalid".utf8)))
    XCTAssertThrowsError(try ReceiptFrame.prepare(Data()))
  }

  func testGalleryKeepsIDsForDuplicateMerchantsAndDates() throws {
    let rows = try JSONDecoder().decode([ReceiptRecord].self, from: Data("""
      [{"id":9,"date":"2025-12-31","what":"Shop","receipt":"a.jpg"},
       {"id":20,"date":"2026-01-01","what":"Shop","receipt":"b.pdf"},
       {"id":18,"date":"2026-01-01","what":"Shop","receipt":"c.jpg"}]
      """.utf8))
    let groups = ReceiptRecord.months(rows)
    XCTAssertEqual(groups.map(\.id), ["2026-01", "2025-12"])
    XCTAssertEqual(groups.first?.records.map(\.id), [20, 18])
  }
}
