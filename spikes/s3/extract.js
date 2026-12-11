// Spike: write each candidate picture (downscaled to its largest shown size) as PNG plus a JSON manifest.
// args: in.pdf outDir thresholdPPI targetPPI
var file = scriptArgs[0], outDir = scriptArgs[1], TH = parseFloat(scriptArgs[2]), TG = parseFloat(scriptArgs[3]);
var doc = Document.openDocument(file);
function fp(image) {
  var pix = image.toPixmap(32, 32), px = pix.getPixels(), s = 0;
  for (var i = 0; i < px.length; i++) s = (s * 31 + px[i]) % 2147483647;
  return image.getWidth() + "x" + image.getHeight() + ":" + pix.getNumberOfComponents() + ":" + s;
}
function S(v) { return (v === null || v === undefined) ? "null" : String(v); }
var objs = {}, n = doc.countObjects();
for (var i = 1; i < n; i++) {
  var o = doc.newIndirect(i, 0);
  try {
    if (!o.isStream() || S(o.get("Subtype")) != "/Image") continue;
    var img = doc.loadImage(o), key = fp(img);
    (objs[key] = objs[key] || []).push(i);
  } catch (e) {}
}
var uses = {};
for (var p = 0; p < doc.countPages(); p++) {
  doc.loadPage(p).run({ fillImage: function (image, ctm, alpha) {
    var key = fp(image); if (!objs[key]) return;
    var u = uses[key] = uses[key] || { w: 0, h: 0 };
    u.w = Math.max(u.w, Math.sqrt(ctm[0]*ctm[0] + ctm[1]*ctm[1])); u.h = Math.max(u.h, Math.sqrt(ctm[2]*ctm[2] + ctm[3]*ctm[3]));
  } }, Matrix.identity);
}
var out = [];
for (var key in uses) {
  var ids = objs[key];
  for (var j = 0; j < ids.length; j++) {
    var o = doc.newIndirect(ids[j], 0), img = doc.loadImage(o);
    var w = img.getWidth(), h = img.getHeight(), u = uses[key];
    var filter = S(o.get("Filter")), bpcO = o.get("BitsPerComponent"), bpc = bpcO ? bpcO.asNumber() : 0;
    var cs = img.getColorSpace(), nc = cs ? cs.getNumberOfComponents() : 0;
    var csS = S(o.get("ColorSpace")), csO = o.get("ColorSpace");
    var skip = null;
    if (S(o.get("ImageMask")) == "true") skip = "mask";
    else if (bpc != 8) skip = "bpc";
    else if (nc != 1 && nc != 3) skip = "colour";
    else if (csS.indexOf("Indexed") >= 0 || (csO && csO.isArray() && S(csO.get(0)) == "/Indexed")) skip = "indexed";
    else if (S(o.get("Mask")) != "null" || S(o.get("Decode")) != "null") skip = "mask-or-decode";
    else if (filter != "/FlateDecode" && filter != "/DCTDecode" && filter != "null") skip = "filter";
    var ppi = Math.max(w / (u.w / 72), h / (u.h / 72));
    var tw = w, th = h;
    if (ppi > TH) { var k = TG / ppi; tw = Math.max(1, Math.round(w * k)); th = Math.max(1, Math.round(h * k)); }
    var rec = { obj: ids[j], w: w, h: h, tw: tw, th: th, ppi: Math.round(ppi), filter: filter, comps: nc, bytes: o.readRawStream().getLength(), skip: skip, smask: S(o.get("SMask")) != "null" };
    if (!skip && (filter != "/DCTDecode" || tw != w)) {
      rec.png = outDir + "/img-" + ids[j] + ".png";
      img.toPixmap(tw, th).saveAsPNG(rec.png);
    }
    out.push(rec);
  }
}
print(JSON.stringify(out));
