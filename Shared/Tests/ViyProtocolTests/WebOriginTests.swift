import Testing
import ViyProtocol

@Suite struct WebOriginTests {
    @Test(arguments: [("https://Login.Example.com/a?token=x#y", "https://login.example.com"), ("https://example.com:443/", "https://example.com"), ("http://localhost:8080/x", "http://localhost:8080"),
                      ("http://example.com:443", "http://example.com:443"), ("https://good.example@evil.example/", "https://evil.example"), ("http://[::1]:81/", "http://[::1]:81"), ("https://xn--e1afmkfd.example", "https://xn--e1afmkfd.example")])
    func onlyTheOriginIsLeft(_ address: String, _ origin: String) { #expect(WebOrigin.of(address) == origin) }

    @Test(arguments: ["", "about:blank", "data:text/html,x", "blob:https://example.com/1", "file:///Users/a/x.html", "javascript:1", "example.com", "https://", "https:///x", "https://a b/"])
    func whatIsNoPageOfAServerHasNone(_ address: String) { #expect(WebOrigin.of(address) == nil) }
}
