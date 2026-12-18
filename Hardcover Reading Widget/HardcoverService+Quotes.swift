import Foundation

// MARK: - Quote Models

// MARK: - Quotes Extension

extension HardcoverService {

    // MARK: - Fetch all quotes for the current user

    static func fetchAllQuotes() async -> [Quote] {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return []
        }

        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")

        // First get user ID
        let meQuery = """
        { "query": "{ me { id } }" }
        """
        request.httpBody = meQuery.data(using: .utf8)

        guard let userId: Int = await {
            do {
                let (data, _) = try await HardcoverHTTP.shared.data(for: request)
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let dataObj = json["data"] as? [String: Any],
                   let me = dataObj["me"] as? [[String: Any]],
                   let first = me.first,
                   let id = first["id"] as? Int {
                    return id
                }
            } catch {
            }
            return nil
        }() else { return [] }

        let query = """
        query AllQuotes($userId: Int!) {
          user_books(
            where: {
              user_id: {_eq: $userId},
              reading_journals: {event: {_eq: "quote"}}
            }
          ) {
            book {
              id
              title
              contributions {
                author {
                  name
                }
              }
            }
            reading_journals(where: {event: {_eq: "quote"}}, order_by: {id: desc}) {
              id
              entry
              book_id
              created_at
              edition_id
              privacy_setting_id
              metadata
            }
          }
        }
        """

        let body: [String: Any] = ["query": query, "variables": ["userId": userId]]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return [] }

        request.httpBody = jsonData

        do {
            let (data, response) = try await HardcoverHTTP.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                return []
            }

            if let jsonCheck = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errors = jsonCheck["errors"] as? [[String: Any]], !errors.isEmpty {
                return []
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataObj = json["data"] as? [String: Any],
                  let userBooks = dataObj["user_books"] as? [[String: Any]] else {
                return []
            }

            var allQuotes: [Quote] = []

            for userBook in userBooks {
                guard let book = userBook["book"] as? [String: Any],
                      let bookTitle = book["title"] as? String,
                      let journals = userBook["reading_journals"] as? [[String: Any]] else {
                    continue
                }

                let contributions = book["contributions"] as? [[String: Any]] ?? []
                let authorName = contributions.compactMap { contrib -> String? in
                    (contrib["author"] as? [String: Any])?["name"] as? String
                }.joined(separator: ", ")

                let bookId = book["id"] as? Int ?? 0

                for journal in journals {
                    guard let journalId = journal["id"] as? Int,
                          let entry = journal["entry"] as? String else { continue }

                    let page = Self.extractPage(from: journal)
                    let quote = Quote(
                        id: journalId,
                        entry: entry,
                        bookId: journal["book_id"] as? Int ?? bookId,
                        createdAt: journal["created_at"] as? String ?? "",
                        bookTitle: bookTitle,
                        authorName: authorName.isEmpty ? "Unknown Author" : authorName,
                        editionId: journal["edition_id"] as? Int,
                        privacySettingId: journal["privacy_setting_id"] as? Int,
                        page: page
                    )
                    allQuotes.append(quote)
                }
            }

            return allQuotes

        } catch {
            return []
        }
    }

    // MARK: - Fetch quotes for a specific book

    static func fetchQuotesForBook(bookId: Int) async -> [Quote] {
        do {
            let user = try await LibraryAPI.identity()
            let data = try await LibraryAPI.request(BookDetailQueries.quotes, variables: ["bookID": bookId, "userID": user.id])
            return try Quote.decodeBookResponse(data, bookID: bookId)
        } catch {
            HardcoverReadScope.failure?.record(error)
            return []
        }
    }

    // MARK: - Create a new quote

    static func createQuote(bookId: Int, editionId: Int?, entry: String, page: Int? = nil, totalPages: Int? = nil) async -> Bool {
        let account = HardcoverConfig.accountIdentifier
        guard let privacySettingId = try? await LibraryAPI.privacySetting(),
              account == HardcoverConfig.accountIdentifier else { return false }

        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")

        let mutation = """
        mutation InsertReadingJournalEntry($object: ReadingJournalCreateType!) {
          insert_reading_journal(object: $object) {
            reading_journal {
              id
            }
          }
        }
        """

        var object: [String: Any] = [
            "book_id": bookId,
            "event": "quote",
            "entry": entry,
            "privacy_setting_id": privacySettingId,
            "tags": [] as [[String: Any]]
        ]

        if let editionId = editionId {
            object["edition_id"] = editionId
        }

        // Page info goes in metadata.position (not as a top-level "page" field)
        if let page = page {
            var position: [String: Any] = [
                "type": "pages",
                "value": page
            ]
            if let totalPages = totalPages {
                position["possible"] = totalPages
            }
            object["metadata"] = ["position": position]
        }

        let body: [String: Any] = [
            "query": mutation,
            "variables": ["object": object]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return false }
        request.httpBody = jsonData

        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
                    return false
                }

                if let dataObj = json["data"] as? [String: Any],
                   let insertResult = dataObj["insert_reading_journal"] as? [String: Any],
                   let journal = insertResult["reading_journal"] as? [String: Any],
                   let _ = journal["id"] as? Int {
                    return true
                }
            }

            return false

        } catch {
            return false
        }
    }

    // MARK: - Update an existing quote

    static func updateQuote(quoteId: Int, entry: String) async -> Bool {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return false
        }

        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")

        let mutation = """
        mutation UpdateReadingJournal($id: Int!, $object: ReadingJournalUpdateType!) {
          update_reading_journal(id: $id, object: $object) {
            reading_journal {
              id
              entry
            }
          }
        }
        """

        let body: [String: Any] = [
            "query": mutation,
            "variables": [
                "id": quoteId,
                "object": ["entry": entry]
            ] as [String: Any]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return false }
        request.httpBody = jsonData

        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
                    return false
                }

                if let dataObj = json["data"] as? [String: Any],
                   let updated = dataObj["update_reading_journal"] as? [String: Any],
                   let journal = updated["reading_journal"] as? [String: Any],
                   journal["id"] as? Int == quoteId {
                    return true
                }
            }

            return false

        } catch {
            return false
        }
    }

    // MARK: - Delete a quote

    static func deleteQuote(quoteId: Int) async -> Bool {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return false
        }

        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")

        let mutation = """
        mutation DeleteReadingJournal($id: Int!) {
          delete_reading_journal(id: $id) {
            id
          }
        }
        """

        let body: [String: Any] = [
            "query": mutation,
            "variables": ["id": quoteId]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return false }
        request.httpBody = jsonData

        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: request)

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
                    return false
                }

                if let dataObj = json["data"] as? [String: Any],
                   let deleted = dataObj["delete_reading_journal"] as? [String: Any],
                   deleted["id"] as? Int == quoteId {
                    return true
                }
            }

            return false

        } catch {
            return false
        }
    }

    // MARK: - Helpers

    /// Extract page number from a reading journal's metadata.position.value
    private static func extractPage(from journal: [String: Any]) -> Int? {
        // Try direct "page" field first (in case the API supports it)
        if let page = journal["page"] as? Int {
            return page
        }
        // Then try metadata.position.value (the standard way)
        if let metadata = journal["metadata"] as? [String: Any],
           let position = metadata["position"] as? [String: Any],
           let value = position["value"] as? Int {
            return value
        }
        return nil
    }
}
