//
//  rr_qjs.h
//  RRVideo
//
//  type3（JS 源 / drpy / TVBox spider）所需的 JS 运行时。
//
//  设计口径与 HarmonyOS 版保持一致：C 侧只做「执行 + 原语」，所有网络、文件、
//  日志都通过函数指针回调宿主（Swift）。这样 JS 引擎本身零业务逻辑，
//  host.js 里那套 Spider 生态 API 可以原样复用、两边行为一致。
//

#ifndef RR_QJS_H
#define RR_QJS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 阻塞式 HTTP。入参 reqJson、返回值 respJson 均为 malloc 出来的 UTF-8 字符串
/// （由引擎负责 free）。返回 NULL 表示不可用。
typedef char *(*rr_http_fn)(const char *req_json);
typedef void (*rr_log_fn)(int level, const char *message);
typedef char *(*rr_read_fn)(const char *path);
typedef int (*rr_write_fn)(const char *path, const char *text);
typedef int (*rr_exists_fn)(const char *path);
typedef double (*rr_time_fn)(void);

/// 注册宿主能力。必须在创建引擎之前调用。
void rr_qjs_set_host(rr_http_fn http, rr_log_fn log, rr_read_fn read,
                     rr_write_fn write, rr_exists_fn exists, rr_time_fn now);

/// 创建引擎并立即执行 host.js 预置脚本。
/// 返回 NULL 表示初始化失败（内存不足 / host.js 语法错误）。
// files_dir：host.js 在求值时就会读 `globalThis.__filesDir` 来定 local 存储路径
// （见 Resources/js/host.js 的 storePath）。所以必须在求值 host.js **之前**注入，
// 否则 local.get/set 会写 "undefined/spider_store.json"。传 NULL 时回落到空串。
void *rr_qjs_create(const char *host_js, const char *files_dir);

void rr_qjs_destroy(void *handle);

/// 执行脚本。返回 JSON：
///   {"ok":true,"value":"...","ms":123}
///   {"ok":false,"error":"...","ms":123}
/// `value` 是脚本完成值的字符串形态（字符串原样，其余走 JSON.stringify）。
/// 返回值需用 rr_qjs_free 释放。
char *rr_qjs_eval(void *handle, const char *code, const char *filename, int timeout_ms);

void rr_qjs_free(char *pointer);

#ifdef __cplusplus
}
#endif

#endif /* RR_QJS_H */
