import EditorCore
import EditorKit
import Foundation

/// What an agent may do with accounts and posts. These tools get the files
/// that hold no secret and nothing that could send.
public enum PostTools {
    public static func make(settings: URL) -> [Tool] {
        let book = AccountBook(directory: settings)
        return [
            Tool("account.list", .read, "The person's YouTube, Instagram and TikTok accounts: who is signed in, and whether each can post. Only the person signs in, in the app under Bombilla › Accounts (ui.window accounts opens it). Never returns a key or token.") { _, _ in
                let all = try book.accounts()
                return .object(["platforms": .array(try Platform.allCases.map { p in
                    .object([
                        "platform": .string(p.rawValue),
                        "appSetUp": .bool(try book.app(p) != nil),
                        "accounts": .array(all.filter { $0.platform == p }.map { a in
                            var o: [String: JSONValue] = ["id": .string(a.id), "name": .string(a.name), "state": .string(a.state.rawValue)]
                            if let h = a.handle { o["handle"] = .string(h) }
                            if let w = a.problem { o["problem"] = .string(w) }
                            return .object(o)
                        }),
                    ])
                })])
            },
        ]
    }
}
