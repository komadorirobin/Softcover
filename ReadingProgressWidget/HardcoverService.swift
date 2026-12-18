import Foundation
import UIKit
import ImageIO
import MobileCoreServices

class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, NSData>()
    
    private init() {
        // Conservative cache limits for widget extension
        cache.countLimit = 8
        cache.totalCostLimit = 3 * 1024 * 1024 // ~3MB
    }
    
    func setImageData(_ data: Data, forKey key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }
    func imageData(forKey key: String) -> Data? {
        return cache.object(forKey: key as NSString) as Data?
    }
}

extension ImageCache {
    func clearCache() {
        cache.removeAllObjects()
    }
}

// MARK: - Configuration
struct HardcoverConfig {
    private static var rawApiKey: String {
        if let key = try? HardcoverLegacyAPIKeyStore.load(), !key.isEmpty { return key }
        if let key = AppGroup.defaults.string(forKey: "HardcoverAPIKey"), !key.isEmpty {
            do {
                try HardcoverLegacyAPIKeyStore.save(key)
                AppGroup.defaults.removeObject(forKey: "HardcoverAPIKey")
            } catch { }
            return key
        }
        return ""
    }
    private static var oauthCredentials: HardcoverOAuthCredentials? {
        try? HardcoverOAuthCredentialsStore.load()
    }
    static var apiKey: String { oauthCredentials?.accessToken ?? normalize(rawApiKey) }
    static var authorizationHeaderValue: String { oauthCredentials?.authorizationHeader ?? headerValue(for: rawApiKey) }
    static var accountIdentifier: String {
        if let sessionID = oauthCredentials?.sessionID { return "oauth:\(sessionID)" }
        return authorizationHeaderValue
    }
    static var isSignedIn: Bool { !authorizationHeaderValue.isEmpty }
    static var usesOAuth: Bool { oauthCredentials != nil }
    static func normalize(_ key: String) -> String {
        var k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = k.lowercased()
        if lower.hasPrefix("authorization:") {
            k = String(k.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if k.lowercased().hasPrefix("bearer ") {
            k = String(k.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if k.hasPrefix("\""), k.hasSuffix("\""), k.count >= 2 {
            k = String(k.dropFirst().dropLast())
        }
        return k
    }
    static func headerValue(for key: String) -> String {
        let normalized = normalize(key)
        guard !normalized.isEmpty else { return "" }
        return "Bearer \(normalized)"
    }
    static var username: String {
        if let u = AppGroup.defaults.string(forKey: "HardcoverUsername"), !u.isEmpty {
            return normalizeUsername(u)
        }
        return ""
    }
    static func normalizeUsername(_ username: String) -> String {
        var u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("@") { u = String(u.dropFirst()) }
        return u
    }
}

struct ReadingProgressWriteRequest: Codable, Sendable {
    let bookID: Int
    let userBookID: Int?
    let editionID: Int?
    let expectedUnits: Int?
    let totalUnits: Int
    let isAudiobook: Bool
    let units: Int
    let actionAt: Date?
}

enum ReadingProgressWriter {
    enum Failure: LocalizedError {
        case missingBook
        case editionChanged(BookProgress)
        case progressChanged(BookProgress)
        case invalidUnits
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .missingBook:
                return NSLocalizedString("This book is no longer in your library. Refresh and try again.", comment: "")
            case .editionChanged:
                return NSLocalizedString("The edition or reading status has changed. Reopen the progress editor to continue.", comment: "")
            case .progressChanged:
                return NSLocalizedString("Reading progress changed on another device. Review the latest progress before saving.", comment: "")
            case .invalidUnits:
                return NSLocalizedString("Progress must be within the edition's length.", comment: "")
            case .saveFailed:
                return NSLocalizedString("The change could not be saved. Please try again.", comment: "")
            }
        }
    }

    static func write(_ request: ReadingProgressWriteRequest) async throws -> BookProgress {
        guard let own = try await LibraryAPI.ownBook(bookID: request.bookID, fresh: true) else {
            throw Failure.missingBook
        }
        return try await writeValidated(request, own: own)
    }

    static func increment(bookID: Int, amount: Int) async throws -> BookProgress {
        guard let own = try await LibraryAPI.ownBook(bookID: bookID, fresh: true),
              let userBookID = own.userBookId, own.statusId == 2 else { throw Failure.missingBook }
        let increment = max(1, amount)
        let (sum, overflow) = own.currentUnits.addingReportingOverflow(increment)
        guard !overflow else { throw Failure.invalidUnits }
        let next = own.totalUnits > 0 ? min(own.totalUnits, sum) : sum
        let request = ReadingProgressWriteRequest(bookID: bookID, userBookID: userBookID,
            editionID: own.editionId, expectedUnits: own.currentUnits, totalUnits: own.totalUnits,
            isAudiobook: own.isAudiobook, units: next, actionAt: nil)
        return try await writeValidated(request, own: own)
    }

    static func validate(_ request: ReadingProgressWriteRequest, against own: BookProgress) throws {
        guard request.units >= 0, request.totalUnits <= 0 || request.units <= request.totalUnits else {
            throw Failure.invalidUnits
        }
        guard own.userBookId != nil,
              request.userBookID == nil || own.userBookId == request.userBookID else { throw Failure.missingBook }
        guard own.statusId == 2, own.editionId == request.editionID,
              own.isAudiobook == request.isAudiobook, own.totalUnits == request.totalUnits else {
            throw Failure.editionChanged(own)
        }
        if let expected = request.expectedUnits, own.currentUnits != expected {
            throw Failure.progressChanged(own)
        }
    }

    private static func writeValidated(_ request: ReadingProgressWriteRequest, own: BookProgress) async throws -> BookProgress {
        try validate(request, against: own)
        guard let userBookID = own.userBookId,
              await HardcoverService.updateProgress(userBookId: userBookID, editionId: own.editionId,
                  page: request.units, isAudiobook: own.isAudiobook, actionAt: request.actionAt) else {
            throw Failure.saveFailed
        }
        return own.withProgress(request.units)
    }
}

// MARK: - Service
class HardcoverService {
  
  static func fetchCurrentlyReading(forWidget: Bool = false) async -> [BookProgress] {
      guard !HardcoverConfig.apiKey.isEmpty else { return [] }
      if forWidget, let snapshot = LibrarySnapshot.load(status: 2, maxAge: 300), !snapshot.stale {
          var books = Array(snapshot.books.prefix(10))
          await loadImagesForWidgets(books: &books)
          return books
      }
      do {
          let page = try await LibraryAPI.page(status: 2, limit: forWidget ? 10 : 50)
          var books = page.books
          if !forWidget { LibrarySnapshot.save(books, status: 2, complete: !page.hasMore) }
          if forWidget { await loadImagesForWidgets(books: &books) }
          return books
      } catch {
          HardcoverReadScope.failure?.record(error)
          var books = LibrarySnapshot.load(status: 2)?.books ?? []
          if forWidget { books = Array(books.prefix(10)); await loadImagesForWidgets(books: &books) }
          return books
      }
  }

  static func fetchWantToRead(limit: Int, forWidget: Bool = false) async -> [BookProgress] {
      do {
          let page = try await LibraryAPI.page(status: 1, limit: limit)
          var books = page.books
          if forWidget { await loadImagesForWidgets(books: &books) }
          return books
      } catch {
          HardcoverReadScope.failure?.record(error)
          return []
      }
  }
  
  static func refreshUsernameFromAPI() async {
      guard !HardcoverConfig.apiKey.isEmpty else {
          AppGroup.defaults.set("", forKey: "HardcoverUsername")
          return
      }
      guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return }
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
      let query = """
      { "query": "{ me { id username } }" }
      """
      request.httpBody = query.data(using: .utf8)
      do {
          let (data, _) = try await HardcoverHTTP.shared.data(for: request)
          let gqlResponse = try JSONDecoder().decode(GraphQLMeResponse.self, from: data)
          if let errors = gqlResponse.errors, !errors.isEmpty {
              AppGroup.defaults.set("", forKey: "HardcoverUsername")
              return
          }
          if let meUsers = gqlResponse.data?.me, let currentUser = meUsers.first {
              let normalized = HardcoverConfig.normalizeUsername(currentUser.username)
              AppGroup.defaults.set(normalized, forKey: "HardcoverUsername")
          } else {
              AppGroup.defaults.set("", forKey: "HardcoverUsername")
          }
      } catch {
          AppGroup.defaults.set("", forKey: "HardcoverUsername")
      }
  }
  
  // Helper function to load images for widgets
  static func loadWidgetCover(from urlString: String?) async -> Data? {
      await loadWidgetCover(from: urlString.map { [$0] } ?? [])
  }

  static func loadWidgetCover(from urls: [String], session: URLSession = .shared) async -> Data? {
      // A single budget for all candidates, not a new timeout for every fallback.
      let deadline = Date().addingTimeInterval(8)
      for url in urls {
          let remaining = deadline.timeIntervalSinceNow
          guard remaining > 0, !Task.isCancelled else { return nil }
          if let data = await fetchAndResizeImage(from: url, timeout: remaining, session: session) { return data }
      }
      return nil
  }

  static func loadImagesForWidgets(books: inout [BookProgress]) async {
      await withTaskGroup(of: (Int, Data?).self) { group in
          for (index, book) in books.prefix(4).enumerated() {
              // Skip if already has image data
              if book.coverImageData != nil { continue }
              guard let urlString = book.coverImageUrl else { continue }
              
              group.addTask {
                  let imageData = await loadWidgetCover(from: urlString)
                  return (index, imageData)
              }
          }
          
          for await (index, imageData) in group {
              if let data = imageData {
                  books[index].coverImageData = data
              }
          }
      }
  }
  
  private static func fetchUserId(apiKey: String) async -> Int? {
      guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return nil }
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(HardcoverConfig.headerValue(for: apiKey), forHTTPHeaderField: "Authorization")
      let query = """
      { "query": "{ me { id username } }" }
      """
      request.httpBody = query.data(using: .utf8)
      do {
          let (data, _) = try await HardcoverHTTP.shared.data(for: request)
          let gqlResponse = try JSONDecoder().decode(GraphQLMeResponse.self, from: data)
          if let errors = gqlResponse.errors, !errors.isEmpty {
              return nil
          }
          guard let meUsers = gqlResponse.data?.me, let currentUser = meUsers.first else { return nil }
          return currentUser.id
      } catch {
          return nil
      }
  }
  
