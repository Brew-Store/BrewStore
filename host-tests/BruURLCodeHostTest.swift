// BruURLCodeHostTest.swift
//
// BrewStore v1.0.0 host test — BruURLCode only.
// Run: swiftc ../Sources/BrewStore/Sources/BruURLCodes.swift \
//        BruURLCodeHostTest.swift -o /tmp/bru-url-test && /tmp/bru-url-test
// (from ~/workspace/brewstore/host-tests/, with the toolchain swiftc.)
// Foundation only; no UIKit / SwiftUI.

import Foundation

var passed = 0
var failed = 0
var total = 0

func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    total += 1
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(label)")
    }
}

func url(_ string: String) -> URL { URL(string: string)! }

@main struct BruURLCodeHostTestMain {
    static func main() {

// MARK: - Deep links

do {
    check("brewstore addsource url param",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=https%3A%2F%2Fexample.com%2Frepo.json"))?.absoluteString
          == "https://example.com/repo.json")
    check("brewstore source url param",
          BruURLCode.sourceURL(from: url("brewstore://source?url=https%3A%2F%2Fexample.com%2Fa.json"))?.absoluteString
          == "https://example.com/a.json")
    check("scarlet addsource",
          BruURLCode.sourceURL(from: url("scarlet://addsource?url=https%3A%2F%2Fscarlet.example.com%2Frepo.json"))?.absoluteString
          == "https://scarlet.example.com/repo.json")
    check("scarlet other path with url param",
          BruURLCode.sourceURL(from: url("scarlet://open?url=https%3A%2F%2Fexample.com%2Fb.json"))?.absoluteString
          == "https://example.com/b.json")
    check("esign addsource",
          BruURLCode.sourceURL(from: url("esign://addsource?url=https%3A%2F%2Fesign.example.com%2Frepo.json"))?.absoluteString
          == "https://esign.example.com/repo.json")
    check("esign other path with url param",
          BruURLCode.sourceURL(from: url("esign://import?url=https%3A%2F%2Fexample.com%2Fc.json"))?.absoluteString
          == "https://example.com/c.json")
    check("altstore source",
          BruURLCode.sourceURL(from: url("altstore://source?url=https%3A%2F%2Falt.example.com%2Fapps.json"))?.absoluteString
          == "https://alt.example.com/apps.json")
}

// MARK: - Param names + percent-decoding

do {
    check("source param accepted",
          BruURLCode.sourceURL(from: url("brewstore://addsource?source=https%3A%2F%2Fexample.com%2Fs.json"))?.absoluteString
          == "https://example.com/s.json")
    check("repo param accepted",
          BruURLCode.sourceURL(from: url("brewstore://addsource?repo=https%3A%2F%2Fexample.com%2Fr.json"))?.absoluteString
          == "https://example.com/r.json")
    check("url param wins over source param",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=https%3A%2F%2Fexample.com%2Ffirst.json&source=https%3A%2F%2Fexample.com%2Fsecond.json"))?.absoluteString
          == "https://example.com/first.json")
    check("percent-decoding of query value",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=https%3A%2F%2Fexample.com%2Frepo.json%3Ftoken%3Dabc%2526x%253D1"))?.absoluteString
          == "https://example.com/repo.json?token=abc%26x%3D1")
    check("http target accepted",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=http%3A%2F%2Fexample.com%2Frepo.json"))?.absoluteString
          == "http://example.com/repo.json")
}

// MARK: - Rejections

do {
    check("no query param is nil",
          BruURLCode.sourceURL(from: url("brewstore://addsource")) == nil)
    check("unrelated param is nil",
          BruURLCode.sourceURL(from: url("brewstore://addsource?foo=https%3A%2F%2Fexample.com%2Frepo.json")) == nil)
    check("non-http target rejected",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=ftp%3A%2F%2Fexample.com%2Frepo.json")) == nil)
    check("javascript target rejected",
          BruURLCode.sourceURL(from: url("brewstore://addsource?url=javascript%3Aalert(1)")) == nil)
    check("unrelated scheme rejected",
          BruURLCode.sourceURL(from: url("otherapp://addsource?url=https%3A%2F%2Fexample.com%2Frepo.json")) == nil)
    check("altsign scheme rejected",
          BruURLCode.sourceURL(from: url("altsign://addsource?url=https%3A%2F%2Fexample.com%2Frepo.json")) == nil)
    check("bare https non-json is nil",
          BruURLCode.sourceURL(from: url("https://example.com/index.html")) == nil)
    check("bare https json returned as-is",
          BruURLCode.sourceURL(from: url("https://example.com/repo.json"))?.absoluteString
          == "https://example.com/repo.json")
}

// MARK: - isSourceURL

do {
    check("isSourceURL brewstore", BruURLCode.isSourceURL(url("brewstore://addsource?url=https%3A%2F%2Fexample.com%2Fx.json")))
    check("isSourceURL scarlet", BruURLCode.isSourceURL(url("scarlet://anything")))
    check("isSourceURL esign", BruURLCode.isSourceURL(url("esign://anything")))
    check("isSourceURL altstore", BruURLCode.isSourceURL(url("altstore://source?url=https%3A%2F%2Fexample.com%2Fx.json")))
    check("isSourceURL https json", BruURLCode.isSourceURL(url("https://example.com/repo.json")))
    check("isSourceURL https json uppercase ext", BruURLCode.isSourceURL(url("https://example.com/REPO.JSON")))
    check("isSourceURL rejects https html", !BruURLCode.isSourceURL(url("https://example.com/page.html")))
    check("isSourceURL rejects unrelated scheme", !BruURLCode.isSourceURL(url("otherapp://x")))
    check("isSourceURL rejects altsign", !BruURLCode.isSourceURL(url("altsign://addsource?url=https%3A%2F%2Fexample.com%2Fx.json")))
}

print("PASS \(passed)/\(total)")
if failed > 0 {
    print("FAILED \(failed) checks")
    exit(1)
}
    }
}
