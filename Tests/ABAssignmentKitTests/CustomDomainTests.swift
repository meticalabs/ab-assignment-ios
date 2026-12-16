import Testing

@testable import ABAssignmentKit

struct CustomDomainTests {
    private static let defaultBaseURL = "https://default"

    private static func resolveBaseURL(_ raw: String?) throws(ABAssignment.CustomDomainError) -> String {
        try CustomDomain.customBaseURL(raw: raw ?? "") ?? defaultBaseURL
    }

    @Test func bareHostGetsHttps() throws {
        #expect(try CustomDomain.normalize("api.customer.com") == "https://api.customer.com")
    }

    @Test func schemeIsKeptAndHttpIsAllowed() throws {
        #expect(try CustomDomain.normalize("https://api.customer.com") == "https://api.customer.com")
        #expect(try CustomDomain.normalize("http://api.customer.com") == "http://api.customer.com")
    }

    @Test func portIsKeptWithOrWithoutScheme() throws {
        #expect(try CustomDomain.normalize("api.customer.com:8080") == "https://api.customer.com:8080")
        #expect(try CustomDomain.normalize("http://localhost:8080") == "http://localhost:8080")
    }

    @Test func noDefaultPortIsAdded() throws {
        #expect(try CustomDomain.normalize("https://api.customer.com") == "https://api.customer.com")
        #expect(try CustomDomain.normalize("http://api.customer.com") == "http://api.customer.com")
    }

    @Test func trailingColonMeansNoPort() throws {
        #expect(try CustomDomain.normalize("api.customer.com:") == "https://api.customer.com")
        #expect(try CustomDomain.normalize("http://api.customer.com:") == "http://api.customer.com")
    }

    @Test(arguments: [
        "api.customer.com", "https://api.customer.com", "https://api.customer.com/", " API.CUSTOMER.COM ",
        "HTTPS://API.Customer.COM", "api.customer.com.", "  api.customer.com \n",
    ])
    func equivalentInputsGiveTheSameBaseUrl(raw: String) throws {
        #expect(try CustomDomain.normalize(raw) == "https://api.customer.com")
    }

    @Test func numericHostsAreKeptAsWritten() throws {
        #expect(try CustomDomain.normalize("127.0.0.1") == "https://127.0.0.1")
        #expect(try CustomDomain.normalize("012.1.1.1") == "https://012.1.1.1")
        #expect(try CustomDomain.normalize("127.1") == "https://127.1")
    }

    @Test(arguments: ["api.customer.com", "api.customer.com:8080", "http://localhost:3000"])
    func normalisationIsIdempotent(raw: String) throws {
        let once = try CustomDomain.normalize(raw)
        #expect(try CustomDomain.normalize(once) == once)
    }

    @Test(arguments: [
        ("API.Metica.COM.", "https://api.metica.com"),
        ("https://api.metica.com/", "https://api.metica.com"),
        ("api.metica.com:8443", "https://api.metica.com:8443"),
    ])
    func acceptedInputIsRebuiltNeverEchoed(raw: String, expected: String) throws {
        let result = try CustomDomain.normalize(raw)
        #expect(result == expected)
        let afterScheme = try #require(result.range(of: "://")).upperBound
        #expect(!result[afterScheme...].contains("/"), "path leaked: \(result)")
        for structural in ["?", "#", "@"] {
            #expect(!result.contains(structural), "structural character leaked: \(result)")
        }
    }

    @Test(arguments: [
        "",
        "   ",
        "api customer.com",
        "https://api.customer.com/metica",
        "https://api.customer.com?env=test",
        "https://api.customer.com#frag",
        "https://user:pass@api.customer.com",
        "ftp://api.customer.com",
        "file://api.customer.com",
        "https://",
        "api.customer.com:0",
        "api.customer.com:99999",
        "api_customer.com",
        "api.customer.com?",
        "api.customer.com#",
        ".api.customer.com",
        "..api.customer.com",
        "api..customer.com",
        "api.customer..com",
        "@api.customer.com",
        "https://@api.customer.com",
        "api.customer.com/.",
        "api.customer.com/..",
        "api.customer.com/./",
        "api.customer.com/%2e",
    ])
    func invalidValuesAreRejected(raw: String) {
        #expect(throws: ABAssignment.CustomDomainError.self) { try CustomDomain.normalize(raw) }
    }

    @Test(arguments: [
        "user:pass@evil.example.com",
        "api.metica.com@evil.example.com",
        "api.metica.com\\@evil.example.com",
        "//evil.example.com",
        "api.metica.com/evil",
        "api.metica.com/../../admin",
        "api.metica.com/smartfloors/v1/apps/other/init",
        "api.metica.com%2F..%2Fadmin",
        "api.metica.com%00.evil.example.com",
        "api.metica.com?appId=attacker",
        "api.metica.com#@evil.example.com",
        "api.metica.com\r\nHost: evil.example.com",
        "api.metica.com\nX-Injected: 1",
        "\u{430}pi.metica.com",
        "api.metica\u{3002}com",
        "javascript:alert(1)",
        "file:///etc/passwd",
        "data:text/html,<script>alert(1)</script>",
    ])
    func urlInjectionPayloadsAreRejected(payload: String) {
        #expect(throws: ABAssignment.CustomDomainError.self) { try CustomDomain.normalize(payload) }
    }

