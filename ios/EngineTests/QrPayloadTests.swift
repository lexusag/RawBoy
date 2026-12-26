import XCTest
@testable import RawBoyEngine

/** A link's bar names the site that opens, whatever the code's author put around it. */
final class QrPayloadTests: XCTestCase {
    /** What the bar shows for a link: subdomains | domain. */
    private func shown(_ code: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case let .link(_, url, host) = QrPayload.parse(code) else { return nil }
        // Shown = opened: the same registered domain as the address the phone gets.
        XCTAssertNotNil(URL(string: url), file: file, line: line)
        let parts = LinkHost(host)
        XCTAssertEqual(parts.subdomains + parts.domain, host, file: file, line: line)
        return parts.subdomains + "|" + parts.domain
    }

    func testPlainLinks() {
        XCTAssertEqual(shown(" https://www.example.com/a?b=1 "), "|example.com")
        XCTAssertEqual(shown("HTTPS://EXAMPLE.COM/ABC"), "|example.com")
        XCTAssertEqual(shown("www.rawboy.app/camera"), "|rawboy.app")
        XCTAssertEqual(shown("https://news.bbc.co.uk/1"), "news.|bbc.co.uk")
        XCTAssertEqual(shown("https://shop.rozetka.com.ua"), "shop.|rozetka.com.ua")
        XCTAssertEqual(shown("https://www.com/"), "|www.com")
        XCTAssertEqual(shown("https://evil.io./x"), "|evil.io")
    }

    func testSubdomainsDontHideTheDomain() {
        XCTAssertEqual(shown("https://login.bank.com.evil.io/account"), "login.bank.com.|evil.io")
        XCTAssertEqual(shown("https://bank.com.ua.evil.io"), "bank.com.ua.|evil.io")
        let long = "https://" + String(repeating: "secure-login.", count: 15) + "bank.com.evil.io/bank.com"
        guard case let .link(_, _, host) = QrPayload.parse(long) else { return XCTFail("not a link") }
        let parts = LinkHost(host)
        XCTAssertEqual(parts.domain, "evil.io")
        XCTAssertEqual(parts.shortened.first, parts.subdomains)
        XCTAssertEqual(parts.shortened.suffix(3), ["…bank.com.", "…com.", "…"])
        XCTAssertEqual(LinkHost("evil.io").shortened, [""])
        XCTAssertEqual(LinkHost("a.evil.io").shortened, ["a.", "…"])
    }

    func testUserNameIsNotTheSite() {
        XCTAssertEqual(shown("https://bank.com@evil.io/"), "|evil.io")
        XCTAssertEqual(shown("https://bank.com:443@evil.io/"), "|evil.io")
        XCTAssertEqual(shown("https://bank.com%2Flogin@evil.io/x"), "|evil.io")
        XCTAssertEqual(shown("https://bank.com\\@evil.io/"), "|evil.io")
        XCTAssertEqual(shown("https://a@bank.com@evil.io/"), "|evil.io")
        // After the slash it is only a path.
        XCTAssertEqual(shown("https://bank.com/@evil.io"), "|bank.com")
        XCTAssertEqual(shown("https://evil.io?bank.com"), "|evil.io")
        XCTAssertEqual(shown("https://evil.io#@bank.com"), "|evil.io")
    }

    func testPortsAndAddresses() {
        XCTAssertEqual(shown("http://user@host.test:8080/x"), "|host.test")
        XCTAssertEqual(shown("https://bank.com.evil.io:8443"), "bank.com.|evil.io")
        XCTAssertEqual(shown("http://192.168.1.20:8765/abcd"), "|192.168.1.20")
        XCTAssertEqual(shown("http://[::1]:80/x"), "|[::1]")
    }

    func testLookAlikeLetters() {
        XCTAssertEqual(shown("https://xn--80ak6aa92e.com"), "|xn--80ak6aa92e.com")
        // Cyrillic letters in a Latin name.
        XCTAssertEqual(shown("https://\u{0440}\u{0430}ypal.com/a"), "|xn--ypal-43d9g.com")
        XCTAssertEqual(shown("https://приклад.укр/шлях"), "|приклад.укр")
        XCTAssertEqual(shown("https://evil\u{3002}io/"), "|evil.io")
        XCTAssertEqual(shown("https://ev%69l.io/"), "|evil.io")
    }

    func testUnreadableAddressIsText() {
        for code in ["https://a\u{202E}b.com/", "https://"] {
            guard case .text = QrPayload.parse(code) else { return XCTFail(code) }
        }
    }
}
