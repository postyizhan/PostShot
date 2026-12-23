// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
import CoreGraphics
@testable import PostShot

final class PDFExportTests: XCTestCase {

    func testPDFMetadataDoesNotSupportPhotoLibrary() {
        XCTAssertFalse(ExportFormat.pdf.supportsPhotoLibrary)
        XCTAssertEqual(ExportFormat.pdf.fileExtension, "pdf")
        XCTAssertEqual(ImageExporter.ImageFormat.pdf.fileExtension, "pdf")
    }

    func testExportNormalLongScreenshotProducesSinglePagePDF() throws {
        let image = makeTestImage(width: 360, height: 2_000)
        let data = try ImageExporter.export(image, as: .pdf)

        XCTAssertFalse(data.isEmpty)
        XCTAssertEqual(data.prefix(5), Data("%PDF-".utf8))

        let document = try XCTUnwrap(makePDFDocument(from: data))
        XCTAssertEqual(document.numberOfPages, 1)

        let page = try XCTUnwrap(document.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        XCTAssertEqual(box.width, 595.0, accuracy: 0.5)
        XCTAssertEqual(box.height, 595.0 * 2_000.0 / 360.0, accuracy: 0.5)
    }

    func testExportUltraTallImagePaginatesCleanly() throws {
        let image = makeTestImage(width: 100, height: 3_000)
        let data = try ImageExporter.export(image, as: .pdf)

        XCTAssertFalse(data.isEmpty)
        XCTAssertEqual(data.prefix(5), Data("%PDF-".utf8))

        let document = try XCTUnwrap(makePDFDocument(from: data))
        XCTAssertEqual(document.numberOfPages, 2)

        let firstPage = try XCTUnwrap(document.page(at: 1))
        let secondPage = try XCTUnwrap(document.page(at: 2))
        XCTAssertEqual(firstPage.getBoxRect(.mediaBox).height, 14_400.0, accuracy: 0.5)
        XCTAssertEqual(secondPage.getBoxRect(.mediaBox).height, 3_450.0, accuracy: 0.5)
    }

    func testPDFExportDocumentPreservesPDFBytesInFileWrapper() throws {
        let image = makeTestImage(width: 240, height: 600)
        let data = try ImageExporter.export(image, as: .pdf)
        let document = PDFExportDocument(data: data)
        XCTAssertEqual(PDFExportDocument.readableContentTypes, [.pdf])
        let wrapper = document.makeFileWrapper()
        XCTAssertEqual(wrapper.regularFileContents, data)
        XCTAssertEqual(wrapper.regularFileContents?.prefix(5), Data("%PDF-".utf8))
    }

    private func makePDFDocument(from data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    private func makeTestImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.45, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.42, blue: 0.22, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return ctx.makeImage()!
    }
}
