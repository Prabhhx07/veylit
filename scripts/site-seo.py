#!/usr/bin/env python3
"""Rebuild site/sitemap.xml and stamp the current app version into the site.

Run it after changing anything in site/ or cutting a release:
    python3 scripts/site-seo.py

- site/release.js holds the version and download size. This script copies them
  into the pages, the JSON-LD and the llms files, and stops if the version there
  doesn't match assets/Info.plist.
- Every *.html page in site/ is picked up (index.html is "/"), every folder with
  an index.html, plus llms.txt, llms-full.txt and llm-content/*.md, so a new
  page needs no edit here.
- The FAQ in the JSON-LD is written from the questions on the page itself.
- A page with <meta name="robots" content="noindex"> is left out.
- lastmod comes from the file's last git commit, else its modified time.
- Images and videos hosted on the site (media/...) are listed for each page.
"""
import datetime
import html
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.dom.minidom

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITE = os.path.join(ROOT, "site")
BASE = "https://www.tryveylit.com"

# (priority, changefreq) by kind of URL. Different values on purpose:
# a sitemap where everything is 1.0 tells crawlers nothing.
RULES = {
    "home": ("1.0", "daily"),
    "page": ("0.6", "monthly"),
    "llms": ("0.4", "monthly"),
    "llm-content": ("0.3", "monthly"),
}


def lastmod(path):
    rel = os.path.relpath(path, ROOT)
    try:
        out = subprocess.run(["git", "log", "-1", "--format=%cs", "--", rel],
                             cwd=ROOT, capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        out = ""
    # A file with uncommitted changes is newer than its last commit.
    try:
        dirty = subprocess.run(["git", "status", "--porcelain", "--", rel],
                               cwd=ROOT, capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        dirty = ""
    if out and not dirty:
        return out
    return datetime.date.fromtimestamp(os.path.getmtime(path)).isoformat()


def video_seconds(path):
    try:
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                              "-of", "csv=p=0", path], capture_output=True, text=True, timeout=10).stdout
        return int(round(float(out.strip())))
    except Exception:
        return None


def media_for(page_html):
    """Images and videos on the page that live on this site."""
    images, videos = [], []
    og = re.search(r'<meta property="og:image" content="([^"]+)"', page_html)
    og_alt = re.search(r'<meta property="og:image:alt" content="([^"]+)"', page_html)
    title = re.search(r"<title>([^<]+)</title>", page_html)
    if og and og.group(1).startswith(BASE):
        images.append((og.group(1), html.unescape(title.group(1)) if title else "",
                       html.unescape(og_alt.group(1)) if og_alt else ""))
    for tag in re.findall(r"<video[^>]*>", page_html):
        src = re.search(r'src="([^"]+)"', tag)
        poster = re.search(r'poster="([^"]+)"', tag)
        label = re.search(r'aria-label="([^"]+)"', tag)
        if not (src and poster) or src.group(1).startswith("http"):
            continue
        videos.append({
            "content": f"{BASE}/{src.group(1).lstrip('/')}",
            "thumb": f"{BASE}/{poster.group(1).lstrip('/')}",
            "desc": html.unescape(label.group(1)) if label else "",
            "seconds": video_seconds(os.path.join(SITE, src.group(1))),
        })
    return images, videos


def entries():
    out = []
    for name in sorted(os.listdir(SITE)):
        path = os.path.join(SITE, name)
        if name.endswith(".html"):
            text = open(path, encoding="utf-8").read()
            if re.search(r'<meta name="robots" content="[^"]*noindex', text):
                continue
            if name in ("404.html", "500.html"):
                continue
            kind = "home" if name == "index.html" else "page"
            loc = f"{BASE}/" if kind == "home" else f"{BASE}/{name}"
            images, videos = media_for(text)
            out.append((loc, path, kind, images, videos))
        elif os.path.isfile(os.path.join(path, "index.html")):
            path = os.path.join(path, "index.html")
            images, videos = media_for(open(path, encoding="utf-8").read())
            out.append((f"{BASE}/{name}", path, "page", images, videos))
        elif name in ("llms.txt", "llms-full.txt"):
            out.append((f"{BASE}/{name}", path, "llms", [], []))
    folder = os.path.join(SITE, "llm-content")
    if os.path.isdir(folder):
        for name in sorted(os.listdir(folder)):
            if name.endswith(".md"):
                out.append((f"{BASE}/llm-content/{name}", os.path.join(folder, name), "llm-content", [], []))
    return out


