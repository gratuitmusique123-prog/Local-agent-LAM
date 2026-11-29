import Foundation
import UIKit

/// Modèle représentant une vidéo YouTube
public struct YouTubeVideoItem: Codable {
    public let id: String
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let thumbnailURL: String
    public let duration: String

    public var watchURL: URL? {
        return URL(string: "https://www.youtube.com/watch?v=\(videoId)")
    }

    public var embedURL: URL? {
        return URL(string: "https://www.youtube-nocookie.com/embed/\(videoId)?autoplay=0&playsinline=1&rel=0")
    }

    public init(id: String = UUID().uuidString, videoId: String, title: String, channelTitle: String, thumbnailURL: String, duration: String = "") {
        self.id = id
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.thumbnailURL = thumbnailURL
        self.duration = duration
    }
}

/// Redirige les recherches vidéo vers YouTube lui-même.
/// Les résultats et leurs métadonnées restent ainsi affichés par le service source,
/// sans extraction par des API tierces ou par analyse de pages HTML.
public final class YouTubeService: NSObject {

    public static let shared = YouTubeService()

    private override init() {
        super.init()
    }

    // MARK: - Recherche officielle YouTube

    public func searchVideos(query: String, maxResults: Int = 10, completion: @escaping ([YouTubeVideoItem]) -> Void) {
        guard let url = officialSearchURL(query: query) else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        DispatchQueue.main.async {
            UIApplication.shared.open(url) { _ in completion([]) }
        }
    }

    // MARK: - Résultat conversationnel inline

    /// Ouvre la recherche officielle YouTube, sans collecter ni reformater ses résultats.
    public func getSpokenSummary(for query: String, completion: @escaping (String, [YouTubeVideoItem]) -> Void) {
        guard let url = officialSearchURL(query: query) else {
            completion("Je n’ai pas pu préparer la recherche YouTube. Vérifie les termes de ta recherche.", [])
            return
        }

        DispatchQueue.main.async {
            UIApplication.shared.open(url) { _ in
                completion("📺 J’ai ouvert la recherche officielle YouTube pour « \(query) ». Les résultats et la lecture sont gérés par YouTube.", [])
            }
        }
    }

    private func officialSearchURL(query: String) -> URL? {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return nil }

        var components = URLComponents(string: "https://www.youtube.com/results")
        components?.queryItems = [URLQueryItem(name: "search_query", value: cleanQuery)]
        return components?.url
    }
}
