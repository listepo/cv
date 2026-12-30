"""Prepare/verify a complete static CV artifact, no remote deployment."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import stat
from blake3 import blake3

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def manifest(root, commit, run_id):
    require(re.fullmatch(r"[a-f0-9]{40}", commit), "invalid commit")
    require(re.fullmatch(r"[0-9]+", run_id), "invalid preview run")
    files = []
    for path in sorted(root.rglob("*")):
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            continue
        require(stat.S_ISREG(mode), "nonregular asset")
        rel = path.relative_to(root).as_posix()
        require(not any(x.startswith(".") and x != ".well-known" for x in rel.split("/")), "hidden asset")
        data = path.read_bytes()
        require(len(data) <= 25 * 1024 * 1024, "oversized asset")
        files.append({"path": rel, "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "blake3": blake3(data).hexdigest()})
    require(len(files) <= 20000, "too many assets")
    return {"source_commit": commit, "preview_run_id": run_id, "files": files}

def validate(root):
    for path in ("index.html", "print/index.html", "404.html", "ivan-tuhai-cv.pdf", "robots.txt", "sitemap-index.xml", "sitemap-0.xml", "favicon.svg", "og.png", "_redirects", "_headers", "cv/index.html", "cv/print/index.html"):
        require((root / path).is_file(), "missing " + path)
    require((root / "ivan-tuhai-cv.pdf").read_bytes().startswith(b"%PDF-"), "invalid PDF")
    html = (root / "index.html").read_text()
    require(re.search(r'<link[^>]+rel=["\']canonical["\'][^>]+href=["\']https://listepo.dev/["\']', html), "wrong canonical")
    require("ivan-tuhai-cv.pdf" in html and 'id="contact"' in html, "missing PDF link or contact")
    require(not re.search(r"<form\b", html, re.I), "unexpected form in personal site")
    for source, alias in [("index.html", "cv/index.html"), ("print/index.html", "cv/print/index.html")]:
        require((root / source).read_bytes() == (root / alias).read_bytes(), "alias differs")
    require((root / "_redirects").read_text() == "/cv /cv/ 301\n/cv/print /print/ 301\n/print /print/ 301\n", "legacy redirect differs")
    require((root / "_headers").read_text() == "/_astro/*\n  Cache-Control: public, max-age=31536000, immutable\n", "asset cache header differs")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["prepare", "verify"])
    parser.add_argument("root", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("commit")
    parser.add_argument("preview_run_id")
    args = parser.parse_args()
    root = args.root
    if args.mode == "prepare":
        for source, alias in [("index.html", "cv/index.html"), ("print/index.html", "cv/print/index.html")]:
            target = root / alias
            require(not target.exists(), "alias unexpectedly already exists")
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / source, target)
        (root / "_redirects").write_text("/cv /cv/ 301\n/cv/print /print/ 301\n/print /print/ 301\n")
        (root / "_headers").write_text("/_astro/*\n  Cache-Control: public, max-age=31536000, immutable\n")
        validate(root)
        args.manifest.write_text(json.dumps(manifest(root, args.commit, args.preview_run_id), indent=2) + "\n")
    else:
        validate(root)
        require(json.loads(args.manifest.read_text()) == manifest(root, args.commit, args.preview_run_id), "manifest mismatch")

if __name__ == "__main__":
    main()
