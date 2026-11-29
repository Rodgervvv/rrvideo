var out = {};
out.math = 1 + 1;
out.types = [typeof req, typeof http, typeof local, typeof console, typeof print, typeof setTimeout];
// 注意：atob/btoa 按 Web 规范是「字节串」语义，非 UTF-8 安全，
// 所以 atob(btoa('中文ok')) 本来就该是乱码（浏览器亦如此），这不是 bug。
out.atob = atob(btoa('中文ok'));
var m = await import('assets://js/lib/cat.js');
out.catKeys = Object.keys(m);
var $ = m.cheerio.load('<div class="l"><a href="/p/1.m3u8">影片A</a><a href="http://h/2.m3u8">影片B</a></div>');
out.titles = $('a').map(function (i, el) { return $(el).text(); }).get();
out.hrefs = $('a').map(function (i, el) { return $(el).attr('href'); }).get();
out.crypto = typeof m.Crypto.MD5 === 'function' ? m.Crypto.MD5('abc').toString() : 'no-md5';
local.set('probe_key', 'probe_value');
out.localRead = local.get('probe_key');
out.bytesRoundTrip = __utf8Decode(__utf8Encode('中文测试')) === '中文测试';
__lastResult = out;