def build_sitemap():
    x = ['<?xml version="1.0" encoding="UTF-8"?>',
         '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"',
         '        xmlns:image="http://www.google.com/schemas/sitemap-image/1.1"',
         '        xmlns:video="http://www.google.com/schemas/sitemap-video/1.1">']
    esc = lambda s: html.escape(s, quote=True)
    rows = entries()
    for loc, path, kind, images, videos in rows:
        pri, freq = RULES[kind]
        x.append("  <url>")
        x.append(f"    <loc>{esc(loc)}</loc>")
        x.append(f"    <lastmod>{lastmod(path)}</lastmod>")
        x.append(f"    <changefreq>{freq}</changefreq>")
        x.append(f"    <priority>{pri}</priority>")
        for src, title, caption in images:
            x.append("    <image:image>")
            x.append(f"      <image:loc>{esc(src)}</image:loc>")
            if title:
                x.append(f"      <image:title>{esc(title)}</image:title>")
            if caption:
                x.append(f"      <image:caption>{esc(caption)}</image:caption>")
            x.append("    </image:image>")
        for v in videos:
            x.append("    <video:video>")
            x.append(f"      <video:thumbnail_loc>{esc(v['thumb'])}</video:thumbnail_loc>")
            x.append(f"      <video:title>{esc(v['desc'] or 'Veylit demo')}</video:title>")
            x.append(f"      <video:description>{esc(v['desc'] or 'Veylit demo')}</video:description>")
            x.append(f"      <video:content_loc>{esc(v['content'])}</video:content_loc>")
            if v["seconds"]:
                x.append(f"      <video:duration>{v['seconds']}</video:duration>")
            x.append("    </video:video>")
        x.append("  </url>")
    x.append("</urlset>")
    text = "\n".join(x) + "\n"
    xml.dom.minidom.parseString(text.encode())  # fails loudly if the XML is broken
    open(os.path.join(SITE, "sitemap.xml"), "w", encoding="utf-8").write(text)
    return rows


def release():
    """Version and size from site/release.js, the one place they are written."""
    text = open(os.path.join(SITE, "release.js"), encoding="utf-8").read()
    get = lambda key: re.search(rf'^  {key}: "([^"]+)"', text, re.M).group(1)
    version, size = get("version"), get("size")
    with open(os.path.join(ROOT, "assets", "Info.plist"), "rb") as f:
        app = plistlib.load(f)["CFBundleShortVersionString"]
    if re.sub(r"\.0$", "", app) != version:
        sys.exit(f"The app is {app} (assets/Info.plist) but site/release.js says {version}. Make them match first.")
    return app, version, size


def faq_schema(page):
    """The FAQ search engines read, taken from the FAQ on the page so the two can't drift."""
    plain = lambda s: html.unescape(re.sub(r"<[^>]+>", "", s)).strip()
    return [{"@type": "Question", "name": plain(q), "acceptedAnswer": {"@type": "Answer", "text": plain(a)}}
            for q, a in re.findall(r"<summary>(.*?)</summary>\s*<p>(.*?)</p>", page, re.S)]


def stamp():
    app, version, size = release()
    changed = []

    def write(name, new, old):
        if new != old:
            open(os.path.join(SITE, name), "w", encoding="utf-8").write(new)
            changed.append(name)

    for name in ("index.html", "send-files-mac-to-windows/index.html"):
        old = new = open(os.path.join(SITE, name), encoding="utf-8").read()
        new = re.sub(r'(data-v="version">)[^<]*', rf"\g<1>{version}", new)
        new = re.sub(r'(data-v="size">)[^<]*', rf"\g<1>{size}", new)

        def schema(m):
            blocks = json.loads(m.group(2))
            for b in blocks:
                if b["@type"] == "SoftwareApplication":
                    b["softwareVersion"], b["fileSize"] = app, size.replace(" ", "")
                if b["@type"] == "FAQPage":
                    b["mainEntity"] = faq_schema(new)
            return m.group(1) + json.dumps(blocks, ensure_ascii=False, indent=1) + m.group(3)

        new = re.sub(r'(<script type="application/ld\+json">\n)(.*?)(\n</script>)', schema, new, flags=re.S)
        write(name, new, old)
    for name, pattern, repl in [
        ("llms.txt", r"Current version: [0-9.]+\.", f"Current version: {app}."),
        ("llms-full.txt", r"About [0-9.]+ MB\.", f"About {size}."),
    ]:
        old = open(os.path.join(SITE, name), encoding="utf-8").read()
        write(name, re.sub(pattern, repl, old), old)
    return app, changed


if __name__ == "__main__":
    version, changed = stamp()
    rows = build_sitemap()
    print(f"version {version}" + (f" (updated {', '.join(changed)})" if changed else ""))
    print(f"sitemap.xml: {len(rows)} URLs")
    sys.exit(0)
