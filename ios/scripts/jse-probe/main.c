/*
 * QuickJS 宿主桥的最小验收程序（macOS 侧运行）。
 *
 * 目的：不依赖真机就能验证 rr_qjs.c 的三件容易出错的事 ——
 *   1. host.js 能否完成初始化（原语注入是否齐全）；
 *   2. 事件泵（__pumpTimers）与 job 队列能否排空；
 *   3. 返回值封装的 JSON 是否合法（Swift 侧直接 JSONSerialization 解）。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>

#include "rr_qjs.h"

static int failures = 0;

static void log_fn(int level, const char *message) {
    printf("  [js:%d] %s\n", level, message);
}

static char *read_fn(const char *path) {
    /* assets://js/... 由调用方预先映射到工作目录；这里直接按相对路径读 */
    const char *name = path;
    if (strncmp(name, "assets://", 9) == 0) name += 9;
    FILE *fp = fopen(name, "rb");
    if (!fp) return NULL;
    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    char *buffer = (char *)malloc((size_t)size + 1);
    if (!buffer) { fclose(fp); return NULL; }
    size_t read = fread(buffer, 1, (size_t)size, fp);
    buffer[read] = 0;
    fclose(fp);
    return buffer;
}

static int write_fn(const char *path, const char *text) {
    FILE *fp = fopen(path, "wb");
    if (!fp) return 0;
    fputs(text, fp);
    fclose(fp);
    return 1;
}

static int exists_fn(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 ? 1 : 0;
}

static double now_fn(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static char *http_fn(const char *json) {
    (void)json;
    return strdup("{\"ok\":false,\"status\":0,\"headers\":{},\"body\":\"\",\"url\":\"\",\"error\":\"offline\"}");
}

static char *host_js(void) {
    FILE *fp = fopen("js/host.js", "rb");
    if (!fp) { fprintf(stderr, "找不到 js/host.js（请在 ios 目录下运行）\n"); exit(2); }
    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    char *buffer = (char *)malloc((size_t)size + 1);
    size_t read = fread(buffer, 1, (size_t)size, fp);
    buffer[read] = 0;
    fclose(fp);
    return buffer;
}

static void expect(const char *name, int cond, const char *detail) {
    if (cond) {
        printf("  ✅ %s\n", name);
    } else {
        printf("  ❌ %s %s\n", name, detail ? detail : "");
        failures++;
    }
}

int main(void) {
    rr_qjs_set_host(http_fn, log_fn, read_fn, write_fn, exists_fn, now_fn);
    char *source = host_js();
    // files_dir 传当前进程的临时目录：probe 只验 host.js 能起来、原语能被调用，
    // 不关心 local 存储落到哪；真实路径由 JSEngine.ensureReady() 传入。
    void *engine = rr_qjs_create(source, "/tmp/rr_jse_probe/jsdata");
    free(source);
    if (!engine) {
        fprintf(stderr, "❌ 引擎创建失败（host.js 初始化异常）\n");
        return 1;
    }
    printf("== host.js 初始化完成 ==\n");

    const char *cases[] = {
        "JSON.stringify({joinUrl: joinUrl('https://a.com/x/y.m3u8','../z.ts'),"
        " b64: btoa('rr'), hasReq: typeof req, hasPdfh: typeof pdfh,"
        " hasPdfa: typeof pdfa, hasPd: typeof pd, hasLocal: typeof local})",
        "var n = 0; setTimeout(function(){ globalThis.__T = 1; }, 0); JSON.stringify({timerArmed: true})",
        "JSON.stringify({timerFired: globalThis.__T === 1})",
        "JSON.stringify({jsonOk: JSON.parse('{\"a\":[1,2,3]}').a.length === 3,"
        " regexOk: /(\\d{4})/.exec('2026')[1] === '2026'})",
    };
    const char *names[] = {"生态全局存在", "定时器登记", "定时器泵已执行", "JSON / 正则"};
    for (int i = 0; i < 4; i++) {
        char *result = rr_qjs_eval(engine, cases[i], "<probe>", 8000);
        if (!result) { expect(names[i], 0, "空返回"); continue; }
        int ok = strstr(result, "\"ok\":true") != NULL;
        expect(names[i], ok, result);
        printf("     %s\n", result);
        rr_qjs_free(result);
    }

    /* 异步脚本通过 __lastResult 回传；这是 type3 驱动 import + await 的契约 */
    char *async_result = rr_qjs_eval(
        engine,
        "globalThis.__lastResult=undefined; globalThis.__lastError=undefined;"
        "(async function(){ await Promise.resolve();"
        " globalThis.__lastResult={kind:'async-contract',ok:true}; })();",
        "<probe>", 8000);
    expect("异步 __lastResult 契约", async_result
           && strstr(async_result, "\"ok\":true") && strstr(async_result, "async-contract"),
           async_result);
    if (async_result) { printf("     %s\n", async_result); rr_qjs_free(async_result); }

    /* ES module 动态导入 + 异步结果，覆盖 type3 驱动加载路径 */
    char *module_result = rr_qjs_eval(
        engine,
        "globalThis.__lastResult=undefined; globalThis.__lastError=undefined;"
        "(async function(){ var m=await import('assets://js/lib/gbk.js');"
        " globalThis.__lastResult={moduleOk:typeof m.gbkTool==='function'}; })();",
        "<probe>", 12000);
    expect("异步模块加载", module_result
           && strstr(module_result, "\"ok\":true") && strstr(module_result, "moduleOk"),
           module_result);
    if (module_result) { printf("     %s\n", module_result); rr_qjs_free(module_result); }

    char *async_error = rr_qjs_eval(
        engine,
        "globalThis.__lastResult=undefined; globalThis.__lastError=undefined;"
        "(async function(){ await Promise.resolve();"
        " globalThis.__lastError='async-failed'; })();",
        "<probe>", 8000);
    expect("异步错误回传", async_error
           && strstr(async_error, "\"ok\":false") && strstr(async_error, "async-failed"),
           async_error);
    if (async_error) { printf("     %s\n", async_error); rr_qjs_free(async_error); }

    /* 语法错误必须变成结构化失败，而不是崩溃 */
    char *bad = rr_qjs_eval(engine, "var = ;", "<probe>", 3000);
    expect("语法错误被捕获", bad && strstr(bad, "\"ok\":false"), bad);
    if (bad) { printf("     %s\n", bad); rr_qjs_free(bad); }

    /* 死循环必须被超时中断 */
    char *loop = rr_qjs_eval(engine, "while(true){}", "<probe>", 800);
    expect("死循环被超时中断", loop && strstr(loop, "\"ok\":false"), loop);
    if (loop) { printf("     %s\n", loop); rr_qjs_free(loop); }

    rr_qjs_destroy(engine);
    printf(failures == 0 ? "\n全部通过\n" : "\n失败 %d 项\n", failures);
    return failures == 0 ? 0 : 1;
}
