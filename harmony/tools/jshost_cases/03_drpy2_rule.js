// drpy2 + 规则对象（心魔 35 源的标准形态）：
// 关键点：assets://js/lib 走内置库，./模板.js 与 ./gbk.js 相对 drpy2 自身 URL 解析
var B = 'https://gh-proxy.com/raw.githubusercontent.com/yw88075/tvbox/main';
var out = { steps: [] };
function step(s) { out.steps.push(s); }
var mod = await import(B + '/dr/lib/drpy2.min.js');
step('import ok: ' + Object.keys(mod.default).join(','));
var drv = mod.default;
drv.init(B + '/dr/js/ddys.js');
step('init ok, title=' + drv.getRule('title') + ' host=' + drv.getRule('host'));
var home = JSON.parse(drv.home(true));
out.classCount = (home.class || []).length;
out.classSample = (home.class || []).slice(0, 5).map(function (c) { return c.type_name + '/' + c.type_id; });
var tid = (home.class || [])[0] ? home.class[0].type_id : '';
if (tid) {
  var cat = JSON.parse(drv.category(String(tid), '1', false, {}));
  out.catCount = (cat.list || []).length;
  out.catSample = (cat.list || []).slice(0, 3).map(function (v) { return v.vod_name; });
  var first = (cat.list || [])[0];
  if (first) {
    var det = JSON.parse(drv.detail(first.vod_id));
    out.detailName = (det.list || [])[0] ? det.list[0].vod_name : '';
    out.detailFlags = (det.list || [])[0] ? (det.list[0].vod_play_from || '') : '';
    var fl = ((det.list || [])[0] || {}).vod_play_url || '';
    out.epCount = fl.split('#').length;
    out.epSample = fl.split('#').slice(0, 2);
  }
}
var sr = JSON.parse(drv.search('庆余年', false));
out.searchCount = (sr.list || []).length;
out.searchSample = (sr.list || []).slice(0, 3).map(function (v) { return v.vod_name; });
__lastResult = out;
