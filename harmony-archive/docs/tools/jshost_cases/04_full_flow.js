// 完整用户链路：home → category → detail → play（360影视，drpy2 规则源）
var B = 'https://gh-proxy.com/raw.githubusercontent.com/yw88075/tvbox/main';
var out = {};
var mod = await import(B + '/dr/lib/drpy2.min.js');
var drv = mod.default;
drv.init(B + '/dr/js/360影视.js');

var home = JSON.parse(drv.home(true));
out.classes = (home.class || []).map(function (c) { return c.type_name + ':' + c.type_id; });
var tid = (home.class || [])[0].type_id;

var cat = JSON.parse(drv.category(String(tid), '1', false, {}));
out.listCount = (cat.list || []).length;
var first = (cat.list || [])[0];
out.pick = first.vod_name + ' | ' + first.vod_id;
out.pickPic = (first.vod_pic || '').substring(0, 60);

var det = JSON.parse(drv.detail(first.vod_id));
var d = (det.list || [])[0];
out.detailName = d.vod_name;
out.detailTabs = d.vod_play_from;
var eps = (d.vod_play_url || '').split('#');
out.epCount = eps.length;
out.epFirst = eps[0];

// 播放：取第一集 flag$url
var flag = (d.vod_play_from || '').split('$$$')[0];
var ep0 = eps[0].split('$');
var playRaw = drv.play(flag, ep0[1] || ep0[0], []);
var play = typeof playRaw === 'string' ? JSON.parse(playRaw) : playRaw;
out.playKeys = Object.keys(play);
out.playUrl = String(play.url || '').substring(0, 120);
out.playParse = play.parse;
out.playHeader = JSON.stringify(play.header || {}).substring(0, 120);

// 搜索
var sr = JSON.parse(drv.search('庆余年', false));
out.searchCount = (sr.list || []).length;
out.searchSample = (sr.list || []).slice(0, 2).map(function (v) { return v.vod_name; });
__lastResult = out;
