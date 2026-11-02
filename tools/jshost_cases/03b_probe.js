var B = 'https://gh-proxy.com/raw.githubusercontent.com/yw88075/tvbox/main';
console.log('A: start');
var mod = await import(B + '/dr/lib/drpy2.min.js');
console.log('B: imported, keys=' + Object.keys(mod.default).join(','));
var drv = mod.default;
console.log('C: typeof init=' + typeof drv.init + ' getRule=' + typeof drv.getRule);
var rawRule = req(B + '/dr/js/ddys.js', { method: 'GET' }).content;
console.log('D: rule len=' + rawRule.length + ' head=' + rawRule.substring(0, 60).replace(/\n/g, ' '));
try {
  drv.init(rawRule);
  console.log('E: init(rawText) ok');
} catch (e) {
  console.log('E-FAIL: ' + (e && e.message));
}
try {
  var r = drv.getRule('title');
  console.log('F: title=' + r);
} catch (e) {
  console.log('F-FAIL: ' + (e && e.message));
}
try {
  var h = drv.home(true);
  console.log('G: home(' + typeof h + ') len=' + String(h).length);
  console.log('G-head: ' + String(h).substring(0, 200));
} catch (e) {
  console.log('G-FAIL: ' + (e && e.message));
}
__lastResult = { done: true };
