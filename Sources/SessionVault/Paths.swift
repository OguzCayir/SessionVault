import Foundation

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let claude = home.appending(path: ".claude")
    static var archive = home.appending(path: "ClaudeHistory")
    static var appData: URL { archive.appending(path: "_app") }
    // the index can always be rebuilt from the archive, so it lives in Caches
    static let index = home.appending(path: "Library/Caches/SessionVault/index.db")
    static let agentLabel = "com.oguzcayir.claudearchive"
}
