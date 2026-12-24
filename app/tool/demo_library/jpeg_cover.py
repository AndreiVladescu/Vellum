"""Copies an EPUB with its SVG cover drawn as a JPEG, which the app can show.

    jpeg_cover.py <in.epub> <out.epub>
"""
import io
import sys
import zipfile

import cairosvg
from PIL import Image

SVG_ITEM = b'<item href="images/cover.svg" id="cover.svg" media-type="image/svg+xml"'
JPEG_ITEM = b'<item href="images/cover.jpg" id="cover.jpg" media-type="image/jpeg"'

with zipfile.ZipFile(sys.argv[1]) as source, zipfile.ZipFile(sys.argv[2], "w") as target:
    for entry in source.infolist():
        data = source.read(entry)
        name = entry.filename
        if name.endswith("images/cover.svg"):
            png = cairosvg.svg2png(bytestring=data, output_width=1400, output_height=2100)
            jpeg = io.BytesIO()
            Image.open(io.BytesIO(png)).convert("RGB").save(jpeg, "JPEG", quality=88)
            name, data = name[:-3] + "jpg", jpeg.getvalue()
        elif name.endswith("content.opf"):
            if SVG_ITEM not in data:
                sys.exit("no SVG cover in " + name)
            data = data.replace(SVG_ITEM, JPEG_ITEM)
        # An EPUB's first entry has to be stored, not compressed.
        method = zipfile.ZIP_STORED if name == "mimetype" else zipfile.ZIP_DEFLATED
        target.writestr(name, data, method)
