import Foundation

/// type3（TVBox JS 蜘蛛）协议层。
///
/// QuickJS 与 host.js 只负责执行；这里负责驱动脚本、调用约定、结果映射，
/// 以及把驱动对象缓存在同一个 JS 运行时里。
final class JSSpider: @unchecked Sendable {
    static let shared = JSSpider()

    struct PlayResult: Sendable {
        var parse: Int = 0
        var url: String = ""
        var jx: String = ""
        var headers: [String: String] = [:]
    }

    private init() {}

    func classes(site: Site) async throws -> [TypeClass] {
        let home = try await home(site: site, args: "[true]")
        return parseClasses(home)
    }

    func filters(site: Site, typeID: String) async throws -> [FilterGroup] {
        guard !typeID.isEmpty else { return [] }
        let home = try await home(site: site, args: "[true]")
        guard let filters = home["filters"] as? [String: Any],
              let rawGroups = filters[typeID] as? [[String: Any]] else { return [] }
        return rawGroups.compactMap { raw in
            let key = raw.string("key", raw.string("k"))
            guard !key.isEmpty else { return nil }
            var values: [FilterValue] = []
            for rawValue in raw["value"] as? [Any] ?? [] {
                if let text = rawValue as? String, !text.isEmpty {
                    values.append(FilterValue(v: text, n: text))
                } else if let object = rawValue as? [String: Any] {
                    let value = object.string("v", object.string("value"))
                    let name = object.string("n", object.string("name", value))
                    if !value.isEmpty || !name.isEmpty {
                        values.append(FilterValue(v: value, n: name.isEmpty ? value : name))
                    }
                }
            }
            return FilterGroup(key: key, name: raw.string("name", key), values: values)
        }
    }

    func list(site: Site, typeID: String, page: Int,
              filters: [String: String]) async throws -> VideoPage {
        if typeID.isEmpty {
            return try await homePage(site: site)
        }
        return try await categoryPage(site: site, typeID: typeID, page: page, filters: filters)
    }

    private func categoryPage(site: Site, typeID: String, page: Int,
                              filters: [String: String]) async throws -> VideoPage {
        let pageText = "\(max(1, page))"
        let args = "[\(literal(typeID)),\(literal(pageText)),false,\(literal(filters))]"
        let object = try await invokeObject(site: site, method: "category", args: args)
        return videoPage(from: object, siteKey: site.key, fallbackPage: page)
    }

    func homePage(site: Site) async throws -> VideoPage {
        let object = (try? await home(site: site, args: "[]")) ?? [:]
        var result = videoPage(from: object, siteKey: site.key, fallbackPage: 1)
        result.classes = parseClasses(object)
        if result.list.isEmpty {
            return try await categoryPage(site: site, typeID: "", page: 1, filters: [:])
        }
        result.page = 1
        result.pageCount = 1
        return result
    }

    func detail(site: Site, id: String) async throws -> Movie? {
        let object = try await invokeObject(site: site, method: "detail",
                                            args: "[\(literal(id))]")
        for raw in object.array("list") {
            if let movie = CMSJSONParser.movie(from: raw, siteKey: site.key) { return movie }
        }
        return nil
    }

    func search(site: Site, keyword: String, page: Int) async throws -> VideoPage {
        let args = "[\(literal(keyword)),false,\(literal("\(max(1, page))"))]"
        let object = try await invokeObject(site: site, method: "search", args: args)
        return videoPage(from: object, siteKey: site.key, fallbackPage: page)
    }

    /// `flag` 是线路名，`id` 是详情页 `vod_play_url` 中该集的地址/标识。
    func play(site: Site, flag: String, id: String) async throws -> PlayResult {
        let args = "[\(literal(flag)),\(literal(id)),[]]"
        let object = try await invokeObject(site: site, method: "play", args: args)
        var result = PlayResult()
        result.parse = object.int("parse", 0)
        result.url = object.string("url")
        result.jx = object.string("jx")
        let rawHeaders = object["header"] as? [String: Any]
            ?? object["headers"] as? [String: Any] ?? [:]
        for (key, value) in rawHeaders {
            result.headers[key] = "\(value)"
        }
        return result
    }

    // MARK: - 执行与装配

    private func home(site: Site, args: String) async throws -> [String: Any] {
        let object = try await invokeObject(site: site, method: "home", args: args)
        return object
    }

    private func videoPage(from object: [String: Any], siteKey: String,
                           fallbackPage: Int) -> VideoPage {
        var result = VideoPage()
        result.page = max(1, object.int("page", fallbackPage))
        result.pageCount = max(1, object.int("pagecount", 1))
        result.total = object.int("total", 0)
        result.classes = parseClasses(object)
        for raw in object.array("list") {
            if let movie = CMSJSONParser.movie(from: raw, siteKey: siteKey) {
                result.list.append(movie)
            }
        }
        if result.total == 0 { result.total = result.list.count }
        return result
    }

