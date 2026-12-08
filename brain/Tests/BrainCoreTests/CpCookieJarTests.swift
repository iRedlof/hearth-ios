import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BrainCore

private func reply(_ headers: [String: String]) -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: "https://account.chargepoint.com/")!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: headers)!
}

@Suite struct CpCookieJarTests {
    @Test func keepsOnlyTheThreeChargePointCookies() {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=c1; Max-Age=7200; Path=/, "
            + "auth-session=a1; Max-Age=15552000; Expires=Sat, 05 Jun 2027 09:00:00 GMT; Path=/, "
            + "datadome=d1; Max-Age=31536000; Domain=.chargepoint.com, tracking=x; Path=/"]))

        #expect(jar.cookies == ["coulomb_sess": "c1", "auth-session": "a1", "datadome": "d1"])
        #expect(jar.header == "coulomb_sess=c1; auth-session=a1; datadome=d1")
    }

    @Test func rollsCoulombSessFromEveryReplyAndKeepsTheOthers() {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=c1; Path=/, auth-session=a1; Path=/, datadome=d1; Path=/"]))
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=c2; Max-Age=7200; Path=/"]))
        jar.absorb(reply([:]))

        #expect(jar.cookies == ["coulomb_sess": "c2", "auth-session": "a1", "datadome": "d1"])
        #expect(jar.header == "coulomb_sess=c2; auth-session=a1; datadome=d1")
    }

    @Test func readsTheHeaderWhateverItsCase() {
        var jar = CpCookieJar()
        jar.absorb(reply(["set-cookie": "coulomb_sess=lower; Path=/"]))
        #expect(jar.cookies == ["coulomb_sess": "lower"])
        jar.absorb(reply(["SET-COOKIE": "coulomb_sess=upper; Path=/"]))
        #expect(jar.cookies == ["coulomb_sess": "upper"])
    }

    @Test func aCookieWhoseNameMerelyEndsInAKeptNameIsIgnored() {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "xcoulomb_sess=wrong; Path=/, my-auth-session=wrong; Path=/"]))
        #expect(jar.cookies.isEmpty)
        #expect(jar.header == "")
    }

    @Test func anEmptiedCookieIsDropped() {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=c1; Path=/, auth-session=a1; Path=/"]))
        jar.absorb(reply(["Set-Cookie": "auth-session=; Max-Age=0; Path=/"]))
        #expect(jar.cookies == ["coulomb_sess": "c1"])
    }

    @Test func survivesACodableRoundTrip() throws {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=c1; Path=/, datadome=d1; Path=/"]))
        let decoded = try JSONDecoder().decode(CpCookieJar.self, from: JSONEncoder().encode(jar))
        #expect(decoded == jar)
        #expect(decoded.header == "coulomb_sess=c1; datadome=d1")
    }

    @Test func neverPrintsCookieValues() {
        var jar = CpCookieJar()
        jar.absorb(reply(["Set-Cookie": "coulomb_sess=fake-coulomb; Path=/, auth-session=fake-auth; Path=/"]))
        var dumped = ""
        dump(jar, to: &dumped)
        for text in [String(describing: jar), String(reflecting: jar), dumped] {
            #expect(!text.contains("fake-coulomb"))
            #expect(!text.contains("fake-auth"))
        }
    }
}
