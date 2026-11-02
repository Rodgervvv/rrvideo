/*
 * 引擎与测试台共用的纯逻辑工具（无 hilog / NAPI 依赖）。
 * js_engine.cpp（设备侧）与 tools/jshost_test.cpp（macOS 侧）都包含本头，
 * 保证两边对 URL 解析、模块寻址、基64 的行为完全一致。
 */
#ifndef TVBOX_JS_UTIL_H
#define TVBOX_JS_UTIL_H

#include <cctype>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

namespace tvbox {

inline bool HasScheme(const std::string &s, const char *scheme) {
    size_t n = strlen(scheme);
    if (s.size() < n) return false;
    for (size_t i = 0; i < n; i++) {
        if (tolower((unsigned char)s[i]) != tolower((unsigned char)scheme[i])) return false;
    }
    return true;
}

inline bool IsAbsoluteUrl(const std::string &s) {
    return HasScheme(s, "http://") || HasScheme(s, "https://") || HasScheme(s, "assets://") ||
           HasScheme(s, "file://");
}

/** 去掉 query/fragment 后取目录部分（保留尾 '/'） */
inline std::string DirOf(const std::string &url) {
    std::string u = url;
    size_t cut = u.find_first_of("?#");
    if (cut != std::string::npos) u = u.substr(0, cut);
    size_t slash = u.rfind('/');
    size_t schemePos = u.find("://");
    if (slash == std::string::npos) return u + "/";
    if (schemePos != std::string::npos && slash < schemePos + 3) return u + "/";
    return u.substr(0, slash + 1);
}

inline std::string NormalizePath(const std::string &path) {
    std::vector<std::string> out;
    size_t i = 0;
    while (i < path.size()) {
        size_t next = path.find('/', i);
        std::string seg = (next == std::string::npos) ? path.substr(i) : path.substr(i, next - i);
        if (seg == "..") {
            if (!out.empty()) out.pop_back();
        } else if (!seg.empty() && seg != ".") {
            out.push_back(seg);
        }
        if (next == std::string::npos) break;
        i = next + 1;
    }
    std::string joined;
    for (size_t k = 0; k < out.size(); k++) {
        if (k) joined.push_back('/');
        joined += out[k];
    }
    return joined;
}

/** 相对 specifier 解析：支持绝对 URL、根相对、./ 与 bare 相对 */
inline std::string JoinUrl(const std::string &base, const std::string &rel) {
    if (IsAbsoluteUrl(rel)) return rel;
    if (rel.empty()) return base;

    if (rel[0] == '/') {
        size_t schemePos = base.find("://");
        if (schemePos == std::string::npos) return rel;
        size_t hostEnd = base.find('/', schemePos + 3);
        std::string origin = (hostEnd == std::string::npos) ? base : base.substr(0, hostEnd);
        return origin + rel;
    }

    std::string dir = DirOf(base);
    size_t schemePos = dir.find("://");
    if (schemePos == std::string::npos) return dir + rel;
    size_t pathStart = dir.find('/', schemePos + 3);
    if (pathStart == std::string::npos) return dir + rel;
    std::string prefix = dir.substr(0, pathStart + 1);
    std::string tail = NormalizePath(dir.substr(pathStart + 1) + rel);
    return prefix + tail;
}

inline std::string Base64Encode(const uint8_t *data, size_t len) {
    static const char *kTable = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve(((len + 2) / 3) * 4);
    size_t i = 0;
    while (i + 2 < len) {
        uint32_t v = (data[i] << 16) | (data[i + 1] << 8) | data[i + 2];
        out.push_back(kTable[(v >> 18) & 63]);
        out.push_back(kTable[(v >> 12) & 63]);
        out.push_back(kTable[(v >> 6) & 63]);
        out.push_back(kTable[v & 63]);
        i += 3;
    }
    if (i + 1 == len) {
        uint32_t v = data[i] << 16;
        out.push_back(kTable[(v >> 18) & 63]);
        out.push_back(kTable[(v >> 12) & 63]);
        out.push_back('=');
        out.push_back('=');
    } else if (i + 2 == len) {
        uint32_t v = (data[i] << 16) | (data[i + 1] << 8);
        out.push_back(kTable[(v >> 18) & 63]);
        out.push_back(kTable[(v >> 12) & 63]);
        out.push_back(kTable[(v >> 6) & 63]);
        out.push_back('=');
    }
    return out;
}

inline std::string Base64Decode(const std::string &b64) {
    static int8_t table[256];
    static bool init = false;
    if (!init) {
        for (int i = 0; i < 256; i++) table[i] = -1;
        const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (int i = 0; i < 64; i++) table[(unsigned char)t[i]] = (int8_t)i;
        init = true;
    }
    std::string bin;
    bin.reserve(b64.size() * 3 / 4 + 3);
    uint32_t acc = 0;
    int bits = 0;
    for (char c : b64) {
        int8_t v = table[(unsigned char)c];
        if (v < 0) continue;
        acc = (acc << 6) | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            bin.push_back((char)((acc >> bits) & 0xFF));
        }
    }
    return bin;
}

inline std::string EscapeJson(const std::string &s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if ((unsigned char)c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", (unsigned char)c);
                    out += buf;
                } else {
                    out.push_back(c);
                }
        }
    }
    return out;
}

inline bool ReadFileToString(const std::string &path, std::string &out) {
    std::ifstream f(path, std::ios::binary);
    if (!f.good()) return false;
    std::ostringstream ss;
    ss << f.rdbuf();
    out = ss.str();
    return true;
}

/** 去掉 query/fragment 后的文件名（用于内置库回退匹配） */
inline std::string BasenameOf(const std::string &url) {
    std::string u = url;
    size_t cut = u.find_first_of("?#");
    if (cut != std::string::npos) u = u.substr(0, cut);
    size_t slash = u.rfind('/');
    return (slash == std::string::npos) ? u : u.substr(slash + 1);
}

/** 从 {"body":"<base64>"} 形态的响应里取 body 并解码 */
inline bool ExtractBodyB64(const std::string &respJson, std::string &out) {
    size_t p = respJson.find("\"body\":\"");
    if (p == std::string::npos) return false;
    p += 8;
    size_t e = respJson.find('"', p);
    if (e == std::string::npos) return false;
    out = Base64Decode(respJson.substr(p, e - p));
    return true;
}

}  // namespace tvbox

#endif  // TVBOX_JS_UTIL_H
