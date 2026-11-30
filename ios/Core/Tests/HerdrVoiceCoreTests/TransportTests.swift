import XCTest
@testable import HerdrVoiceCore

final class TransportTests: BedTestCase {
    func testConnectsWithEcdsaP256KeyAndSaysHello() async throws {
        let id = try identity()
        XCTAssertTrue(id.publicKeyLine.hasPrefix("ecdsa-sha2-nistp256 "))
        // the key the test bed trusts is the same key: compare against the public file ssh-keygen wrote
        let pubFile = try String(contentsOf: URL(fileURLWithPath: bed.clientKey.path + ".pub"), encoding: .utf8)
        XCTAssertEqual(id.publicKeyLine.split(separator: " ")[1], pubFile.split(separator: " ")[1])
        let link = try await connect()
        XCTAssertEqual(link.hello.generation, 1)
        XCTAssertFalse(link.coreId.isEmpty)
        XCTAssertTrue(link.hello.methods.contains("doc.set"))
        let again = try await link.api.hello()
        XCTAssertEqual(again.core.id, link.coreId)
        await link.close()
    }
}
