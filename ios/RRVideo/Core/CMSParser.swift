import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum PlayListParser {
    static func parseGroups(from: String, playURL: String) -> [PlayGroup] {
        let froms = from.isEmpty ? [] : from.components(separatedBy: "$$$")
        guard !playURL.isEmpty else { return [] }
        let urlGroups = playURL.components(separatedBy: "$$$")
        var groups: [PlayGroup] = []
        for (groupIndex, rawGroup) in urlGroups.enumerated() {
            let title: String
            if groupIndex < froms.count, !froms[groupIndex].trimmingCharacters(in: .whitespaces).isEmpty {
                title = froms[groupIndex].trimmingCharacters(in: .whitespaces)
            } else {
                title = "线路\(groupIndex + 1)"
            }
            var episodes: [Episode] = []
            for (episodeIndex, rawItem) in rawGroup.components(separatedBy: "#").enumerated() {
                let item = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !item.isEmpty else { continue }
                if let separator = item.firstIndex(of: "$") {
                    let name = String(item[..<separator]).trimmingCharacters(in: .whitespaces)
                    let url = String(item[item.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                    if !url.isEmpty {
                        episodes.append(Episode(name: name.isEmpty ? "第\(episodeIndex + 1)集" : name, url: url))
                    }
                } else {
                    episodes.append(Episode(name: "第\(episodeIndex + 1)集", url: item))
                }
            }
            if !episodes.isEmpty {
                groups.append(PlayGroup(from: title, episodes: episodes))
            }
        }
        return groups
    }

    static func encode(_ groups: [PlayGroup]) -> (String, String) {
        let from = groups.map(\.from).joined(separator: "$$$")
        let urls = groups.map { group in
            group.episodes.map { "\($0.name)$\($0.url)" }.joined(separator: "#")
        }.joined(separator: "$$$")
        return (from, urls)
    }
}

enum CMSJSONParser {
    static func parse(_ text: String, siteKey: String) throws -> VideoPage {
        let root = try JSONCleaner.object(from: text)
        var page = VideoPage()
        for object in root.array("class") {
            let id = object.string("type_id")
            let name = object.string("type_name")
            guard !id.isEmpty, !name.isEmpty else { continue }
            page.classes.append(TypeClass(typeId: id, typeName: name, typePid: object.string("type_pid", "")))
        }
        page.page = max(1, root.int("page", 1))
        page.pageCount = max(1, root.int("pagecount", 1))
        page.total = root.int("total", 0)
        for object in root.array("list") {
            if let movie = movie(from: object, siteKey: siteKey) {
                page.list.append(movie)
            }
        }
        return page
    }

    static func movie(from object: [String: Any], siteKey: String) -> Movie? {
        let id = object.string("vod_id")
        let name = object.string("vod_name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty || !name.isEmpty else { return nil }
        var movie = Movie()
        movie.vodId = id
        movie.name = name
        movie.pic = object.string("vod_pic").trimmingCharacters(in: .whitespacesAndNewlines)
        movie.remarks = object.string("vod_remarks").trimmingCharacters(in: .whitespacesAndNewlines)
        movie.year = object.string("vod_year")
        movie.area = object.string("vod_area")
        movie.typeName = object.string("type_name")
        movie.typeId = object.string("type_id")
        movie.actor = HTMLText.plain(object.string("vod_actor"))
        movie.director = HTMLText.plain(object.string("vod_director"))
        // 红牛等源的正片简介放在 `vod_blurb`，`vod_content` 可能是空的；
        // 详情页简介优先取 content，空则回退 blurb，避免整个简介区消失。
        let content = object.string("vod_content")
        let blurb = object.string("vod_blurb")
        movie.content = HTMLText.plain(!content.isEmpty ? content : blurb)
        movie.playFrom = object.string("vod_play_from")
        movie.playUrl = object.string("vod_play_url")
        movie.updateMs = MovieMeta.timeMs(object.string("vod_time"))
        movie.pubMs = MovieMeta.timeMs(object.string("vod_pubdate"))
        movie.siteKey = siteKey
        return movie
    }

    static func filters(from text: String) throws -> [FilterGroup] {
        let root = try JSONCleaner.object(from: text)
        guard let rawGroups = root["filters"] as? [[String: Any]] else { return [] }
        var groups: [FilterGroup] = []
        for raw in rawGroups {
            let key = raw.string("key", raw.string("k"))
            guard !key.isEmpty, let values = raw["value"] as? [Any] else { continue }
            var items: [FilterValue] = []
            for value in values {
                var itemValue = ""
                var itemName = ""
                if let text = value as? String {
                    itemValue = text
                    itemName = text
                } else if let object = value as? [String: Any] {
                    itemValue = object.string("v", object.string("value"))
                    itemName = object.string("n", object.string("name", itemValue))
                }
                if !itemValue.isEmpty {
                    items.append(FilterValue(v: itemValue, n: itemName.isEmpty ? itemValue : itemName))
                }
            }
            if items.count > 1 {
                groups.append(FilterGroup(key: key, name: raw.string("name", key), values: items))
            }
        }
        return groups
    }
}

final class CMSXMLParser: NSObject, XMLParserDelegate {
    private(set) var page = VideoPage()
    private(set) var classes: [TypeClass] = []
    private var siteKey = ""
    private var currentMovie: Movie?
    private var currentGroups: [PlayGroup] = []
    private var inDD = false
    private var ddFlag = ""
    private var ddText = ""
    private var currentField: String?
    private var fieldText = ""
    private var currentClassID = ""
    private var currentClassPid = ""
    private var currentClassName = ""
    private var inTy = false
    private var parseError: Error?

    private let fieldTags: Set<String> = [
        "id", "name", "pic", "note", "actor", "director", "year", "area",
        "type", "state", "last", "pubdate", "content", "blurb", "des"
    ]

    static func parse(_ text: String, siteKey: String) throws -> VideoPage {
        let header = String(text.prefix(600)).lowercased()
        if header.contains("<!doctype") || header.contains("<html") {
            throw RRVideoError.parse("接口返回的是网页而非数据（可能被网络拦截或源已失效）")
        }
        guard let data = text.data(using: .utf8) else {
            throw RRVideoError.parse("XML 不是 UTF-8 文本")
        }
        let delegate = CMSXMLParser()
        delegate.siteKey = siteKey
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        if !ok, delegate.page.list.isEmpty, delegate.classes.isEmpty {
            throw RRVideoError.parse(parser.parserError?.localizedDescription ?? "XML 解析失败")
        }
        if !delegate.classes.isEmpty {
            delegate.page.classes = delegate.classes
        }
        return delegate.page
    }

    static func parseClasses(_ text: String) throws -> [TypeClass] {
        let page = try parse(text, siteKey: "")
        return page.classes.filter { !$0.typeName.isEmpty }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        switch name {
        case "ty":
            currentClassID = attributeDict["id"] ?? attributeDict["type_id"] ?? ""
            currentClassPid = attributeDict["type_pid"] ?? attributeDict["pid"] ?? ""
            currentClassName = ""
            inTy = true
        case "list":
            page.page = max(1, Int(attributeDict["page"] ?? "") ?? 1)
            page.pageCount = max(1, Int(attributeDict["pagecount"] ?? "") ?? 1)
            page.total = Int(attributeDict["total"] ?? "") ?? 0
        case "video":
            var movie = Movie()
            movie.siteKey = siteKey
            currentMovie = movie
            currentGroups = []
        case "dd":
            inDD = true
            ddFlag = attributeDict["flag"] ?? ""
            ddText = ""
        default:
            if currentMovie != nil, !inDD, fieldTags.contains(name) {
                currentField = name
                fieldText = ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTy {
            currentClassName += string
        } else if inDD {
            ddText += string
        } else if currentField != nil {
            fieldText += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        let string = TextDecoder.decode(CDATABlock)
        if inTy { currentClassName += string }
        else if inDD { ddText += string }
        else if currentField != nil { fieldText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        if name == "ty" {
            let className = currentClassName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !className.isEmpty {
                classes.append(TypeClass(typeId: currentClassID.isEmpty ? "\(classes.count + 1)" : currentClassID,
                                         typeName: className,
                                         typePid: currentClassPid.isEmpty ? "0" : currentClassPid))
            }
            currentClassID = ""
            currentClassPid = ""
            currentClassName = ""
            inTy = false
            return
        }
        if name == "dd", inDD {
            var episodes: [Episode] = []
            for (index, raw) in ddText.components(separatedBy: "#").enumerated() {
                let item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !item.isEmpty else { continue }
                if let separator = item.firstIndex(of: "$"), item.distance(from: item.startIndex, to: separator) > 0 {
                    let episodeName = String(item[..<separator]).trimmingCharacters(in: .whitespaces)
                    let url = String(item[item.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                    if !url.isEmpty { episodes.append(Episode(name: episodeName, url: url)) }
                } else {
                    episodes.append(Episode(name: "第\(index + 1)集", url: item))
                }
            }
            if !episodes.isEmpty {
                currentGroups.append(PlayGroup(from: ddFlag.isEmpty ? "默认" : ddFlag, episodes: episodes))
            }
            inDD = false
            ddFlag = ""
            ddText = ""
            return
        }
        if name == "video" {
            if var movie = currentMovie {
                if !currentGroups.isEmpty {
                    let pair = PlayListParser.encode(currentGroups)
                    movie.playFrom = pair.0
                    movie.playUrl = pair.1
                }
                page.list.append(movie)
            }
            currentMovie = nil
            currentGroups = []
            currentField = nil
            return
        }
        if currentField == name, var movie = currentMovie {
            assign(field: name, value: fieldText.trimmingCharacters(in: .whitespacesAndNewlines), movie: &movie)
            currentMovie = movie
            currentField = nil
            fieldText = ""
        }
    }

    private func assign(field: String, value: String, movie: inout Movie) {
        guard !value.isEmpty else { return }
        switch field {
        case "id": if movie.vodId.isEmpty { movie.vodId = value }
        case "name": if movie.name.isEmpty { movie.name = value }
        case "pic": movie.pic = value
        case "note": movie.remarks = value
        case "actor": movie.actor = HTMLText.plain(value)
        case "director": movie.director = HTMLText.plain(value)
        case "year": movie.year = value
        case "area": movie.area = value
        case "type": if movie.typeName.isEmpty { movie.typeName = value }
        case "state": if movie.remarks.isEmpty { movie.remarks = value }
        case "last": movie.updateMs = MovieMeta.timeMs(value)
        case "pubdate": movie.pubMs = MovieMeta.timeMs(value)
        case "content": movie.content = HTMLText.plain(value)
        case "blurb", "des": if movie.content.isEmpty { movie.content = HTMLText.plain(value) }
        default: break
        }
    }
}
