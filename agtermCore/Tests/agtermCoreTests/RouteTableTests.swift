import Foundation
import Testing
@testable import agtermCore

struct RouteTableTests {
    private let ports = RouterPorts(http: 80, https: 443)

    private func http(_ host: String, _ port: Int = 5173, path: String? = nil) -> LocalRoute {
        LocalRoute(host: host, path: path, target: "http://127.0.0.1:\(port)")
    }

    private func tcp(_ host: String, listen: Int?, target: Int) -> LocalRoute {
        LocalRoute(host: host, kind: .tcp, target: "tcp://127.0.0.1:\(target)", listenPort: listen)
    }

    private func refusal(_ route: LocalRoute, in table: RouteTable = RouteTable()) -> String? {
        do {
            _ = try table.validated(route, ports: ports)
            return nil
        } catch {
            return (error as? LocalRouteError)?.message ?? "\(error)"
        }
    }

    // MARK: names

    @Test func hostIsWrittenInLowerCase() throws {
        #expect(try RouteTable().validated(http("Feat-Login.Shop"), ports: ports).host == "feat-login.shop")
    }

    @Test(arguments: ["-shop", "shop-", "sh_op", "", "a..b", String(repeating: "x", count: 64), "магазин"])
    func badNameIsRefused(_ host: String) {
        #expect(refusal(http(host)) != nil)
    }

    @Test func branchNameGetsASuggestion() {
        #expect(refusal(http("feat/login.shop"))?.contains("Try \"feat-login.shop\"") == true)
    }

    @Test func nameWithAPathGetsBothSuggestions() {
        let text = refusal(http("shop/blog"))
        #expect(text?.contains("\"shop-blog\"") == true)
        #expect(text?.contains("the name \"shop\" with the path \"/blog\"") == true)
    }

    @Test func nameWithTheDomainIsRefused() {
        #expect(refusal(http("shop.localhost"))?.contains("write \"shop\"") == true)
    }

    @Test func routerIsReservedButNotNamesUnderIt() {
        #expect(refusal(http("Router"))?.contains("reserved") == true)
        #expect(refusal(http("feat.router")) == nil)
    }

    @Test(arguments: [("feat/login", "feat-login"), ("Fix: The Bug!", "fix-the-bug"), ("///", "x")])
    func slug(_ text: String, _ slug: String) {
        #expect(LocalRoute.slug(text) == slug)
    }

    // MARK: paths

    @Test(arguments: [("/blog", "/blog"), ("/blog/", "/blog"), ("/docs/v2", "/docs/v2"), ("/~me", "/~me"), ("/", nil), ("", nil)])
    func pathIsNormalized(_ given: String, _ expected: String?) throws {
        #expect(try LocalRoute.normalizedPath(given) == expected)
    }

    @Test(arguments: ["blog", "/a//b", "/a/../b", "/a/./b", "/a%20b", "/a?b", "/a#b", "/" + String(repeating: "a", count: 200)])
    func badPathIsRefused(_ path: String) {
        #expect(refusal(http("shop", path: path))?.contains("path") == true)
    }

    // MARK: targets

    @Test(arguments: ["http://[::1]:3000", "http://localhost:3000", "https://127.0.0.1:8443", "http://127.0.0.1:3000/"])
    func loopbackTargetIsAccepted(_ target: String) {
        #expect(refusal(LocalRoute(host: "shop", target: target)) == nil)
    }

    @Test(arguments: ["http://192.168.1.5:3000", "http://example.com:80", "http://127.0.0.1", "http://127.0.0.1:0", "http://127.0.0.1:70000", "ftp://x", ""])
    func otherTargetIsRefused(_ target: String) {
        #expect(refusal(LocalRoute(host: "shop", target: target))?.contains("target") == true)
    }

