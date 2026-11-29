// 第三种驱动契约（Ray / dxawi 的 cat 风格）：export function __jsEvalReturn()
// 同时验证 ./lib/cat.js 的内置库回退
var B = 'https://fastly.jsdelivr.net/gh/dxawi/0@main';
var out = {};
var mod = await import(B + '/cat/cntv_open.js');
out.exports = Object.keys(mod);
var drv = (typeof mod.__jsEvalReturn === 'function') ? mod.__jsEvalReturn() : mod.default;
out.driverKeys = Object.keys(drv);
drv.init('');
var home = JSON.parse(await drv.home(false));
out.classCount = (home.class || []).length;
out.classList = (home.class || []).slice(0, 6).map(function (c) { return c.type_name + ':' + c.type_id; });
var tid = (home.class || [])[0] ? home.class[0].type_id : '';
if (tid) {
  var cat = JSON.parse(await drv.category(String(tid), 1, false, {}));
  out.catCount = (cat.list || []).length;
  out.catSample = (cat.list || []).slice(0, 3).map(function (v) { return v.vod_name; });
  var f = (cat.list || [])[0];
  if (f) {
    var det = JSON.parse(await drv.detail(f.vod_id));
    var d = (det.list || [])[0] || {};
    out.detailName = d.vod_name;
    out.detailTabs = d.vod_play_from;
    out.epCount = String(d.vod_play_url || '').split('#').length;
  }
}
__lastResult = out;
