//
//  FileMediaResourceRepositoryMemoryTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import ObjectiveC
import XCTest
@testable import MediaLibrary

final class FileMediaResourceRepositoryMemoryTests: XCTestCase {
    func testLargeOriginalThumbnailMemory() throws {
        let width = 8_064
        let height = 6_048
        let rootURL = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let resourceID = UUID()
        let resourceURL = rootURL.appendingPathComponent(resourceID.uuidString.lowercased())
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let gradient = try XCTUnwrap(CIFilter(name: "CILinearGradient"))
        gradient.setValue(CIVector(x: 0, y: 0), forKey: "inputPoint0")
        gradient.setValue(CIVector(x: CGFloat(width), y: CGFloat(height)), forKey: "inputPoint1")
        gradient.setValue(CIColor(red: 0.14, green: 0.28, blue: 0.42), forKey: "inputColor0")
        gradient.setValue(CIColor(red: 0.82, green: 0.69, blue: 0.48), forKey: "inputColor1")
        let image = try XCTUnwrap(gradient.outputImage).cropped(to: bounds)
        let context = CIContext(options: [.cacheIntermediates: false])
        try context.writeJPEGRepresentation(
            of: image,
            to: resourceURL,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [:],
        )
        context.clearCaches()

        let originalData = try Data(contentsOf: resourceURL, options: [.mappedIfSafe])
        let digest = SHA256.hash(data: originalData).map { String(format: "%02x", $0) }.joined()
        let resource = MediaResource(
            id: resourceID,
            role: .original,
            relativePath: resourceID.uuidString.lowercased(),
            sourceFilename: "large-original.jpg",
            sourceUTI: "public.jpeg",
            byteCount: Int64(originalData.count),
            sha256: digest,
        )
        let repository = try FileMediaResourceRepository(rootURL: rootURL)

        measure(metrics: [XCTMemoryMetric()]) {
            autoreleasepool {
                do {
                    let thumbnail = try repository.thumbnailData(for: resource, maximumPixelSize: 4_096)
                    let source = try XCTUnwrap(CGImageSourceCreateWithData(thumbnail as CFData, nil))
                    let properties =
                        try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                    XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 4_096)
                    XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 3_072)
                } catch {
                    XCTFail("Large original thumbnail generation failed: \(error)")
                }
            }
        }
    }
}
