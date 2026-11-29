# DoH 加密 DNS + 放行自签证书 调研报告（影视仓移植规划 §3.7）

> 调研日期：2026-10-29。对应规划：`harmony/docs/影视仓逆向移植规划-2026-10-29.md` §3.7（调研项，产出物即本文）。
> 结论先行：**标准 ArkTS HTTP 栈做不到，必须 NDK libcurl（+ mbedTLS）**；技术上可行、
> 包体积约 +2MB、维护成本中等；建议**仅作为标准通道失败后的重试通道**（灰度、默认关）。

---

## 1. 需求来源与证据等级

- 影视仓 `util/OkGoHelper.java`（B 级，dex2c）：`dnsOverHttps` / `getDohUrl(int)` / `dnsHttpsList`（行 19-20/60/66）、`setOkHttpSsl`（行 78，trust-all）。
- `Spider.safeDns()`（A 级）。
- 这是"影视仓能打开的站别人打不开"的核心：**采集站域名污染 + 自签名证书泛滥**。

## 2. 平台缺口（已对 SDK d.ts 核实）

| 能力 | @ohos.net.http 现状 | 证据 |
|---|---|---|
| 自定义 DNS 解析（DoH） | **不暴露任何 DNS 钩子**，域名解析跟随系统 | `@ohos.net.http.d.ts` 全文无 resolver/dns 相关 API |
| 忽略证书校验（trust-all） | **无证书校验旁路开关**；`usingProxy` 之外没有任何 TLS 定制点 | 同上（`http.HttpRequestOptions` 仅 method/header/extraData/timeout/proxy 等） |
| SNI 限制 | "IP 直连 + Host 头"对 HTTPS 不可行（SNI 在握手期发出，无法绕过） | TLS 1.2/1.3 行为，平台无关 |

→ 结论：ArkTS 层无解；唯一出路是 NDK 层自带网络栈（libcurl 的 `CURLOPT_DOH_URL` 与
`CURLOPT_SSL_VERIFYPEER=0` 都在 curl 能力范围内）。

## 3. 可行性取证（本机 DevEco SDK 实测）

- **NDK 工具链存在**：`/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/llvm/bin/`
  下有 `aarch64-unknown-linux-ohos-clang`（clang 15.0.4，实测 `--version` 通过），sysroot
  `native/sysroot` 含 `usr/lib/aarch64-linux-ohos` 全套目标平台库。
- **sysroot 无 TLS 库**：`grep ssl|crypto|curl` 仅命中系统私有库（`libnet_ssl.so` 等不可直接链接）。
  → libcurl 必须连带编译一个 TLS 后端。
- libcurl 8.x 自带 DoH 支持（`CURLOPT_DOH_URL`，需线程化解析器或 c-ares；libcurl 默认
  threaded resolver 即可）；mbedTLS 3.x 可作为 TLS 后端（`-DCURL_USE_MBEDTLS=ON`）。

## 4. 推荐构建配方（spike 时照抄）

```
# 1) mbedTLS 3.x（静态库）
cmake -B build -DCMAKE_TOOLCHAIN_FILE=<ohos-toolchain.cmake> \
  -DCMAKE_BUILD_TYPE=Release -DENABLE_TESTING=OFF -DENABLE_PROGRAMS=OFF \
  -DBUILD_SHARED_LIBS=OFF
# 2) libcurl 8.x（静态库，DoH + mbedTLS）
cmake -B build -DCMAKE_TOOLCHAIN_FILE=<ohos-toolchain.cmake> \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DCURL_USE_MBEDTLS=ON -DMBEDTLS_INCLUDE_DIRS=... -DMBEDTLS_LIBRARIES=... \
  -DENABLE_ARES=OFF -DUSE_LIBIDN2=OFF -DBUILD_CURL_EXE=OFF -DBUILD_LIBCURL_DOCS=OFF
```

- 工具链文件：声明 `CMAKE_SYSTEM_NAME=ohos`、`CMAKE_ANDROID_API` 对应 API 26、
  编译器指向上面实测的 `aarch64-unknown-linux-ohos-clang`（DevEco 新建 native 工程会自动生成，可直接借用）。
- napi 封装为 `nativeHttp` 模块：`fetch(url, {doh: url, insecure: bool, timeoutMs})` →
  `napi_async_work` 后台线程执行，回调返回 body/status。仅暴露**重试通道**语义。

## 5. 体积与维护成本

| 项 | 估算（aarch64，stripped） |
|---|---|
| libcurl 静态链接增量 | ~700 KB |
| mbedTLS 三件套（tls/crypto/x509） | ~1.2 MB |
| 合计 HAP 增量（仅 arm64） | **约 +2 MB**（现包 7.3MB，增量 ~27%，可接受） |

维护成本：上游安全补丁跟随（curl/mbedtls 各自每年 2-4 个 CVE 修复版）；CMake 配置一次性；
napi 层薄、接口稳定。**中低**。

## 6. 安全与合规红线（必须写死在实现里）

1. `insecure`（跳过证书校验）**绝不全局开启**——等价于把用户流量暴露给任意中间人。
   仅允许在「DoH 重试通道」内部、且用户在设置页显式打开"允许自签证书"时生效；
   默认两条都关。
2. 该通道属于"工程能力"，不新增内容功能，与交接文档 §45 批次的边界一致。
3. DoH 上游默认用生态公共 resolver（如 `https://223.5.5.5/resolve` 阿里 / `https://doh.pub/dns-query` 腾讯），
   可配置；请求量天然低（每域名一次，带缓存）。

## 7. 与 §2.2 ijkplayer 兜底的边界

| 维度 | ijkplayer 兜底 | DoH/libcurl 通道 |
|---|---|---|
| 解决什么 | **流格式播不出**（H.265/裸 TS/怪容器，解码层） | **域名解析不到/证书不可信**（网络层） |
| 作用点 | 播放器内核 | HTTP 抓取与重试（配置/列表/直链校验） |
| 相互依赖 | 无。ijkplayer 内部 IO 也吃 DNS 污染，但它有自己的网络层，两期互不阻塞 | 同左 |

两者正交；若 ijkplayer 先落地且其 IO 支持替换 header/代理，可把 DoH 解析结果以
"IP + SNI"喂给它——这是后期优化，不进第一批。

## 8. 实施清单（下个 spike，估 1-2 人日）

1. 从 DevEco 新建 native 模板取 `ohos-toolchain.cmake`；
2. 按第 4 节配方编译 curl+mbedtls，产出 `.a` 并链接进 `entry/src/main/cpp`；
3. napi `nativeHttp.fetch(url, opts)` + 灰度开关（设置页「网络」卡内，默认关）；
4. 验收：用已污染域名样本对比「标准通道失败 → 重试通道成功」；体积实测进包；
5. 失败预案：若 curl 对 ohos sysroot 兼容性报错（getaddrinfo 差异等），回退调研
   `@ohos.net.socket` 自实现 DoH（JSON over HTTPS 可手写，但证书旁路无解 → 该预案只解 DoH 不解自签）。

---

**结论**：可行性成立（工具链实测存在）、+2MB 体积可接受、安全边界可控；
**待办**：spike 编译与 napi 封装按第 8 节排期，与 §3.6 ArkWeb 嗅探同属"单独排期"档。
