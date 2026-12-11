/// The two scripts Slim hands to `mutool run` (MuPDF's JavaScript). Kept in the program itself so the app
/// needs no extra files. See docs/findings.md, S3, for why Slim does not use `mutool clean` to resize pictures.
enum PDFScripts {
    /// Lists the pictures of a PDF with the largest size each is shown at, and writes the candidates as PNG.
    /// args: in.pdf outDir thresholdPPI targetPPI write|list. Prints one JSON array.
    static let extract = #"""
    var file = scriptArgs[0], outDir = scriptArgs[1], TH = parseFloat(scriptArgs[2]), TG = parseFloat(scriptArgs[3]);
    var LIST = scriptArgs[4] == "list";
    var doc = Document.openDocument(file);
    function S(v) { return (v === null || v === undefined) ? "null" : String(v); }
    // Two picture objects with the same content, and the picture a page draws, are matched by this fingerprint.
    function fp(image) {
      var pix = image.toPixmap(32, 32), px = pix.getPixels(), s = 0;
      for (var i = 0; i < px.length; i++) s = (s * 31 + px[i]) % 2147483647;
      return image.getWidth() + "x" + image.getHeight() + ":" + pix.getNumberOfComponents() + ":" + s;
    }
    function kind(o) {
      var c = o.get("ColorSpace");
      if (S(c) == "null") return "none";
      if (c.isName()) return c.asName();
      if (c.isArray() && c.length > 0) return S(c.get(0)).replace("/", "");
      return "other";
    }
    var objs = {}, n = doc.countObjects();
    for (var i = 1; i < n; i++) {
      try {
        var o = doc.newIndirect(i, 0);
        if (!o.isStream() || S(o.get("Subtype")) != "/Image") continue;
        var key = fp(doc.loadImage(o));
        (objs[key] = objs[key] || []).push(i);
      } catch (e) {}
    }
    var uses = {};
    for (var p = 0; p < doc.countPages(); p++) {
      try {
        doc.loadPage(p).run({ fillImage: function (image, ctm, alpha) {
          var key = fp(image); if (!objs[key]) return;
          var u = uses[key] = uses[key] || { w: 0, h: 0 };
          u.w = Math.max(u.w, Math.sqrt(ctm[0]*ctm[0] + ctm[1]*ctm[1]));
          u.h = Math.max(u.h, Math.sqrt(ctm[2]*ctm[2] + ctm[3]*ctm[3]));
        } }, Matrix.identity);
      } catch (e) {}
    }
    var allowed = ["DeviceRGB", "DeviceGray", "ICCBased", "CalRGB", "CalGray"];
    var out = [];
    for (var key in uses) {
      var ids = objs[key], u = uses[key];
      if (!(u.w > 0 && u.h > 0)) continue;
      for (var j = 0; j < ids.length; j++) {
        try {
          var o = doc.newIndirect(ids[j], 0), img = doc.loadImage(o);
          var w = img.getWidth(), h = img.getHeight();
          var filter = S(o.get("Filter")), bpcO = o.get("BitsPerComponent"), bpc = S(bpcO) == "null" ? 0 : bpcO.asNumber();
          var cs = img.getColorSpace(), nc = cs ? cs.getNumberOfComponents() : 0;
          var plain = cs && ((cs.isGray && cs.isGray()) || (cs.isRGB && cs.isRGB()));
          var sm = o.get("SMask");
          var skip = null;
          if (S(o.get("ImageMask")) == "true") skip = "mask";
          else if (bpc != 8) skip = "bpc";
          else if (!plain || (nc != 1 && nc != 3) || allowed.indexOf(kind(o)) < 0) skip = "colour";
          else if (S(o.get("Mask")) != "null" || S(o.get("Decode")) != "null") skip = "mask-or-decode";
          else if (S(sm) != "null" && S(sm.get("Matte")) != "null") skip = "matte";
          else if (filter != "/FlateDecode" && filter != "/DCTDecode" && filter != "null") skip = "filter";
          var ppi = Math.max(w / (u.w / 72), h / (u.h / 72));
          var tw = w, th = h;
          if (ppi > TH) { var k = TG / ppi; tw = Math.max(1, Math.round(w * k)); th = Math.max(1, Math.round(h * k)); }
          // Under 10 percent fewer pixels per side is not worth a resample.
          if (tw > 0.9 * w) { tw = w; th = h; }
          var rec = { obj: ids[j], w: w, h: h, tw: tw, th: th, ppi: Math.round(ppi), filter: filter, comps: nc,
                      bytes: o.readRawStream().getLength(), skip: skip };
          // A JPEG is only worth touching when it gets fewer pixels.
          if (!LIST && !skip && (filter != "/DCTDecode" || tw != w)) {
            var pix = img.toPixmap();
            if (pix.getAlpha && pix.getAlpha()) rec.skip = "alpha";
            else { rec.png = outDir + "/img-" + ids[j] + ".png"; pix.saveAsPNG(rec.png); }
          }
          out.push(rec);
        } catch (e) {}
      }
    }
    print(JSON.stringify(out));
    """#

    /// Swaps picture streams and writes the tidied file with Slim's note in its document info.
    /// args: in.pdf out.pdf replacements.json level. The JSON is [{obj, file, kind, w, h, comps}], where the file
    /// holds the bytes to store as they are: a JPEG, or the packed rows of a PNG. Prints [{obj, old, new, replaced}].
    static let apply = #"""
    var doc = Document.openDocument(scriptArgs[0]);
    var reps = JSON.parse(read(scriptArgs[2]));
    function S(v) { return (v === null || v === undefined) ? "null" : String(v); }
    var done = [];
    for (var i = 0; i < reps.length; i++) {
      var r = reps[i], result = { obj: r.obj, old: 0, "new": 0, replaced: false };
      try {
        var old = doc.newIndirect(r.obj, 0);
        var oldLength = old.readRawStream().getLength();
        result.old = oldLength; result["new"] = oldLength;
        var data = readFile(r.file), newLength = data.getLength();
        // Replace only for a real gain.
        if (newLength > 0 && newLength <= 0.9 * oldLength) {
          // Only what describes the stored bytes changes. Colour space, soft mask and every other entry stay.
          old.put("Width", r.w);
          old.put("Height", r.h);
          old.put("BitsPerComponent", 8);
          old.delete("DecodeParms");
          if (r.kind == "jpeg") {
            old.put("Filter", doc.newName("DCTDecode"));
          } else {
            var parms = doc.newDictionary();
            parms.put("Predictor", 15); parms.put("Colors", r.comps); parms.put("BitsPerComponent", 8); parms.put("Columns", r.w);
            old.put("Filter", doc.newName("FlateDecode"));
            old.put("DecodeParms", parms);
          }
          old.writeRawStream(data);
          result["new"] = newLength; result.replaced = true;
        }
      } catch (e) {}
      done.push(result);
    }
    var trailer = doc.getTrailer(), info = trailer.get("Info");
    if (S(info) == "null" || !info.isDictionary()) { info = doc.addObject(doc.newDictionary()); trailer.put("Info", info); }
    info.put("SlimLevel", doc.newString(scriptArgs[3]));
    doc.save(scriptArgs[1], "garbage=deduplicate,compress=yes,compress-fonts=yes,compress-images=yes,objstms=yes");
    print(JSON.stringify(done));
    """#
}
