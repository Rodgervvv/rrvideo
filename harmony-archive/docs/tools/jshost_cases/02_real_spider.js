// 真实蜘蛛：小马线路的 6F02.js（爱奇艺），ext 为规则文件
var out = { steps: [] };
function step(s) { out.steps.push(s); }
var mod = await import('https://szyyds.cn/js/6F02.js');
step('import ok, exports=' + Object.keys(mod).join(','));
var drv = mod.default;
step('driver keys=' + Object.keys(drv).slice(0, 12).join(','));
drv.init('https://szyyds.cn/js/3c16.js');
step('init ok, title=' + (drv.getRule ? drv.getRule('title') : 'n/a') + ', host=' + (drv.getRule ? drv.getRule('host') : 'n/a'));
var homeRaw = drv.home(true);
var home = typeof homeRaw === 'string' ? JSON.parse(homeRaw) : homeRaw;
out.homeKeys = Object.keys(home);
out.classCount = (home.class || []).length;
out.classSample = (home.class || []).slice(0, 4).map(function (c) { return c.type_name + '/' + c.type_id; });
var tid = (home.class || [])[0] ? home.class[0].type_id : '';
if (tid) {
  var catRaw = drv.category(String(tid), '1', false, {});
  var cat = typeof catRaw === 'string' ? JSON.parse(catRaw) : catRaw;
  out.catCount = (cat.list || []).length;
  out.catPage = cat.page;
  out.catPageCount = cat.pagecount;
  out.catSample = (cat.list || []).slice(0, 3).map(function (v) { return v.vod_name + ' | ' + v.vod_id; });
}
__lastResult = out;
