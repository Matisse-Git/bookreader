"""Copy screenshots exported by `xcresulttool export attachments` to readable file names."""
import json
import re
import os
import shutil
import sys

src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
manifest = os.path.join(src, "manifest.json")
if not os.path.exists(manifest):
    sys.exit(0)
for test in json.load(open(manifest)):
    for att in test.get("attachments", []):
        name = att.get("suggestedHumanReadableName") or att["exportedFileName"]
        base, ext = os.path.splitext(name)
        # only the screenshots; failure attachments (debug descriptions) aren't needed here
        if ext.lower() not in (".png", ".jpg", ".jpeg", ".heic"):
            continue
        # suggested names look like "01-Library_0_<uuid>.png"; keep the part before the first "_0_"
        base = re.sub(r'[^A-Za-z0-9._ -]', "_", base.split("_0_")[0])
        out = os.path.join(dst, base + (ext or ".png"))
        shutil.copy(os.path.join(src, att["exportedFileName"]), out)
        print(out)