    @Test func aPortAloneIsATargetOnThisMac() throws {
        let web = try RouteTable().validated(LocalRoute(host: "shop", target: "8000"), ports: ports)
        #expect(web.target == "http://localhost:8000")
        #expect(try RouteTarget(web.target).addresses == ["127.0.0.1", "::1"])
        let database = try RouteTable().validated(LocalRoute(host: "db", kind: .tcp, target: "5432"), ports: ports)
        #expect(database.target == "tcp://localhost:5432")
        #expect(database.listenPort == 0)
    }

    @Test func schemeMustMatchTheKind() {
        #expect(refusal(LocalRoute(host: "shop", target: "tcp://127.0.0.1:1")) != nil)
        #expect(refusal(LocalRoute(host: "db", kind: .tcp, target: "http://127.0.0.1:1")) != nil)
    }

    // MARK: folders

    @Test(arguments: [
        ("file:///Users/me/site", "/Users/me/site"), ("/Users/me/site/", "/Users/me/site"),
        ("file:///Users/me//my site", "/Users/me/my site"), ("/Users/./me", "/Users/me"),
    ])
    func folderIsNormalized(_ given: String, _ folder: String) throws {
        let route = try RouteTable().validated(LocalRoute(host: "docs", target: given), ports: ports)
        #expect(route.folder == folder)
    }

    @Test(arguments: ["file://site", "file:///Users/me/../other", "/", "file:////", "/a\nb", "/a\r\nb"])
    func badFolderIsRefused(_ target: String) {
        #expect(refusal(LocalRoute(host: "docs", target: target))?.contains("folder") == true)
    }

    @Test func folderIsOnlyForHTTP() {
        #expect(refusal(LocalRoute(host: "db", kind: .tcp, target: "/srv/db")) == "a folder is only for HTTP routes")
    }

    // MARK: rules per kind

