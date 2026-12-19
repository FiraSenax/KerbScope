import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct SharedKerberosSettingsTests {
    @Test func projectsOnlyReportedFlagsAndCounts() throws {
        let report = SharedKerberosSettings.collect { command in
            switch command {
            case .configuredRealms: return #"["PRIVATE.EXAMPLE","KERBEROS.MICROSOFTONLINE.COM"]"#
            case .sharedSettings("KERBEROS.MICROSOFTONLINE.COM"):
                return #"""
                {"usePlatformSSOTGT":true,"performKerberosOnly":true,"syncLocalPassword":false,
                 "preferredKDCs":["kkdcp://private-host.example/path","private-kdc.example"],
                 "cacheName":"API:private-cache","realm":"KERBEROS.MICROSOFTONLINE.COM"}
                """#
            case .sharedSettings("PRIVATE.EXAMPLE"):
                return #"{"usePlatformSSOTGT":false,"preferredKDCs":[],"username":"private-user"}"#
            default:
                Issue.record("Unexpected command")
                throw KerberosError.readFailed
            }
        }
        #expect(report.realms.map(\.label) == ["Entra cloud", "Other realm 1"])
        let first = try #require(report.realms.first)
        #expect(first.fields.map(\.value) == ["Yes", "Yes", "No", "2"])
        #expect(report.realms.last?.fields.map(\.value) == ["No", "Not reported", "Not reported", "0"])
        let displayed = String(reflecting: report).lowercased()
        for secret in ["private", "microsoftonline", "kkdcp:", "api:", "username"] {
            #expect(!displayed.contains(secret))
        }
    }

    @Test func malformedAndMissingFieldsNeverBecomeDefaults() throws {
        for data in [
            #"{}"#,
            #"{"usePlatformSSOTGT":1,"performKerberosOnly":0,"syncLocalPassword":"true","preferredKDCs":[1]}"#,
            #"{"usePlatformSSOTGT":null,"performKerberosOnly":[],"syncLocalPassword":{},"preferredKDCs":[" "]}"#,
            #"{"unrelated":{"usePlatformSSOTGT":true},"UsePlatformSSOTGT":true,"preferredKDCs":"private"}"#
        ] {
            let report = SharedKerberosSettings.collect { command in
                if case .configuredRealms = command { return #"["ACME.EXAMPLE"]"# }
                return data
            }
            let row = try #require(report.realms.first)
            #expect(row.fields.map(\.value) == Array(repeating: "Not reported", count: 4))
        }
    }

    @Test func skipsInvalidTargetsAndBoundsUniqueRealmReads() {
        var asked: [String] = []
        let report = SharedKerberosSettings.collect { command in
            switch command {
            case .configuredRealms:
                return #"""
                ["--help","-a.example","bad name","internal","bad\n.example","a.test","a.test","b.test",
                 "c.test","d.test","KERBEROS.MICROSOFTONLINE.COM"]
                """#
            case .sharedSettings(let name):
                asked.append(name)
                return "{}"
            default:
                Issue.record("Unexpected command")
                throw KerberosError.readFailed
            }
        }
        #expect(asked == ["KERBEROS.MICROSOFTONLINE.COM", "a.test", "b.test", "c.test"])
        #expect(report.realms.map(\.label) == ["Entra cloud", "Other realm 1", "Other realm 2", "Other realm 3"])
        #expect(report.summary.contains("skipped"))
    }

    @Test func prioritizesCloudBeyondReadLimitAndKeepsConfiguredSpelling() {
        for cloud in ["kerberos.microsoftonline.com", "Kerberos.MicrosoftOnline.Com"] {
            var asked: [String] = []
            let report = SharedKerberosSettings.collect { command in
                switch command {
                case .configuredRealms: return #"["a.test","b.test","c.test","d.test","\#(cloud)"]"#
                case .sharedSettings(let name):
                    asked.append(name)
                    return name == cloud ? #"{"realm":"\#(cloud)","usePlatformSSOTGT":true}"# : "{}"
                default: throw KerberosError.readFailed
                }
            }
            #expect(asked == [cloud, "a.test", "b.test", "c.test"])
            #expect(report.realms.map(\.label) == ["Entra cloud", "Other realm 1", "Other realm 2", "Other realm 3"])
            #expect(report.realms.first?.fields.first?.value == "Yes")
        }
    }

    @Test func cloudLookalikesAreNeitherPrioritizedNorLabeledAsEntra() {
        let names = ["a.test", "kerberos.microsoftonline.com.example", "other.kerberos.microsoftonline.com"]
        var asked: [String] = []
        let report = SharedKerberosSettings.collect { command in
            switch command {
            case .configuredRealms: return String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
            case .sharedSettings(let name):
                asked.append(name)
                return "{}"
            default: throw KerberosError.readFailed
            }
        }
        #expect(asked == names)
        #expect(report.realms.map(\.label) == ["Other realm 1", "Other realm 2", "Other realm 3"])
    }

    @Test func cloudLabelDoesNotRelaxResponseIdentityChecks() {
        for key in ["Realm", "realm"] {
            let report = SharedKerberosSettings.collect { command in
                switch command {
                case .configuredRealms: return #"["kerberos.microsoftonline.com"]"#
                case .sharedSettings("kerberos.microsoftonline.com"):
                    return #"{"\#(key)":"KERBEROS.MICROSOFTONLINE.COM","usePlatformSSOTGT":true}"#
                default: throw KerberosError.readFailed
                }
            }
            #expect(report.realms.first?.label == "Entra cloud")
            #expect(report.realms.first?.fields.first?.value == "Unavailable")
        }
    }

    @Test func unavailableListsNeverTriggerTargetedReads() {
        for input in ["", "[]", "not JSON", #"{"realm":"hidden.example"}"#, #"[null]"#, #"["-s.example"]"#] {
            let result = SharedKerberosSettings.collect { command in
                guard case .configuredRealms = command else {
                    Issue.record("Unexpected targeted read")
                    throw KerberosError.readFailed
                }
                return input
            }
            #expect(result.realms.isEmpty)
            #expect(result.summary.contains("No Kerberos SSO realms") == (input == "[]"))
        }
    }

    @Test func badSettingsCannotLeakOrReplaceAnotherRealmsResults() {
        let result = SharedKerberosSettings.collect { command in
            switch command {
            case .configuredRealms: return #"["a.test","b.test","c.test","d.test"]"#
            case .sharedSettings("a.test"): return #"{"realm":"b.test","usePlatformSSOTGT":true}"#
            case .sharedSettings("b.test"): throw NSError(domain: "private.error", code: 12345)
            case .sharedSettings("c.test"): return "private output"
            case .sharedSettings("d.test"): return #"{"syncLocalPassword":true}"#
            default:
                Issue.record("Unexpected command")
                throw KerberosError.readFailed
            }
        }
        #expect(result.realms.prefix(3).map { $0.fields.first?.value } == ["Unavailable", "Unavailable", "Unavailable"])
        #expect(result.realms.last?.fields.map(\.value) == ["Not reported", "Not reported", "Yes", "Not reported"])
        #expect(!String(reflecting: result).contains("private"))
    }

    @Test func cancellationDiscardsPartialResultsAndStopsFurtherReads() async {
        let task = Task {
            SharedKerberosSettings.collect { command in
                switch command {
                case .configuredRealms: return #"["a.test","b.test"]"#
                case .sharedSettings("a.test"):
                    withUnsafeCurrentTask { $0?.cancel() }
                    return #"{"usePlatformSSOTGT":true}"#
                default:
                    Issue.record("Read continued after cancellation")
                    throw KerberosError.readFailed
                }
            }
        }
        let result = await task.value
        #expect(result.realms.isEmpty)
    }
}
