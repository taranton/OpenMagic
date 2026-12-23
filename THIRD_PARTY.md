# What the app contains and what it only uses

**Inside the app:** only this project's own code, recipes and small helper scripts. No libraries, no
models, no programs of others. It links against Apple's system frameworks.

**Used if you already have it, never shipped or downloaded silently.** These run as separate programs:

| Program | Used for | Licence |
|---|---|---|
| ffmpeg, ffprobe | video and sound | LGPL 2.1+; Homebrew's build is GPL |
| cwebp | WebP pictures | BSD 3-clause |
| exiftool | photo metadata | Artistic / GPL |
| Ghostscript | smaller scanned PDFs | AGPL 3 |
| LibreOffice | converting Office files | MPL 2.0 |
| pandoc | document conversion | GPL 2+ |

**Installed on demand into the app's own Python folder** (from pypi.org, when a task needs it), for
example Pillow (MIT-CMU), python-docx (MIT), openpyxl (MIT) or matplotlib (PSF-style).

If ffmpeg is ever shipped inside the app, its licence has to be followed: an LGPL build, its licence text
and an offer of its source code. Leaving it out avoids this and keeps the app at about 2 MB.
