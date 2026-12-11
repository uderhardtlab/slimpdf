// Spike: can mutool run (1) list image objects, (2) fingerprint them, (3) match drawn images back to objects?
var file = scriptArgs[0];
var doc = Document.openDocument(file);
function fp(image) {
  var w = image.getWidth(), h = image.getHeight();
  var pix = image.toPixmap(32, 32);
  var px = pix.getPixels(), n = px.length, s = 0;
  for (var i = 0; i < n; i++) s = (s * 31 + px[i]) % 2147483647;
  return w + "x" + h + ":" + pix.getNumberOfComponents() + ":" + s;
}
var byFp = {}, count = 0;
var n = doc.countObjects();
for (var i = 1; i < n; i++) {
  var o = doc.newIndirect(i, 0);
  try {
    if (!o.isStream()) continue;
    var st = o.get("Subtype");
    if (!st || String(st) != "/Image") continue;
    var img = doc.loadImage(o);
    var key = fp(img);
    (byFp[key] = byFp[key] || []).push(i);
    count++;
    if (count <= 4) print("obj " + i + " " + key + " filter=" + String(o.get("Filter")) + " cs=" + String(o.get("ColorSpace")).substring(0, 30) + " len=" + String(o.get("Length")) + " smask=" + String(o.get("SMask")));
  } catch (e) { print("obj " + i + " error " + e); }
}
print("image objects: " + count + ", distinct fingerprints: " + Object.keys(byFp).length);
var uses = {}, unmatched = 0;
var np = doc.countPages();
for (var p = 0; p < np; p++) {
  var page = doc.loadPage(p);
  page.run({ fillImage: function (image, ctm, alpha) {
    var key = fp(image);
    if (!byFp[key]) { unmatched++; return; }
    var wpt = Math.sqrt(ctm[0]*ctm[0] + ctm[1]*ctm[1]), hpt = Math.sqrt(ctm[2]*ctm[2] + ctm[3]*ctm[3]);
    var u = uses[key] = uses[key] || { w: 0, h: 0, n: 0 };
    u.w = Math.max(u.w, wpt); u.h = Math.max(u.h, hpt); u.n++;
  } }, Matrix.identity);
}
print("drawn images not matched to an object: " + unmatched);
var keys = Object.keys(uses), shown = 0;
for (var k = 0; k < keys.length && shown < 12; k++) {
  var u = uses[keys[k]], dims = keys[k].split(":")[0].split("x");
  var ppi = dims[0] / (u.w / 72);
  if (u.n > 1 || ppi > 300) { print("objs " + byFp[keys[k]].join(",") + " " + keys[k].split(":")[0] + " uses " + u.n + " max shown " + u.w.toFixed(0) + "x" + u.h.toFixed(0) + " pt => " + ppi.toFixed(0) + " ppi at largest use"); shown++; }
}