  // MARK: - Local Progress Timestamps
  /// Saves a local timestamp when progress is updated for a book
  private static func saveLocalProgressTimestamp(forUserBookId userBookId: Int) {
      let timestamp = Date().timeIntervalSince1970
      AppGroup.defaults.set(timestamp, forKey: "progressTimestamp_\(userBookId)")
  }
  
  /// Gets the local progress timestamp for a book
  private static func getLocalProgressTimestamp(forUserBookId userBookId: Int) -> TimeInterval? {
      let timestamp = AppGroup.defaults.double(forKey: "progressTimestamp_\(userBookId)")
      return timestamp > 0 ? timestamp : nil
  }
  
  /// Saves the last known progress for a book
  private static func saveLastKnownProgress(forUserBookId userBookId: Int, progress: Int) {
      AppGroup.defaults.set(progress, forKey: "lastProgress_\(userBookId)")
  }
  
  /// Gets the last known progress for a book
  private static func getLastKnownProgress(forUserBookId userBookId: Int) -> Int? {
      let progress = AppGroup.defaults.integer(forKey: "lastProgress_\(userBookId)")
      return progress > 0 ? progress : nil
  }
  
  /// Checks if progress has changed and updates timestamp if needed
  private static func updateTimestampIfProgressChanged(forUserBookId userBookId: Int, currentProgress: Int) {
      guard currentProgress > 0 else { return }
      
      let lastProgress = getLastKnownProgress(forUserBookId: userBookId)
      
      if let lastProgress = lastProgress, lastProgress != currentProgress {
          // Progress has changed since last fetch - update timestamp
          saveLocalProgressTimestamp(forUserBookId: userBookId)
      }
      
      // Save current progress for next comparison
      saveLastKnownProgress(forUserBookId: userBookId, progress: currentProgress)
  }
  
