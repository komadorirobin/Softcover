import Foundation
import UIKit

// MARK: - User Profile Models
struct UserProfile: Codable {
    let id: Int
    let username: String
    let bio: String?
    let image: ProfileImage?
    let flair: String?
    
    var flairs: [String]? {
        // Split flair string into array (e.g., "Supporter, Librarian" -> ["Supporter", "Librarian"])
        guard let flair = flair, !flair.isEmpty else { return nil }
        return flair.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    
    enum CodingKeys: String, CodingKey {
        case id, username, bio, image, flair
    }
}

struct ProfileImage: Codable {
    let url: String?
}

// MARK: - Profile GraphQL Responses
struct GraphQLProfileResponse: Codable {
    let data: ProfileData?
    let errors: [GraphQLProfileError]?
}

struct ProfileData: Codable {
    let me: [UserProfile]?
}

struct GraphQLProfileError: Codable {
    let message: String
}

extension HardcoverService {
    /// Fetch the current user's profile including bio and avatar
    static func fetchUserProfile() async -> UserProfile? {
        return await fetchUserProfile(username: nil)
    }
    
    /// Fetch any user's profile by username
    static func fetchUserProfile(username: String?) async -> UserProfile? {
        guard !HardcoverConfig.apiKey.isEmpty else {
            return nil
        }
        
        guard let url = URL(string: "https://api.hardcover.app/v1/graphql") else {
            return nil
        }
        
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(HardcoverConfig.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        
        // GraphQL query to fetch user profile with bio and image
        let query: String
        if username != nil {
            query = """
            query UserProfile($username: citext!) {
              users(where: {username: {_eq: $username}}, limit: 1) {
                id
                username
                bio
                flair
                image {
                  url
                }
              }
            }
            """
        } else {
            query = """
            {
              me {
                id
                username
                bio
                flair
                image {
                  url
                }
              }
            }
            """
        }
        
        var body: [String: Any] = ["query": query]
        if let username { body["variables"] = ["username": username] }
        
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }
        
        req.httpBody = httpBody
        
        do {
            let (data, _) = try await HardcoverHTTP.shared.data(for: req)

            let decoder = JSONDecoder()
            
            if username != nil {
                // For other users, parse from users array
                let result = try decoder.decode(GraphQLUsersProfileResponse.self, from: data)
                
                if let errors = result.errors, !errors.isEmpty {
                    return nil
                }
                
                if let profile = result.data?.users?.first {
                    return profile
                } else {
                    return nil
                }
            } else {
                // For current user, parse from me array
                let result = try decoder.decode(GraphQLProfileResponse.self, from: data)
                
                if let errors = result.errors, !errors.isEmpty {
                    return nil
                }
                
                if let profile = result.data?.me?.first {
                    
                    // Save username to AppGroup defaults for use by Friends and other features
                    let normalized = HardcoverConfig.normalizeUsername(profile.username)
                    AppGroup.defaults.set(normalized, forKey: "HardcoverUsername")
                    
                    return profile
                } else {
                    return nil
                }
            }
            
        } catch {
            return nil
        }
    }
}

// MARK: - Additional response model for users query
struct GraphQLUsersProfileResponse: Codable {
    let data: UsersProfileData?
    let errors: [GraphQLProfileError]?
}

struct UsersProfileData: Codable {
    let users: [UserProfile]?
}
