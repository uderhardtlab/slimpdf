// Spike: replace picture streams. args: in.pdf out.pdf replacements.json ([{obj, file}])
var doc = Document.openDocument(scriptArgs[0]);
var reps = JSON.parse(read(scriptArgs[2]));
for (var i = 0; i < reps.length; i++) {
  var r = reps[i], old = doc.newIndirect(r.obj, 0);
  var img = new Image(r.file), ref = doc.addImage(img);
  var keepCS = old.get("ColorSpace"), keepSMask = old.get("SMask");
  var keys = []; old.forEach(function (v, k) { keys.push(k); });
  for (var k = 0; k < keys.length; k++) old.delete(keys[k]);
  ref.forEach(function (v, k) { old.put(k, v); });
  old.put("ColorSpace", keepCS);
  if (String(keepSMask) != "null") old.put("SMask", keepSMask);
  old.writeRawStream(ref.readRawStream());
}
doc.save(scriptArgs[1], "garbage=deduplicate,compress=yes,compress-fonts=yes,compress-images=yes,objstms=yes");
print("replaced " + reps.length);