  private static func fetchAndResizeImage(from urlString: String, timeout: TimeInterval = 60, session: URLSession = .shared) async -> Data? {
      guard let url = URL(string: urlString) else { return nil }
      if let cached = ImageCache.shared.imageData(forKey: urlString) { return cached }
      do {
          let request = URLRequest(url: url, timeoutInterval: timeout)
          let (data, response) = try await session.data(for: request)
          guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode), !Task.isCancelled else { return nil }
          let resized = autoreleasepool(invoking: { () -> Data? in
              return resizeImageToFitWidget(data)
          })
          if let resized {
              ImageCache.shared.setImageData(resized, forKey: urlString)
              return resized
          }
          return nil
      } catch {
          return nil
      }
  }
  
  // Downsample with ImageIO to avoid decoding the full-size image in memory.
  private static func resizeImageToFitWidget(_ imageData: Data) -> Data? {
      let targetMaxPixel: CGFloat = 360 // pixels on the longest side - increased for better quality
      let compression: CGFloat = 0.8 // slightly higher quality compression
      
      guard let source = CGImageSourceCreateWithData(imageData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
          return nil
      }
      let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceShouldCache: false,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: Int(targetMaxPixel)
      ]
      guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
          return nil
      }
      let ui = UIImage(cgImage: cgThumb, scale: 1.0, orientation: .up)
      return ui.jpegData(compressionQuality: compression)
  }

  static func fetchEditions(for bookId: Int) async -> [Edition] {
      guard !HardcoverConfig.apiKey.isEmpty else { HardcoverReadScope.failure?.record(HardcoverNetworkError.signIn); return [] }
      guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
      
      let query = LibraryAPI.editionsQuery
      
      do {
          request.httpBody = try JSONSerialization.data(withJSONObject: [
              "query": query,
              "variables": ["bookId": bookId]
          ])
          let (data, _) = try await HardcoverHTTP.shared.data(for: request)
          let gqlResponse = try JSONDecoder().decode(GraphQLEditionsResponse.self, from: data)
          if let errors = gqlResponse.errors, !errors.isEmpty {
              HardcoverReadScope.failure?.record(HardcoverNetworkError.invalidResponse)
              return []
          }
          guard let editions = gqlResponse.data?.editions else {
              HardcoverReadScope.failure?.record(HardcoverNetworkError.invalidResponse)
              return []
          }
          return editions
      } catch {
          HardcoverReadScope.failure?.record(error)
          return []
      }
  }
  
  static func updateEdition(userBookId: Int, editionId: Int) async -> Bool {
      do {
          try await ReadingRecordAPI.changeEdition(id: userBookId, edition: editionId)
          return true
      } catch { return false }
  }

  static func updateProgress(userBookId: Int, editionId: Int?, page: Int, isAudiobook: Bool = false, actionAt: Date? = nil) async -> Bool {
      do {
          try await ReadingRecordAPI.progress(id: userBookId, edition: editionId, units: page, audio: isAudiobook, actionAt: actionAt)
          saveLocalProgressTimestamp(forUserBookId: userBookId)
          return true
      } catch { return false }
  }

  static func addBookToCurrentlyReading(bookId: Int, editionId: Int?) async -> Bool {
      await LibraryAPI.addBook(id: bookId, edition: editionId, status: 2)
  }

  static func updateUserBookStatus(userBookId: Int, statusId: Int, userDate: String? = nil) async -> Bool {
      await updateUserBook(userBookId: userBookId, statusId: statusId, rating: nil, userDate: userDate)
  }

  static func deleteUserBook(userBookId: Int) async -> Bool {
      guard !HardcoverConfig.apiKey.isEmpty else { return false }
      guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return false }
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
      let body: [String: Any] = [
          "query": """
          mutation($id: Int!) { delete_user_book(id: $id) { id } }
          """,
          "variables": ["id": userBookId]
      ]
      do {
          request.httpBody = try JSONSerialization.data(withJSONObject: body)
          let (data, _) = try await HardcoverHTTP.shared.data(for: request)
          if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
              if let errs = json["errors"] as? [[String: Any]], !errs.isEmpty { return false }
              if let dataDict = json["data"] as? [String: Any],
                 let del = dataDict["delete_user_book"] as? [String: Any] {
                  return del["id"] as? Int == userBookId
              }
          }
      } catch {
      }
      return false
  }
  
  // MARK: - Reading Stats
  struct ReadingStats {
      let fromDate: String
      let toDate: String
      let booksFinished: Int
      let estimatedPages: Int
      let averageRating: Double?
  }
  
  static func fetchReadingStats(year: Int?) async -> ReadingStats? {
        guard !HardcoverConfig.apiKey.isEmpty else { return nil }
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else { return nil }

        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")

        let query = """
        query ($userId: Int!) {
          user_books(where: { user_id: { _eq: $userId }, status_id: { _eq: 3 } }) {
            id
            rating
            edition { pages }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId]
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if let errs = root["errors"] as? [[String: Any]], !errs.isEmpty {
                return nil
            }
            guard let dataDict = root["data"] as? [String: Any],
                  let userBooks = dataDict["user_books"] as? [[String: Any]] else { return nil }
            
            let booksFinished = userBooks.count
            let pagesSum = userBooks.reduce(0) { sum, ub in
                let pages = (ub["edition"] as? [String: Any])?["pages"] as? Int ?? 0
                return sum + max(0, pages)
            }
            let ratings = userBooks.compactMap { $0["rating"] as? Double }
            let avg = ratings.isEmpty ? nil : (ratings.reduce(0, +) / Double(ratings.count))
            
            let from = "1900-01-01"
            let to = "2999-01-01"
            return ReadingStats(fromDate: from, toDate: to, booksFinished: booksFinished, estimatedPages: pagesSum, averageRating: avg)
        } catch {
            return nil
        }
    }
    
    // MARK: - Reading Goals
    private static let enableGoalSelfHeal = true
    private static let countRereadsAsMultiple = true
    
    private static func parseAPITimestamp(_ s: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: s)
    }
    
    private static func countFinishedBooks(userId: Int, startDate: String, endDate: String) async -> Int {
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($userId: Int!, $start: date!, $end: date!) {
          user_book_reads(
            where: {
              finished_at: { _is_null: false, _gte: $start, _lte: $end },
              user_book: { user_id: { _eq: $userId } }
            }
          ) {
            id
            user_book_id
            finished_at
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId, "start": startDate, "end": endDate]
        ]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataDict = root["data"] as? [String: Any],
                  let reads = dataDict["user_book_reads"] as? [[String: Any]] else {
                return 0
            }
            if countRereadsAsMultiple {
                return reads.count
            } else {
                let uniqueBookIds = Set(reads.compactMap { $0["user_book_id"] as? Int })
                return uniqueBookIds.count
            }
        } catch {
            return 0
        }
    }
    
    static func fetchReadingGoals() async -> [ReadingGoal] {
        do {
            let user = try await LibraryAPI.identity()
            return await fetchUserReadingGoals(username: user.username)
        } catch {
            HardcoverReadScope.failure?.record(error)
            return []
        }
    }
    
    private static func getCurrentUsername(apiKey: String) async -> String? {
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.headerValue(for: apiKey), forHTTPHeaderField: "Authorization")
        
        let query = """
        query {
            me {
                username
            }
        }
        """
        
        let body: [String: Any] = ["query": query]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = bodyData
        
        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let me = dataObj["me"] as? [[String: Any]],
               let firstMe = me.first,
               let username = firstMe["username"] as? String {
                return username
            }
        } catch {
        }
        
        return nil
    }
    
    private static func tryFetchGoalsDirectly() async -> [ReadingGoal]? {
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        
        let query = """
        query {
            me {
                goals {
                    id
                    goal
                    metric
                    start_date
                    end_date
                    progress
                    description
                    privacy_setting_id
                }
            }
        }
        """
        
        let body: [String: Any] = ["query": query]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataDict = json["data"] as? [String: Any],
                  let meArray = dataDict["me"] as? [[String: Any]],
                  let me = meArray.first,
                  let goalsArray = me["goals"] as? [[String: Any]] else {
                return nil
            }
            
            var goals: [ReadingGoal] = []
            for goalDict in goalsArray {
                do {
                    let goalData = try JSONSerialization.data(withJSONObject: goalDict)
                    let goal = try JSONDecoder().decode(ReadingGoal.self, from: goalData)
                    goals.append(goal)
                } catch {
                }
            }
            
            // Filter out archived goals
            // Note: GraphQL doesn't return archived field, so we check end date
            let now = Date()
            let calendar = Calendar(identifier: .gregorian)
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
            
            goals = goals.filter { goal in
                // If archived field is explicitly set, use it
                if goal.archived {
                    return false
                }
                
                // Otherwise, check end date (for GraphQL data that doesn't include archived field)
                guard let endDate = dateFormatter.date(from: goal.endDate) else {
                    return true // Keep if we can't parse the date
                }
                
                let daysSinceEnd = calendar.dateComponents([.day], from: endDate, to: now).day ?? 0
                return daysSinceEnd <= 30
            }

            return goals
        } catch {
            return nil
        }
    }
    
    private static func fetchGoalsViaActivities() async -> [ReadingGoal] {
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else { return [] }
        
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        // Disable caching to ensure we get fresh reading goals data
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        
        let query = """
        query GetReadingGoals($userId: Int!) {
            activities(where: {user_id: {_eq: $userId}, event: {_eq: "GoalActivity"}}, order_by: {id: desc}, limit: 100) {
                id
                event
                data
                created_at
            }
        }
        """
        
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId]
        ]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            let gqlResponse = try JSONDecoder().decode(GraphQLActivitiesResponse.self, from: data)
            if let errors = gqlResponse.errors, !errors.isEmpty { 
                return [] 
            }
            guard let activities = gqlResponse.data?.activities else { 
                return [] 
            }

            // Group by goal ID and take the HIGHEST activity ID (most recent update)
            var latestByGoal: [Int: (goal: ReadingGoal, activityId: Int)] = [:]
            for activity in activities {
                guard activity.event == "GoalActivity",
                      let goal = activity.data?.goal,
                      let activityId = activity.id else { continue }
                if let existing = latestByGoal[goal.id] {
                    if activityId > existing.activityId {
                        latestByGoal[goal.id] = (goal, activityId)
                    }
                } else {
                    latestByGoal[goal.id] = (goal, activityId)
                }
            }
            var goals = latestByGoal.values.map { $0.goal }
            
            // Filter out archived goals
            // Note: GraphQL doesn't return archived field, so we check end date
            let now = Date()
            let calendar = Calendar(identifier: .gregorian)
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
            
            goals = goals.filter { goal in
                // If archived field is explicitly set, use it
                if goal.archived {
                    return false
                }
                
                // Otherwise, check end date (for GraphQL data that doesn't include archived field)
                guard let endDate = dateFormatter.date(from: goal.endDate) else {
                    return true // Keep if we can't parse the date
                }
                
                let daysSinceEnd = calendar.dateComponents([.day], from: endDate, to: now).day ?? 0
                return daysSinceEnd <= 30
            }

            if enableGoalSelfHeal {
                var healed: [ReadingGoal] = []
                for g in goals {
                    if g.metric.lowercased() == "book" {
                        let counted = await countFinishedBooks(userId: userId, startDate: g.startDate, endDate: g.endDate)
                        if counted > g.progress {
                            let newPercent = min(1.0, Double(counted) / Double(max(g.goal, 1)))
                            if let healedGoal = healGoalProgress(original: g, newProgress: counted, newPercent: newPercent) {
                                healed.append(healedGoal); continue
                            }
                        }
                    }
                    healed.append(g)
                }
                goals = healed
            }
            return goals
        } catch {
            return []
        }
    }
    
    private static func healGoalProgress(original: ReadingGoal, newProgress: Int, newPercent: Double) -> ReadingGoal? {
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(original)
            var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            obj["progress"] = newProgress
            obj["percentComplete"] = newPercent
            let newData = try JSONSerialization.data(withJSONObject: obj)
            let healed = try JSONDecoder().decode(ReadingGoal.self, from: newData)
            return healed
        } catch {
            return nil
        }
    }
    
    // MARK: - Fetch Reading Goals for Other Users
    /// Fetch reading goals for a specific user by scraping their goals page
    static func fetchUserReadingGoals(username: String) async -> [ReadingGoal] {
        do {
            guard !HardcoverConfig.apiKey.isEmpty else { throw HardcoverNetworkError.signIn }
            let cleanUsername = username.hasPrefix("@") ? String(username.dropFirst()) : username
            guard let escaped = cleanUsername.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://hardcover.app/@\(escaped)/goals") else {
                throw HardcoverNetworkError.invalidResponse
            }
            var request = URLRequest(url: url)
            request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            try Task.checkCancellation()
            guard let html = String(data: data, encoding: .utf8),
                  let goals = extractGoalsFromHTML(html) else { throw HardcoverNetworkError.invalidResponse }
            return goals.filter { !$0.archived }
        } catch {
            HardcoverReadScope.failure?.record(error)
            return []
        }
    }

    static func extractGoalsFromHTML(_ html: String) -> [ReadingGoal]? {
        HardcoverGoalPage.decode(html)
    }
    
    // MARK: - Reading History
    static func fetchReadingHistory(limit: Int, offset: Int) async -> [FinishedBookEntry] {
        guard !HardcoverConfig.apiKey.isEmpty else { return [] }
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else { return [] }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($userId: Int!, $limit: Int!, $offset: Int!) {
          user_book_reads(
            where: { finished_at: { _is_null: false }, user_book: { user_id: { _eq: $userId } } },
            order_by: [{ finished_at: desc }, { id: desc }],
            limit: $limit,
            offset: $offset
          ) {
            id
            finished_at
            edition_id
            user_book {
              id
              book_id
              rating
              book {
                id
                title
                cached_contributors
                image { url }
              }
              edition {
                id
                title
                image { url }
              }
            }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId, "limit": limit, "offset": offset]
        ]
        
        func parseDate(_ s: String) -> Date? {
            let df = DateFormatter()
            df.calendar = Calendar(identifier: .gregorian)
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyy-MM-dd"
            if let d = df.date(from: s) { return d }
            return parseAPITimestamp(s)
        }
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            if let errs = root["errors"] as? [[String: Any]], !errs.isEmpty { return [] }
            guard let dataDict = root["data"] as? [String: Any],
                  let reads = dataDict["user_book_reads"] as? [[String: Any]] else {
                return []
            }
            
            var results: [FinishedBookEntry] = []
            results.reserveCapacity(reads.count)
            
            for read in reads {
                guard let readId = read["id"] as? Int,
                      let finishedAtStr = read["finished_at"] as? String,
                      let finishedDate = parseDate(finishedAtStr),
                      let userBook = read["user_book"] as? [String: Any],
                      let bookId = userBook["book_id"] as? Int
                else { continue }
                
                let userBookId = userBook["id"] as? Int
                let rating = userBook["rating"] as? Double
                
                let editionDict = userBook["edition"] as? [String: Any]
                let editionTitle = editionDict?["title"] as? String
                let bookDict = userBook["book"] as? [String: Any]
                let bookTitle = (bookDict?["title"] as? String) ?? "Unknown Title"
                let displayTitle = (editionTitle?.isEmpty == false) ? editionTitle! : bookTitle
                
                var author = "Unknown Author"
                if let contributions = bookDict?["cached_contributors"] as? [[String: Any]],
                   let first = contributions.first,
                   let a = (first["author"] as? [String: Any])?["name"] as? String,
                   !a.isEmpty {
                    author = a
                }
                
                var coverUrl: String? = nil
                if let img = (editionDict?["image"] as? [String: Any])?["url"] as? String, !img.isEmpty {
                    coverUrl = img
                } else if let img = (bookDict?["image"] as? [String: Any])?["url"] as? String, !img.isEmpty {
                    coverUrl = img
                }
                
                var coverData: Data? = nil
                if let urlStr = coverUrl {
                    coverData = await fetchAndResizeImage(from: urlStr)
                }
                
                let entry = FinishedBookEntry(
                    id: readId,
                    bookId: bookId,
                    userBookId: userBookId,
                    title: displayTitle,
                    author: author,
                    rating: rating,
                    finishedAt: finishedDate,
                    coverImageData: coverData,
                    coverImageUrl: nil
                )
                results.append(entry)
            }
            
            return results
        } catch {
            return []
        }
    }
}

// MARK: - Finish book helpers
extension HardcoverService {
    static func finishBook(userBookId: Int, editionId: Int?, totalPages: Int?, currentPage: Int?, rating: Double?,
                           actionAt: Date? = nil, finalUnits: Int? = nil, audio: Bool = false) async -> Bool {
        guard !HardcoverConfig.apiKey.isEmpty else { return false }
        
        do {
            return try await ReadingRecordAPI.finish(id: userBookId, edition: editionId,
                pages: totalPages ?? currentPage, actionAt: actionAt, finalUnits: finalUnits, audio: audio) {
                if let rating {
                    let clamped = max(0.5, min(5.0, round(rating * 2) / 2))
                    return await updateUserBook(userBookId: userBookId, statusId: 3,
                                                rating: clamped)
                }
                return await updateUserBookStatus(userBookId: userBookId, statusId: 3)
            }
        } catch { return false }
    }

    static func updateUserBook(userBookId: Int, statusId: Int, rating: Double?, userDate: String? = nil) async -> Bool {
        var fields: [String: Any] = ["status_id": statusId]
        fields["rating"] = rating
        fields["user_date"] = userDate
        do {
            try await LibraryAPI.updateBook(id: userBookId, fields: fields)
            return true
        } catch { return false }
    }

    static func updateUserBookRating(userBookId: Int, rating: Double?) async -> Bool {
        do {
            try await LibraryAPI.updateBook(id: userBookId, fields: ["rating": rating as Any])
            return true
        } catch { return false }
    }
}

// MARK: - Upcoming Releases (Want to read -> future editions)
extension HardcoverService {
    struct UpcomingRelease: Identifiable, Sendable {
        let id: Int            // edition id
        let bookId: Int?
        let title: String
        let author: String
        let releaseDate: Date
        let coverImageData: Data?
    }
    
    static func fetchUpcomingReleasesFromWantToRead(limit: Int = 30) async -> [UpcomingRelease] {
        guard !HardcoverConfig.apiKey.isEmpty else { return [] }
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else { return [] }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($userId: Int!, $statusId: Int!) {
          user_books(
            where: { user_id: { _eq: $userId }, status_id: { _eq: $statusId } },
            order_by: { id: desc },
            limit: 500
          ) {
            id
            book_id
            edition_id
            book {
              id
              title
              cached_contributors
              image { url }
              editions(where: { release_date: { _is_null: false } }) {
                id
                title
                release_date
                image { url }
              }
            }
            edition {
              id
              title
              release_date
              image { url }
            }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId, "statusId": 1]
        ]
        
        func parseDate(_ s: String) -> Date? {
            let df = DateFormatter()
            df.calendar = Calendar(identifier: .gregorian)
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyy-MM-dd"
            return df.date(from: s)
        }
        
        struct TempRelease {
            let id: Int
            let bookId: Int?
            let title: String
            let author: String
            let releaseDate: Date
            let coverUrl: String?
        }
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            let resp = try JSONDecoder().decode(GraphQLUserBooksResponse.self, from: data)
            if let errs = resp.errors, !errs.isEmpty {
                HardcoverReadScope.failure?.record(HardcoverNetworkError.graphQL(errs.map(\.message).joined(separator: "\n")))
                return []
            }
            guard let rows = resp.data?.user_books else { HardcoverReadScope.failure?.record(HardcoverNetworkError.invalidResponse); return [] }
            
            let today = Calendar.current.startOfDay(for: Date())
            var temps: [TempRelease] = []
            temps.reserveCapacity(rows.count)
            
            for ub in rows {
                // 1) Respektera vald edition först om den har framtida release
                if let chosen = ub.edition,
                   let s = chosen.releaseDate,
                   let d = parseDate(s),
                   d >= today {
                    let rawTitle = (chosen.title?.isEmpty == false) ? chosen.title! : (ub.book?.title ?? "Unknown Title")
                    let title = rawTitle.decodedHTMLEntities
                    let author = ub.book?.contributions?.first?.author?.name ?? "Unknown Author"
                    var coverUrl: String? = nil
                    if let u = chosen.image?.url, !u.isEmpty { coverUrl = u }
                    else if let u = ub.book?.image?.url, !u.isEmpty { coverUrl = u }
                    temps.append(TempRelease(id: chosen.id, bookId: ub.book?.id, title: title, author: author, releaseDate: d, coverUrl: coverUrl))
                    continue
                }
                
                // 2) Annars, välj tidigaste framtida bland övriga editioner under boken
                var candidates: [Edition] = []
                if let more = ub.book?.editions { candidates.append(contentsOf: more) }
                let futureCandidates: [(Edition, Date)] = candidates.compactMap { ed in
                    guard let s = ed.releaseDate, let d = parseDate(s) else { return nil }
                    return d >= today ? (ed, d) : nil
                }
                guard let best = futureCandidates.sorted(by: { $0.1 < $1.1 }).first else { continue }
                let chosenEdition = best.0
                let rd = best.1
                
                let rawTitle = (chosenEdition.title?.isEmpty == false) ? chosenEdition.title! : (ub.book?.title ?? "Unknown Title")
                let title = rawTitle.decodedHTMLEntities
                let author = ub.book?.contributions?.first?.author?.name ?? "Unknown Author"
                var coverUrl: String? = nil
                if let u = chosenEdition.image?.url, !u.isEmpty { coverUrl = u }
                else if let u = ub.book?.image?.url, !u.isEmpty { coverUrl = u }
                
                temps.append(TempRelease(id: chosenEdition.id, bookId: ub.book?.id, title: title, author: author, releaseDate: rd, coverUrl: coverUrl))
            }
            
            // Sortera, beskära till limit, och hämta bilder ENDAST för dessa
            let sorted = temps.sorted { $0.releaseDate < $1.releaseDate }
            let limited = Array(sorted.prefix(limit))
            
            var items: [UpcomingRelease] = []
            items.reserveCapacity(limited.count)
            for t in limited {
                let data: Data? = (t.coverUrl != nil) ? await fetchAndResizeImage(from: t.coverUrl!) : nil
                items.append(UpcomingRelease(id: t.id, bookId: t.bookId, title: t.title, author: t.author, releaseDate: t.releaseDate, coverImageData: data))
            }
            return items
        } catch {
            HardcoverReadScope.failure?.record(error)
            return []
        }
    }
}

// MARK: - Recent Releases (Nyligen släppta böcker från Want to Read)
extension HardcoverService {
    static func fetchRecentReleasesFromWantToRead(limit: Int = 10) async -> [HardcoverService.UpcomingRelease] {
        guard !HardcoverConfig.apiKey.isEmpty else { HardcoverReadScope.failure?.record(HardcoverNetworkError.signIn); return [] }
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else { HardcoverReadScope.failure?.record(HardcoverNetworkError.invalidResponse); return [] }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($userId: Int!, $statusId: Int!) {
          user_books(
            where: { user_id: { _eq: $userId }, status_id: { _eq: $statusId } },
            order_by: { id: desc },
            limit: 500
          ) {
            id
            book_id
            edition_id
            book {
              id
              title
              cached_contributors
              image { url }
              editions(where: { release_date: { _is_null: false } }) {
                id
                title
                release_date
                image { url }
              }
            }
            edition {
              id
              title
              release_date
              image { url }
            }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["userId": userId, "statusId": 1]
        ]
        
        func parseDate(_ s: String) -> Date? { ReleaseDate.parse(s) }
        
        struct TempRelease {
            let id: Int
            let bookId: Int?
            let title: String
            let author: String
            let releaseDate: Date
            let coverUrl: String?
        }
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            let resp = try JSONDecoder().decode(GraphQLUserBooksResponse.self, from: data)
            if let errs = resp.errors, !errs.isEmpty {
                return []
            }
            guard let rows = resp.data?.user_books else { return [] }
            
            let today = Calendar.current.startOfDay(for: Date())
            var temps: [TempRelease] = []
            temps.reserveCapacity(rows.count)
            
            for ub in rows {
                // Kolla först den valda editionen
                if let chosen = ub.edition,
                   let s = chosen.releaseDate,
                   let d = parseDate(s),
                   d < today {
                    let rawTitle = (chosen.title?.isEmpty == false) ? chosen.title! : (ub.book?.title ?? "Unknown Title")
                    let title = rawTitle.decodedHTMLEntities
                    let author = ub.book?.contributions?.first?.author?.name ?? "Unknown Author"
                    var coverUrl: String? = nil
                    if let u = chosen.image?.url, !u.isEmpty { coverUrl = u }
                    else if let u = ub.book?.image?.url, !u.isEmpty { coverUrl = u }
                    temps.append(TempRelease(id: chosen.id, bookId: ub.book?.id, title: title, author: author, releaseDate: d, coverUrl: coverUrl))
                    continue
                }
                
            }
            
            // Sortera efter releasedatum (senaste först) och begränsa till limit
            let sorted = temps.sorted { $0.releaseDate > $1.releaseDate }
            let limited = Array(sorted.prefix(limit))
            
            var items: [UpcomingRelease] = []
            items.reserveCapacity(limited.count)
            for t in limited {
                let data: Data? = (t.coverUrl != nil) ? await fetchAndResizeImage(from: t.coverUrl!) : nil
                items.append(UpcomingRelease(id: t.id, bookId: t.bookId, title: t.title, author: t.author, releaseDate: t.releaseDate, coverImageData: data))
            }
            return items
        } catch {
            return []
        }
    }
}

// MARK: - Trending & Search Details helpers required by SearchBooksView
extension HardcoverService {
    // Minimal model to support SearchBooksView's UI
    struct TrendingBook: Identifiable {
        let id: Int          // book id
        let title: String
        let author: String
        let coverImageUrl: String?
        let usersCount: Int
    }
    
    /// Fetch trending books for the month.
    /// Now uses HTML scraping from hardcover.app/trending instead of GraphQL.
    static func fetchTrendingBooksMonthly(limit: Int, imageMaxPixel: Int = 280, compression: CGFloat = 0.75) async -> [TrendingBook] {
        guard !HardcoverConfig.apiKey.isEmpty else { 
            return [] 
        }
        
        guard let url = URL(string: "https://hardcover.app/trending/month") else { 
            return [] 
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            guard let html = String(data: data, encoding: .utf8) else {
                return []
            }

            // Extract trending books from HTML using Inertia.js data-page attribute
            if let books = extractTrendingBooksFromHTML(html, limit: limit) {
                return books
            }

            return []
        } catch {
            return []
        }
    }
    
    /// Extract trending books from Inertia.js data-page attribute in HTML
    private static func extractTrendingBooksFromHTML(_ html: String, limit: Int) -> [TrendingBook]? {
        // Find data-page attribute
        guard let dataPageRange = html.range(of: "data-page=\"") else {
            return nil
        }
        
        let startIndex = dataPageRange.upperBound
        guard let endIndex = html[startIndex...].range(of: "\">")?.lowerBound else {
            return nil
        }
        
        let jsonString = String(html[startIndex..<endIndex])
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
        
        guard let jsonData = jsonString.data(using: .utf8) else {
            return nil
        }
        
        do {
            guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let props = json["props"] as? [String: Any],
                  let booksArray = props["books"] as? [[String: Any]] else {
                return nil
            }

            var items: [TrendingBook] = []
            items.reserveCapacity(min(booksArray.count, limit))
            
            for bookDict in booksArray.prefix(limit) {
                guard let id = bookDict["id"] as? Int else { continue }

                let rawTitle = (bookDict["title"] as? String) ?? "Unknown Title"
                let title = rawTitle.decodedHTMLEntities

                var author = "Unknown Author"
                if let contributions = bookDict["cached_contributors"] as? [[String: Any]],
                   let firstContribution = contributions.first,
                   let authorDict = firstContribution["author"] as? [String: Any],
                   let authorName = authorDict["name"] as? String {
                    author = authorName
                }

                let usersCount = (bookDict["usersCount"] as? Int) ?? 0

                var imageUrl: String?
                if let image = bookDict["image"] as? [String: Any],
                   let url = image["url"] as? String {
                    imageUrl = url
                }

                items.append(TrendingBook(id: id, title: title, author: author, coverImageUrl: imageUrl, usersCount: usersCount))
            }

            return items
        } catch {
            return nil
        }
    }
    
    /// Fetch a richer book detail by id to power the search result detail sheet.
    static func fetchBookDetailsById(bookId: Int, userBookId: Int?, imageMaxPixel: Int = 360, compression: CGFloat = 0.8) async -> BookProgress? {
        guard !HardcoverConfig.apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($id: Int!) {
          books(where: { id: { _eq: $id }}) {
            id
            title
            description
            cached_contributors
            image { url }
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["id": bookId]
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errs = root["errors"] as? [[String: Any]], !errs.isEmpty {
                return nil
            }
            guard
                let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let dataDict = root["data"] as? [String: Any],
                let books = dataDict["books"] as? [[String: Any]],
                let first = books.first
            else { return nil }
            
            let rawTitle = (first["title"] as? String) ?? "Unknown Title"
            let title = rawTitle.decodedHTMLEntities
            let author: String = {
                if let contribs = first["cached_contributors"] as? [[String: Any]],
                   let firstC = contribs.first,
                   let a = (firstC["author"] as? [String: Any])?["name"] as? String,
                   !a.isEmpty {
                    return a
                }
                return "Unknown Author"
            }()
            let desc = first["description"] as? String
            let coverURL = (first["image"] as? [String: Any])?["url"] as? String
            
            return BookProgress(
                id: "book-\(bookId)",
                title: title,
                author: author,
                coverImageUrl: coverURL,
                progress: 0.0,
                totalPages: 0,
                currentPage: 0,
                bookId: bookId,
                userBookId: userBookId,
                editionId: nil,
                originalTitle: title,
                editionAverageRating: nil,
                userRating: nil,
                bookDescription: desc
            )
        } catch {
            return nil
        }
    }
    
    /// Add a book to Want to Read (status_id = 1).
    static func addBookToWantToRead(bookId: Int, editionId: Int?) async -> Bool {
        await LibraryAPI.addBook(id: bookId, edition: editionId, status: 1)
    }

    // MARK: - Reading Dates Management

    struct ReadingDate: Identifiable, Codable {
        let id: Int
        let startedAt: String?
        let finishedAt: String?
        let editionId: Int?
        let progressPages: Int?

        var startDate: Date? { ReleaseDate.localDate(startedAt) }
        var endDate: Date? { ReleaseDate.localDate(finishedAt) }
    }

    static func fetchReadingDates(userBookId: Int) async -> [ReadingDate] {
        guard !HardcoverConfig.apiKey.isEmpty else { HardcoverReadScope.failure?.record(HardcoverNetworkError.signIn); return [] }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let query = """
        query ($id: Int!) {
          user_book_reads(where: { user_book_id: { _eq: $id } }, order_by: { started_at: desc }) {
            id
            started_at
            finished_at
            edition_id
            progress_pages
          }
        }
        """
        let body: [String: Any] = [
            "query": query,
            "variables": ["id": userBookId]
        ]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)
            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataDict = root["data"] as? [String: Any],
               let reads = dataDict["user_book_reads"] as? [[String: Any]] {
                return reads.compactMap { read in
                    guard let id = read["id"] as? Int else { return nil }
                    return ReadingDate(
                        id: id,
                        startedAt: read["started_at"] as? String,
                        finishedAt: read["finished_at"] as? String,
                        editionId: read["edition_id"] as? Int,
                        progressPages: read["progress_pages"] as? Int
                    )
                }
            }
        } catch {
            HardcoverReadScope.failure?.record(error)
            return []
        }
        HardcoverReadScope.failure?.record(HardcoverNetworkError.invalidResponse)
        return []
    }
    
    static func deleteReadingDate(readId: Int) async -> Bool {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return false
        }
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else {
            return false
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        let mutation = """
        mutation DeleteUserBookReadMutation($id: Int!) {
          deleteResponse: delete_user_book_read(id: $id) {
            error
            id
          }
        }
        """
        let body: [String: Any] = [
            "query": mutation,
            "variables": ["id": readId],
            "operationName": "DeleteUserBookReadMutation"
        ]
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errs = root["errors"] as? [[String: Any]], !errs.isEmpty {
                    return false
                }
                if let dataDict = root["data"] as? [String: Any],
                   let deleteResponse = dataDict["deleteResponse"] as? [String: Any] {
                    // Check if there's an error field
                    if let error = deleteResponse["error"] as? String, !error.isEmpty {
                        return false
                    }
                    // Check if we got an id back
                    let success = deleteResponse["id"] as? Int == readId
                    return success
                }
            }
        } catch {
            return false
        }
        return false
    }
    
    // MARK: - Reading Journal Quotes
    
    struct ReadingJournalQuote: Codable, Sendable {
        let id: Int
        let entry: String
        let bookId: Int
        let createdAt: String
        let book: QuoteBook
        let edition: QuoteEdition?

        var coverURLs: [String] {
            let candidates = [edition?.image?.url, edition?.cachedImage?.url,
                              book.image?.url, book.cachedImage?.url,
                              book.defaultCoverEdition?.image?.url, book.defaultCoverEdition?.cachedImage?.url]
            var seen = Set<String>()
            return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
                guard let url = URL(string: $0), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return false }
                return seen.insert($0).inserted
            }
        }
        
        enum CodingKeys: String, CodingKey {
            case id
            case entry
            case bookId = "book_id"
            case createdAt = "created_at"
            case book
            case edition
        }

        struct QuoteEdition: Codable, Sendable {
            let image: QuoteBook.CoverImage?
            let cachedImage: QuoteBook.CoverImage?

            enum CodingKeys: String, CodingKey {
                case image
                case cachedImage = "cached_image"
            }
        }
        
        struct QuoteBook: Codable, Sendable {
            let title: String
            let contributions: [Contribution]
            let image: CoverImage?
            let cachedImage: CoverImage?
            let defaultCoverEdition: QuoteEdition?

            enum CodingKeys: String, CodingKey {
                case title, contributions, image
                case cachedImage = "cached_image"
                case defaultCoverEdition = "default_cover_edition"
            }

            struct CoverImage: Codable, Sendable {
                let url: String?
            }
            
            struct Contribution: Codable, Sendable {
                let author: Author?
                
                struct Author: Codable, Sendable {
                    let name: String
                }
            }
        }
    }
    
    // New structure for user_books approach (better variety)
    struct UserBookWithQuotes: Codable {
        let book: QuoteBook
        let readingJournals: [JournalEntry]
        
        enum CodingKeys: String, CodingKey {
            case book
            case readingJournals = "reading_journals"
        }
        
        struct QuoteBook: Codable {
            let id: Int?
            let title: String
            let contributions: [Contribution]
            let image: ReadingJournalQuote.QuoteBook.CoverImage?
            
            struct Contribution: Codable {
                let author: Author?
                
                struct Author: Codable {
                    let name: String
                }
            }
        }
        
        struct JournalEntry: Codable {
            let id: Int?
            let entry: String
            let event: String
            let objectType: String?
            let bookId: Int?
            
            enum CodingKeys: String, CodingKey {
                case id
                case entry
                case event
                case objectType = "object_type"
                case bookId = "book_id"
            }
        }
    }
    
    static func fetchReadingJournalQuotes() async -> [ReadingJournalQuote] {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return []
        }
        
        guard let userId = await fetchUserId(apiKey: HardcoverConfig.apiKey) else {
            return []
        }
        
        // Use user_books approach to get ALL books with quotes (not chronologically limited)
        let query = """
        query JournalQuotes($userId: Int!) {
          user_books(
            where: {
              user_id: {_eq: $userId},
              reading_journals: {event: {_eq: "quote"}}
            }
          ) {
            book {
              id
              title
              image { url }
              contributions {
                author {
                  name
                }
              }
            }
            reading_journals(where: {event: {_eq: "quote"}}) {
              id
              entry
              event
              object_type
              book_id
            }
          }
        }
        """
        
        let payload: [String: Any] = ["query": query, "variables": ["userId": userId]]
        
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            return []
        }
        
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else {
            return []
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.httpBody = jsonData
        
        do {
            let (data, response) = try await HardcoverHTTP.shared.data(for: request)
            
            if let httpResponse = response as? HTTPURLResponse {
                guard (200...299).contains(httpResponse.statusCode) else {
                    return []
                }
            }

            struct Response: Codable {
                let data: DataContainer
                
                struct DataContainer: Codable {
                    let userBooks: [UserBookWithQuotes]
                    
                    enum CodingKeys: String, CodingKey {
                        case userBooks = "user_books"
                    }
                }
            }
            
            let decoder = JSONDecoder()
            
            let decodedResponse = try decoder.decode(Response.self, from: data)
            let userBooks = decodedResponse.data.userBooks

            // Convert user_books with journals to flat list of ReadingJournalQuote
            // This maintains compatibility with existing widget code
            var allQuotes: [ReadingJournalQuote] = []
            for (index, userBook) in userBooks.enumerated() {
                let bookIdFromBook = userBook.book.id ?? 0
                for (journalIndex, journal) in userBook.readingJournals.enumerated() {
                    // Create a ReadingJournalQuote from the journal entry
                    let quote = ReadingJournalQuote(
                        id: journal.id ?? (index * 1000 + journalIndex), // Use real ID when available
                        entry: journal.entry,
                        bookId: journal.bookId ?? bookIdFromBook, // Use real book ID
                        createdAt: "", // Not needed for widget display
                        book: ReadingJournalQuote.QuoteBook(
                            title: userBook.book.title,
                            contributions: userBook.book.contributions.map { contrib in
                                ReadingJournalQuote.QuoteBook.Contribution(
                                    author: contrib.author.map { author in
                                        ReadingJournalQuote.QuoteBook.Contribution.Author(name: author.name)
                                    }
                                )
                            },
                            image: userBook.book.image,
                            cachedImage: nil,
                            defaultCoverEdition: nil
                        ),
                        edition: nil
                    )
                    allQuotes.append(quote)
                }
            }
            
            return allQuotes
            
        } catch {
            return []
        }
    }
}
