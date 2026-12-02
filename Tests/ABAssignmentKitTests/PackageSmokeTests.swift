import Foundation
import Testing

@testable import ABAssignmentKit

@Test func fixtureResourceLoadsFromTestBundle() throws {
    let url = try #require(Bundle.module.url(forResource: "smoke", withExtension: "json", subdirectory: "Fixtures"))
    let content = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    #expect(content == ["smoke": "ok"])
}
