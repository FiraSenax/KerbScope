import Foundation
import Testing
@testable import KerbSwitchCore

@Suite struct KlistParserTests {
    // Real-world shape of macOS Heimdal output, including the invalid `\@` escape.
    let sample = #"""
    [{"Default Cache" : "no","Name" : "jane.doe\@example.com@KERBEROS.MICROSOFTONLINE.COM","Cache name" : "API:AAAA","Expires" : "20261215203230","Expired" : "no"},{"Default Cache" : "yes","Name" : "JDOE@CORP.EXAMPLE.COM","Cache name" : "API:BBBB","Expires" : "20261215203230","Expired" : "no"}]
    """#

    @Test func parsesBothCaches() throws {
        let c = try KlistParser.parse(sample)
        #expect(c.count == 2)
        #expect(c[0].principal == "jane.doe@example.com@KERBEROS.MICROSOFTONLINE.COM")
        #expect(c[0].realm == "KERBEROS.MICROSOFTONLINE.COM")
        #expect(c[0].user == "jane.doe@example.com")
        #expect(c[0].isDefault == false)
        #expect(c[1].realm == "CORP.EXAMPLE.COM")
        #expect(c[1].isDefault)
        #expect(c[1].cacheName == "API:BBBB")
        #expect(c[1].expires != nil)
    }

    @Test func emptyOutputMeansNoCaches() throws {
        #expect(try KlistParser.parse("  \n").isEmpty)
    }

    @Test func sanitizeKeepsValidEscapes() {
        #expect(KlistParser.sanitize(#"a\"b\\c\@d"#) == #"a\"b\\c\\@d"#)
    }

    @Test func incompleteRecordInvalidatesEntireList() throws {
        let rows = try #require(JSONSerialization.jsonObject(with: Data(KlistParser.sanitize(sample).utf8))
            as? [[String: String]])
        for key in ["Name", "Cache name", "Expires", "Expired", "Default Cache"] {
            var broken = rows
            broken[1].removeValue(forKey: key)
            let json = String(decoding: try JSONSerialization.data(withJSONObject: broken), as: UTF8.self)
            #expect(throws: KerberosError.invalidSnapshot) { try KlistParser.parse(json) }
        }
    }

    @Test func ambiguousOrMalformedInputCannotBecomeAValidSnapshot() {
        for (original, replacement) in [
            ("API:BBBB", "API:AAAA"), ("API:BBBB", " "), ("JDOE@CORP.EXAMPLE.COM", "JDOE"),
            ("JDOE@CORP.EXAMPLE.COM", #"JDOE\@CORP.EXAMPLE.COM"#), ("JDOE@CORP.EXAMPLE.COM", #"JDOE\n@CORP"#),
            ("20261215203230", "20260231203230"), ("20261215203230", "2026121"), ("yes", "unknown"),
            ("no", "yes"), (#""Expired" : "no""#, #""Expired" : true"#)
        ] {
            let json = sample.replacingOccurrences(of: original, with: replacement)
            #expect(throws: KerberosError.invalidSnapshot) { try KlistParser.parse(json) }
        }
    }

    @Test func unexpectedShapeDoesNotLeakInput() {
        for text in [#"{"unexpected":"PRIVATE_MARKER"}"#, "PRIVATE_MARKER", "[1]"] {
            do {
                _ = try KlistParser.parse(text)
                Issue.record("Expected invalid snapshot")
            } catch {
                #expect(error as? KerberosError == .invalidSnapshot)
                #expect(!error.localizedDescription.contains("PRIVATE_MARKER"))
            }
        }
    }
}