    private func parseClasses(_ home: [String: Any]) -> [TypeClass] {
        home.array("class").compactMap { raw in
            let id = raw.string("type_id")
            let name = raw.string("type_name")
            guard !id.isEmpty, !name.isEmpty else { return nil }
            // ★缺省用空串而不是 "0"：ClassTree 靠「空串 = 源没给 pid」来启用扁平表恢复。
            //   写成 "0" 会被当成「明确的顶级」，两级结构恢复直接失效（首页会堆几十个平级分类）。
            return TypeClass(typeId: id, typeName: name, typePid: raw.string("type_pid", ""))
        }
    }

    private func invokeObject(site: Site, method: String, args: String) async throws -> [String: Any] {
        let raw = try await invoke(site: site, method: method, args: args)
        if raw.isEmpty || raw == "null" || raw == "undefined" {
            return [:]
        }
        var object = try JSONCleaner.object(from: raw)
        if let nested = object["json"] as? String, !nested.isEmpty {
            object = try JSONCleaner.object(from: nested)
        }
        return object
    }

    private func invoke(site: Site, method: String, args: String) async throws -> String {
        guard site.runnable, !site.driver.isEmpty else {
            throw RRVideoError.unsupported(site.unsupported.isEmpty ? "该 JS 源不可运行" : site.unsupported)
        }
        let timeout = max(8_000, min(45_000, site.effectiveTimeoutMs))
        let script = buildScript(site: site, method: method, args: args)
        // 站点级 UA / header：在真正发请求的 Swift 侧合并（host.js 只读 options.headers）。
        var context: [String: String] = site.extras?.header ?? [:]
        let siteUA = site.ua.trimmingCharacters(in: .whitespacesAndNewlines)
        if !siteUA.isEmpty { context["User-Agent"] = siteUA }
        JSHostHTTP.shared.setSiteContext(headers: context)
        defer { JSHostHTTP.shared.setSiteContext(headers: [:]) }
        let result = await evaluate(script, filename: "spider:\(method)", timeoutMs: timeout)
        guard result.ok else {
            let message = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            throw RRVideoError.parse(message.isEmpty ? "JS 蜘蛛执行失败" : message)
        }
        var text = result.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\""), text.hasSuffix("\""),
           let data = text.data(using: .utf8),
           let unwrapped = try? JSONSerialization.jsonObject(with: data) as? String {
            text = unwrapped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private func evaluate(_ script: String, filename: String,
                          timeoutMs: Int) async -> JSEngine.EvalResult {
        await withCheckedContinuation { continuation in
            JSEngine.shared.evalAsync(script, filename: filename, timeoutMs: timeoutMs) { result in
                continuation.resume(returning: result)
            }
        }
    }

    /// 与鸿蒙版 `JsSpider.buildScript()` 保持同一契约。
    private func buildScript(site: Site, method: String, args: String) -> String {
        let driver = literal(site.driver)
        let ext = literal(site.ext)
        let methodLiteral = literal(method)
        let key = literal("\(site.driver)|\(site.ext)")
        let arguments = args.isEmpty ? "[]" : args
        return """
        globalThis.__lastResult = undefined;
        globalThis.__lastError = undefined;
        (async function () {
          try {
            var mod = await import(\(driver));
            var drv = null;
            if (mod && typeof mod.__jsEvalReturn === 'function') {
              drv = mod.__jsEvalReturn();
            } else if (mod && mod.default) {
              drv = mod.default;
              if (typeof drv.__jsEvalReturn === 'function') { drv = drv.__jsEvalReturn(); }
            }
            if (!drv) { drv = mod; }
            if (!drv) { throw new Error('驱动脚本没有导出对象: ' + \(driver)); }
            var key = \(key);
            if (globalThis.__drvKey !== key) {
              var extSpec = \(ext);
              if (typeof drv.init === 'function' && extSpec && extSpec.length > 0) {
                if (extSpec.charAt(0) === '{' || extSpec.charAt(0) === '[') {
                  try { drv.init(JSON.parse(extSpec)); } catch (e) { drv.init(extSpec); }
                } else {
                  drv.init(extSpec);
                }
              }
              globalThis.__drvKey = key;
              globalThis.__drv = drv;
            } else if (globalThis.__drv) {
              drv = globalThis.__drv;
            }
            var fn = drv[\(methodLiteral)];
            if (typeof fn !== 'function') {
              throw new Error('驱动未实现入口 ' + \(methodLiteral));
            }
            var out = fn.apply(drv, \(arguments));
            if (out && typeof out.then === 'function') { out = await out; }
            if (typeof out === 'string') {
              var text = out.trim();
              if (text.length > 0 && (text.charAt(0) === '{' || text.charAt(0) === '[')) {
                try { out = JSON.parse(text); } catch (e) {}
              }
            }
            globalThis.__lastResult = out;
          } catch (e) {
            globalThis.__lastError = (e && (e.stack || e.message)) ? (e.stack || e.message) : String(e);
            globalThis.__nativeLog('error', '[spider] ' + globalThis.__lastError);
          }
        })();
        """
    }

    private func literal(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("["), text.hasSuffix("]") else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }

    private func literal(_ values: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
