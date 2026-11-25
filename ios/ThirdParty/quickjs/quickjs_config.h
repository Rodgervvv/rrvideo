//
//  quickjs_config.h
//  RRVideo
//
//  通过 `-include` 强制注入到 QuickJS 的每个编译单元。
//
//  为什么不用 `-DCONFIG_VERSION=\"...\"`：xcodebuild 把 GCC_PREPROCESSOR_DEFINITIONS
//  里的引号吃掉后，宏会展开成 `2024 - 01 - 13` 这种算术表达式，
//  quickjs.c 里 `CONFIG_VERSION " version, %d-bit..."` 的字面量拼接就直接语法错误。
//  放在头文件里定义最稳，也不改动上游源码。
//

#ifndef RR_QUICKJS_CONFIG_H
#define RR_QUICKJS_CONFIG_H

#ifndef CONFIG_VERSION
#define CONFIG_VERSION "2024-01-13"
#endif

// BigInt / 十进制浮点。必须**所有编译单元一致**：libbf.c 靠这个开关决定是否编出
// USE_BF_DEC（`bfdec_normalize_and_round`、`mp_pow_dec` 在其中），
// quickjs.c 则靠它决定是否引用这些符号。少配一边就是链接期 undefined symbols。
#ifndef CONFIG_BIGNUM
#define CONFIG_BIGNUM 1
#endif

#endif /* RR_QUICKJS_CONFIG_H */
