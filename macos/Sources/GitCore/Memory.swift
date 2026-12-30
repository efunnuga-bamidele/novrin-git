import Foundation
import NovrinKit

/// What the app itself remembers. Nothing of it is in the repositories.
public struct Memory: Codable, Sendable, Equatable {
    public struct Known: Codable, Sendable, Equatable, Identifiable {
        public let path: String
        /// The programs the user has agreed to.
        public var trusted: String?
        public var id: String { path }
        public init(path: String, trusted: String? = nil) { (self.path, self.trusted) = (path, trusted) }
    }
    public var known: [Known] = [], last: String?
    public var showsGit = true, isInOne = true
    public init() {}
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        known = try c.decodeIfPresent([Known].self, forKey: .known) ?? []
        last = try c.decodeIfPresent(String.self, forKey: .last)
        showsGit = try c.decodeIfPresent(Bool.self, forKey: .showsGit) ?? true
        isInOne = try c.decodeIfPresent(Bool.self, forKey: .isInOne) ?? true
    }
    public static func store(_ f: AppFolder) -> JSONStore<Memory> { JSONStore(folder: f, name: "repositories.json") }
}
