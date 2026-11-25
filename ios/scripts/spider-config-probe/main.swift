import Foundation

var failures = 0

func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        print("  PASS \(name)")
    } else {
        print("  FAIL \(name)")
        failures += 1
    }
}

let config = #"""
{
  "name": "Probe",
  "spider": "https://mirror.example/spider/",
  "sites": [
    {
      "key": "js_ok",
      "name": "JS source",
      "type": 3,
      "api": "./js/site.js",
      "ext": "./rules/rule.json",
      "searchable": 1
    },
    {
      "key": "js_xbpq",
      "name": "Java source",
      "type": 3,
      "api": "csp_Test"
    },
    {
      "key": "cms_ok",
      "name": "CMS source",
      "type": 0,
      "api": "./api.php"
    }
  ],
  "parses": [
    {
      "name": "default_parse",
      "type": 1,
      "url": "/parse/api.php"
    }
  ]
}
"""#

do {
    let parsed = try ConfigParser.parse(
        config,
        configName: "Probe",
        baseURL: "https://config.example/tvbox/config.json"
    )
    check("three sites imported", parsed.sites.count == 3)

    let js = parsed.sites.first { $0.key == "js_ok" }
    print("  driver=\(js?.driver ?? "nil")")
    print("  ext=\(js?.ext ?? "nil")")
    var decorated = Site()
    decorated.name = "❤️无尽资源"
    check("decorative source prefix is hidden", decorated.displayName == "无尽资源")
    check("JS source is runnable", js?.runnable == true)
    check("JS source is playable", js?.isPlayableSource == true)
    check("driver uses spider base", js?.driver == "https://mirror.example/spider/js/site.js")
    check("ext uses spider base", js?.ext == "https://mirror.example/spider/rules/rule.json")
    check("type3 label is neutral", js?.sourceLabel == "JS 源")

    let xbpq = parsed.sites.first { $0.key == "js_xbpq" }
    check("XBPQ source is disabled", xbpq?.runnable == false)
    check("XBPQ source is not playable", xbpq?.isPlayableSource == false)
    check("XBPQ reason is explicit", xbpq?.unsupported.contains("XBPQ") == true)

    let cms = parsed.sites.first { $0.key == "cms_ok" }
    print("  cms=\(cms?.api ?? "nil")")
    check("CMS API uses config base", cms?.api == "https://config.example/tvbox/api.php")

    check("one parse rule imported", parsed.parseRules.count == 1)
    check("parse rule resolves root-relative URL",
          parsed.parseRules.first?.url == "https://config.example/parse/api.php")

    var entry = ConfigEntry(
        name: "Probe",
        kind: .tvbox,
        sourceURL: "https://config.example/tvbox/config.json",
        sites: parsed.sites,
        parseRules: parsed.parseRules
    )
    let encoded = try JSONEncoder().encode(entry)
    let decoded = try JSONDecoder().decode(ConfigEntry.self, from: encoded)
    check("config round-trips", decoded.parseRules?.count == 1)

    entry.parseRules = nil
    let legacy = try JSONEncoder().encode(entry)
    let legacyDecoded = try JSONDecoder().decode(ConfigEntry.self, from: legacy)
    check("config decoding remains backward compatible", legacyDecoded.parseRules == nil)
} catch {
    print("  FAIL config parser threw: \(error.localizedDescription)")
    failures += 1
}

if failures == 0 {
    print("\nAll spider config checks passed")
} else {
    print("\n\(failures) spider config check(s) failed")
}
exit(failures == 0 ? 0 : 1)
