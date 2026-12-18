import Foundation
import Testing
import UIKit
@testable import Softcover

@Suite(.serialized)
struct QuoteCoverTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuoteCoverProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    private func imageData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 640, height: 960)).image { context in
            UIColor.purple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 960))
        }.pngData()!
    }

    @Test func downloadedCoverIsDecodedDownsampledAndCached() async throws {
        let url = "https://softcover-covers.invalid/\(UUID()).png"
        QuoteCoverProtocol.configure([url: .init(status: 200, data: imageData())])
        let session = session()
        defer { session.invalidateAndCancel() }
        let data = try #require(await HardcoverService.loadWidgetCover(from: [url], session: session))
        let image = try #require(UIImage(data: data))
        #expect(image.size.width == 240 && image.size.height == 360)
        let cached = await HardcoverService.loadWidgetCover(from: [url], session: session)
        #expect(cached == data)
        #expect(QuoteCoverProtocol.requests == [url])
    }

    @Test func badHTTPStatusCannotMasqueradeAsACover() async {
        let root = "https://softcover-covers.invalid/\(UUID())"
        let bytes = imageData()
        QuoteCoverProtocol.configure([root + "/missing": .init(status: 404, data: bytes), root + "/cover": .init(status: 200, data: bytes)])
        let session = session()
        defer { session.invalidateAndCancel() }
        let data = await HardcoverService.loadWidgetCover(from: [root + "/missing", root + "/cover"], session: session)
        #expect(data != nil)
        #expect(QuoteCoverProtocol.requests == [root + "/missing", root + "/cover"])
    }

    @Test func invalidImageFallsBackWithoutCachingTheFailure() async {
        let root = "https://softcover-covers.invalid/\(UUID())"
        QuoteCoverProtocol.configure([root + "/broken": .init(status: 200, data: Data("not an image".utf8)), root + "/cover": .init(status: 200, data: imageData())])
        let session = session()
        defer { session.invalidateAndCancel() }
        let first = await HardcoverService.loadWidgetCover(from: [root + "/broken", root + "/cover"], session: session)
        let second = await HardcoverService.loadWidgetCover(from: [root + "/broken"], session: session)
        #expect(first != nil && second == nil)
        #expect(QuoteCoverProtocol.requests.count == 3)
    }

    @Test func appCoverRejectsInvalidDataAndRecovers() async throws {
        let url = URL(string: "https://softcover-covers.invalid/\(UUID())")!
        let session = session()
        defer { session.invalidateAndCancel() }
        let config = AsyncCachedImageConfiguration(retryCount: 2, retryDelay: 0, session: session)
        QuoteCoverProtocol.configure([url.absoluteString: .init(status: 200, data: Data("broken".utf8))])
        do {
            _ = try await CoverImageCache.load(URLRequest(url: url), maxPixel: 120, pixelUnit: .pixels,
                                               scale: 2, configuration: config)
            Issue.record("Invalid cover succeeded")
        } catch let error as URLError { #expect(error.code == .cannotDecodeContentData) }
        QuoteCoverProtocol.configure([url.absoluteString: .init(status: 200, data: imageData())])
        for _ in 0..<2 {
            let image = try await CoverImageCache.load(URLRequest(url: url), maxPixel: 120, pixelUnit: .pixels,
                                                       scale: 2, configuration: config)
            #expect(image.cgImage?.height == 120)
        }
        #expect(QuoteCoverProtocol.requests.count == 1)
    }

    @Test func appCoverDoesNotRetryNotFound() async throws {
        let url = URL(string: "https://softcover-covers.invalid/\(UUID())")!
        let session = session()
        defer { session.invalidateAndCancel() }
        QuoteCoverProtocol.configure([url.absoluteString: .init(status: 404, data: imageData())])
        do {
            _ = try await CoverImageCache.load(URLRequest(url: url), maxPixel: nil, pixelUnit: .points,
                scale: 2, configuration: .init(retryCount: 4, retryDelay: 0, session: session))
            Issue.record("Accepted a 404 response")
        } catch { #expect(QuoteCoverProtocol.requests.count == 1) }
    }

    @Test func noCoverDoesNotContactTheNetwork() async {
        QuoteCoverProtocol.configure([:])
        let session = session()
        defer { session.invalidateAndCancel() }
        let data = await HardcoverService.loadWidgetCover(from: [], session: session)
        #expect(data == nil && QuoteCoverProtocol.requests.isEmpty)
    }
}

// Every request is intercepted, including unexpected hosts: these tests cannot contact a live account.
private final class QuoteCoverProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { let status: Int; let data: Data }
    private static let lock = NSLock()
    private static var replies: [String: Reply] = [:]
    private static var recorded: [String] = []
    static var requests: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
    static func configure(_ values: [String: Reply]) {
        lock.lock(); defer { lock.unlock() }
        replies = values; recorded = []
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let key = request.url?.absoluteString ?? ""
        Self.recorded.append(key)
        let reply = Self.replies[key]
        Self.lock.unlock()
        guard let url = request.url, url.host == "softcover-covers.invalid", let reply,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: [:]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
