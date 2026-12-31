import Foundation

/// Where a finished video can go.
public enum Platform: String, Codable, CaseIterable, Sendable, Identifiable {
    case youtube, instagram, tiktok

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .youtube: "YouTube"
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        }
    }

    /// What the platform's own pages call the two halves of a developer app's key.
    public var keyNames: (id: String, secret: String) {
        switch self {
        case .youtube: ("Client ID", "Client secret")
        case .instagram: ("App ID", "App secret")
        case .tiktok: ("Client key", "Client secret")
        }
    }

    /// The permissions asked for at sign-in. Without every one of them the account cannot post.
    public var scopes: [String] {
        switch self {
        case .youtube: ["https://www.googleapis.com/auth/youtube.upload", "https://www.googleapis.com/auth/youtube.readonly"]
        case .instagram: ["instagram_basic", "instagram_content_publish", "pages_show_list", "pages_read_engagement"]
        case .tiktok: ["user.info.basic", "video.upload"]
        }
    }

    /// Where the browser comes back to. Google and TikTok ask for the address;
    /// Meta lets only the name `localhost` through while an app is in development.
    public func redirect(port: UInt16) -> String {
        "http://\(self == .instagram ? "localhost" : "127.0.0.1"):\(port)/callback/"
    }

    /// Making the free developer app, step by step.
    public struct Setup: Sendable {
        public struct Step: Sendable {
            public var text: String
            /// A page to open for it.
            public var link: String?
            /// Something to paste there.
            public var paste: String?
        }
        public var why: String
        public var steps: [Step]
    }

    public var setup: Setup {
        switch self {
        case .youtube: Setup(why: "Google lets an app upload for you through a free project of your own. Make it with the Google account that owns the channel.", steps: [
            .init(text: "Create a project", link: "https://console.cloud.google.com/projectcreate"),
            .init(text: "Turn on YouTube Data API v3", link: "https://console.cloud.google.com/apis/library/youtube.googleapis.com"),
            .init(text: "Set up the consent screen. Choose Personal as the audience if it is offered. If not, choose External and then press Publish app: left in Testing, the sign-in ends every 7 days", link: "https://console.cloud.google.com/auth/overview"),
            .init(text: "Under Data Access, add these scopes", link: "https://console.cloud.google.com/auth/scopes", paste: scopes.joined(separator: "\n")),
            .init(text: "Under Clients, create a client of the type Desktop app, and put its ID and secret here", link: "https://console.cloud.google.com/auth/clients"),
        ])
        case .instagram: Setup(why: "Meta takes a video straight from your Mac only through a Facebook Page linked to a Creator or Business account. The Page can be empty.", steps: [
            .init(text: "In Instagram, Settings › Account type: Creator or Business"),
            .init(text: "Create a Facebook Page and link your Instagram account in the Page's settings", link: "https://www.facebook.com/pages/create"),
            .init(text: "Create an app with the use case Manage messaging & content on Instagram", link: "https://developers.facebook.com/apps/creation"),
            .init(text: "Customize the use case, choose API setup with Facebook login, and add these permissions", link: "https://developers.facebook.com/apps", paste: scopes.joined(separator: "\n")),
            .init(text: "Leave the app in Development mode. Under App settings › Basic, copy its ID and secret and put them here"),
            .init(text: "Connect as yourself, not as the Page. Facebook then asks for Pages and Instagram accounts: tick yours in both"),
        ])
        case .tiktok: Setup(why: "TikTok lets a free app put a draft in your inbox. You add the caption and post it on your phone.", steps: [
            .init(text: "Connect an app, then switch it to Sandbox and create one", link: "https://developers.tiktok.com/apps"),
            .init(text: "Set the platform to Desktop, add Login Kit, and give it this redirect address", paste: "http://127.0.0.1:*/callback/"),
            .init(text: "Add Content Posting API (Direct Post stays off) and these scopes, then Apply changes", paste: scopes.joined(separator: "\n")),
            .init(text: "Under Sandbox settings, add your account as a target user. It can take an hour to show"),
            .init(text: "Put the sandbox's client key and secret here"),
        ])
        }
    }
}