    @Test func listenPortRules() {
        let table = RouteTable([tcp("db.shop", listen: 15_432, target: 55_001)])
        #expect(refusal(tcp("cache", listen: 80, target: 6_379), in: table) != nil)
        #expect(refusal(tcp("cache", listen: 5_432, target: 5_432), in: table)?.contains("connect to itself") == true)
        #expect(refusal(tcp("cache", listen: 15_432, target: 6_379), in: table)?.contains("\"db.shop\"") == true)
        #expect(refusal(tcp("db.shop", listen: 15_432, target: 55_002), in: table) == nil)
        #expect(throws: LocalRouteError.self) {
            try table.validated(tcp("cache", listen: 8_443, target: 1), ports: RouterPorts(http: 8_080, https: 8_443))
        }
    }

    @Test func fieldsOfTheOtherKindAreRefused() {
        var web = http("shop")
        web.listenPort = 15_000
        #expect(refusal(web) != nil)
        var database = tcp("db", listen: 15_432, target: 5_432)
        database.httpsOnly = true
        #expect(refusal(database) != nil)
        database = tcp("db", listen: 15_432, target: 5_432)
        database.path = "/x"
        #expect(refusal(database) != nil)
        web = http("shop")
        web.stripPath = true
        #expect(refusal(web) != nil)
    }

    @Test func tcpRouteAndPathRoutesDoNotShareAName() {
        #expect(refusal(http("db", path: "/x"), in: RouteTable([tcp("db", listen: 15_432, target: 5_432)])) != nil)
        #expect(refusal(tcp("shop", listen: 15_432, target: 5_432), in: RouteTable([http("shop", path: "/blog")])) != nil)
        #expect(refusal(tcp("shop", listen: 15_432, target: 5_432), in: RouteTable([http("shop")])) == nil)
    }

    @Test func longNoteIsRefused() {
        var route = http("shop")
        route.note = String(repeating: "é", count: 501)
        #expect(refusal(route) != nil)
    }

    // MARK: lookup

    @Test(arguments: [
        ("shop.localhost", "shop"), ("feat-login.shop.localhost", "feat-login.shop"), ("other.shop.localhost", "shop"),
        ("blog.localhost", nil), ("shop.localhost:8443", "shop"), ("Shop.LocalHost.", "shop"), ("localhost", nil),
        ("shop.example.com", nil), ("", nil), (":80", nil),
    ])
    func lookupByName(_ name: String, _ key: String?) {
        let table = RouteTable([http("shop"), http("feat-login.shop", 5_174)])
        #expect(table.lookup(host: name, path: "/")?.key == key)
        #expect(table.serves(name) == (key != nil))
    }

    @Test(arguments: [("/blog", true), ("/blog/post", true), ("/blogger", false), ("/Blog", false), ("/", false), ("/blog%2Fx", false)])
    func pathMatches(_ request: String, _ expected: Bool) {
        #expect(RouteTable.matches("/blog", request) == expected)
        #expect(RouteTable.matches(nil, request))
    }

    @Test func longestPathWinsOnOneName() {
        let table = RouteTable([http("shop"), http("shop", path: "/blog"), http("shop", path: "/blog/admin")])
        #expect(table.lookup(host: "shop.localhost", path: "/blog/admin/x")?.key == "shop/blog/admin")
        #expect(table.lookup(host: "shop.localhost", path: "/blog/x")?.key == "shop/blog")
        #expect(table.lookup(host: "shop.localhost", path: "/blogger")?.key == "shop")
    }

    @Test func nearestNameWinsOverALongerPath() {
        let table = RouteTable([http("shop"), http("shop", path: "/blog"), http("feat-x.shop")])
        #expect(table.lookup(host: "feat-x.shop.localhost", path: "/blog")?.key == "feat-x.shop")
    }

    @Test func branchWithOnePathUsesTheParentForTheRest() {
        let table = RouteTable([http("shop"), http("feat-x.shop", path: "/blog")])
        #expect(table.lookup(host: "feat-x.shop.localhost", path: "/blog/1")?.key == "feat-x.shop/blog")
        #expect(table.lookup(host: "feat-x.shop.localhost", path: "/products")?.key == "shop")
    }

    @Test func nameWithOnlyAPathIsServedButHasNoRoot() {
        let table = RouteTable([http("shop", path: "/blog")])
        #expect(table.lookup(host: "shop.localhost", path: "/") == nil)
        #expect(table.serves("shop.localhost"))
    }

    @Test func tcpRouteIsNeverFoundByName() {
        let table = RouteTable([tcp("db.shop", listen: 15_432, target: 5_432)])
        #expect(table.lookup(host: "db.shop.localhost", path: "/") == nil)
        #expect(!table.serves("db.shop.localhost"))
    }

    // MARK: the table

    @Test func routesAreSortedByProjectWithItsOwnNameFirst() {
        let table = RouteTable([http("api.shop"), http("shop", path: "/blog"), http("zoo"), http("blog"), http("shop"), http("admin.shop")])
        #expect(table.routes.map(\.key) == ["blog", "shop", "shop/blog", "admin.shop", "api.shop", "zoo"])
    }

    @Test func aKeyIsReadAsAPersonWritesIt() {
        #expect(LocalRoute.key(from: " Shop.localhost/Blog/ ") == "shop/Blog")
        #expect(LocalRoute.key(from: "API.shop") == "api.shop")
    }

    @Test func addressUsesHTTPSAndHidesStandardPorts() {
        let route = http("shop", path: "/blog")
        #expect(route.address(ports: ports) == "https://shop.localhost/blog")
        #expect(route.address(ports: RouterPorts(http: 10_080, https: 10_443)) == "https://shop.localhost:10443/blog")
        #expect(route.address(ports: RouterPorts(http: 80, https: nil)) == "http://shop.localhost/blog")
        #expect(tcp("db.shop", listen: 15_432, target: 1).address(ports: ports) == "db.shop.localhost:15432")
    }

    @Test func aRouteFromAnotherVersionDecodesWithDefaults() throws {
        let json = Data(#"{"host":"shop","target":"http://127.0.0.1:1","future":true}"#.utf8)
        #expect(try JSONDecoder().decode(LocalRoute.self, from: json) == http("shop", 1))
    }
}
