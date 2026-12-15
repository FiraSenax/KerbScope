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
}
