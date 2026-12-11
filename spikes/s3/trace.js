// Spike: list every image drawn on a page with its displayed size (from the full transform).
var file = scriptArgs[0], pageNo = parseInt(scriptArgs[1]);
var doc; try { doc = Document.openDocument(file); } catch (e) { doc = new PDFDocument(file); }
var page = doc.loadPage(pageNo - 1);
var dev = {
  fillImage: function (image, ctm, alpha) {
    var wpt = Math.sqrt(ctm[0]*ctm[0] + ctm[1]*ctm[1]), hpt = Math.sqrt(ctm[2]*ctm[2] + ctm[3]*ctm[3]);
    print("image " + image.getWidth() + "x" + image.getHeight() + " shown " + wpt.toFixed(0) + "x" + hpt.toFixed(0) + " pt at (" + ctm[4].toFixed(0) + "," + ctm[5].toFixed(0) + ") => " + (image.getWidth() / (wpt / 72)).toFixed(0) + " ppi");
  },
  fillImageMask: function (image, ctm) { print("mask " + image.getWidth() + "x" + image.getHeight()); },
};
var I = (typeof Identity !== "undefined") ? Identity : Matrix.identity; page.run(dev, I);
