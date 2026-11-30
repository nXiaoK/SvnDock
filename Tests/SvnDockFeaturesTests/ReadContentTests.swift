import CompareKit
import SvnKit
import Testing
import TestSupport

struct ReadContentTests {
    @Test func decodesLegacyFileContentAtTheFeatureBoundary() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let client = try makeClient(sandbox, log: TestSvnLog())
        let engine = WorkingCopyEngine(root: fixture.workingCopy, id: .init(), client: client)
        let bytes = try await engine.baseContent(of: RelativePath("legacy/gbk.properties"))
        let document = try TextDocument.decode(bytes)
        #expect(document.encoding == .gb18030)
        #expect(document.lines == ["title=订单管理", "owner=财务"])
        #expect(document.lineEndings.uniform == .crlf)
        #expect(document.encoded() == bytes)
    }
}