    @Test(arguments: [
        ("", "customDomain must not be blank"),
        ("   ", "customDomain must not be blank"),
        ("api customer.com", "customDomain must not contain whitespace: 'api customer.com'"),
        (
            "https://api.customer.com/metica",
            "customDomain must not contain a path, was '/metica': 'https://api.customer.com/metica'"
        ),
        (
            "https://api.customer.com?env=test",
            "customDomain must not contain a query string: 'https://api.customer.com?env=test'"
        ),
        ("https://api.customer.com#frag", "customDomain must not contain a fragment: 'https://api.customer.com#frag'"),
        (
            "https://user:pass@api.customer.com",
            "customDomain must not contain credentials: 'https://user:pass@api.customer.com'"
        ),
        ("ftp://api.customer.com", "customDomain scheme must be https or http, was 'ftp': 'ftp://api.customer.com'"),
        ("https://", "customDomain is not a valid host: 'https://'"),
        ("api.customer.com:0", "customDomain port must be between 1 and 65535, was 0: 'api.customer.com:0'"),
        ("api.customer.com:99999", "customDomain is not a valid host: 'api.customer.com:99999'"),
        ("api_customer.com", "customDomain host contains invalid characters: 'api_customer.com'"),
        (".api.customer.com", "customDomain is not a valid host: '.api.customer.com'"),
        ("api..customer.com", "customDomain is not a valid host: 'api..customer.com'"),
        ("api.metica\u{3002}com", "customDomain must be ASCII only: 'api.metica\u{3002}com'"),
        ("[::1]", "customDomain host contains invalid characters: '[::1]'"),
    ])
    func rejectionsCarryUnityMessages(raw: String, expectedError: String) {
        #expect(throws: ABAssignment.CustomDomainError(expectedError)) { try CustomDomain.normalize(raw) }
    }

    @Test func portKeepsItsValueNotItsLeadingZeros() throws {
        #expect(try CustomDomain.normalize("api.customer.com:08080") == "https://api.customer.com:8080")
    }

    // Unity (Mono) limits a host to 256 characters only when a label is longer than 63 characters.
    @Test func aHostWithALongLabelIsLimitedTo256Characters() throws {
        let longest = String(repeating: "a", count: 252) + ".com"
        #expect(try CustomDomain.normalize(longest) == "https://" + longest)
        let tooLong = String(repeating: "a", count: 253) + ".com"
        #expect(throws: ABAssignment.CustomDomainError("customDomain is not a valid host: '" + tooLong + "'")) {
            try CustomDomain.normalize(tooLong)
        }
    }

    @Test func aHostWithShortLabelsHasNoLengthLimit() throws {
        let host = Array(repeating: String(repeating: "a", count: 50), count: 6).joined(separator: ".") + ".aaaa"
        #expect(host.count == 310)
        #expect(try CustomDomain.normalize(host) == "https://" + host)
    }

    @Test func resolveKeepsTheDefaultForBlankAndThrowsOnInvalid() throws {
        #expect(try Self.resolveBaseURL(nil) == Self.defaultBaseURL)
        #expect(try Self.resolveBaseURL(" \t") == Self.defaultBaseURL)
        #expect(throws: ABAssignment.CustomDomainError.self) { try Self.resolveBaseURL("api.customer.com/path") }
        #expect(try Self.resolveBaseURL("API.customer.com") == "https://api.customer.com")
    }

    @Test(arguments: ["", " ", "\t\n", "\u{A0}", "\u{3000}", "\u{2028}"])
    func blankCustomDomainMeansProduction(raw: String) throws {
        #expect(try CustomDomain.customBaseURL(raw: raw) == nil)
    }

    @Test func optionsWithoutCustomDomainUseProduction() {
        let options = ABAssignment.Options(appId: "myGame", apiKey: "key")
        #expect(options.appId == "myGame")
        #expect(options.apiKey == "key")
        #expect(options.customDomain == nil)
        #expect(options.customBaseURL == nil)
    }

    @Test func optionsKeepTheCustomDomainAsGivenAndItsBaseURL() throws {
        let options = try ABAssignment.Options(appId: "myGame", apiKey: "key", customDomain: " API.Customer.com:8443 ")
        #expect(options.customDomain == " API.Customer.com:8443 ")
        #expect(options.customBaseURL == "https://api.customer.com:8443")
    }

    @Test func optionsWithBlankCustomDomainUseProduction() throws {
        let options = try ABAssignment.Options(appId: "myGame", apiKey: "key", customDomain: " \t")
        #expect(options.customDomain == " \t")
        #expect(options.customBaseURL == nil)
    }

    @Test func optionsWithInvalidCustomDomainThrow() {
        #expect(
            throws: ABAssignment.CustomDomainError(
                "customDomain must not contain a path, was '/path': 'api.customer.com/path'")
        ) {
            try ABAssignment.Options(appId: "myGame", apiKey: "key", customDomain: "api.customer.com/path")
        }
    }
}
