#!/usr/bin/env python3
"""Export XCUITest screenshots from an xcresult bundle into a local HTML gallery."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import html
import json
import pathlib
import subprocess
import sys


def export(result: pathlib.Path, output: pathlib.Path) -> int:
    if not result.exists():
        raise FileNotFoundError(f"xcresult bundle does not exist: {result}")
    output.mkdir(parents=True, exist_ok=True)
    attachments = output / "attachments"
    subprocess.run(
        ["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
         "--output-path", str(attachments)],
        check=True,
    )
    manifest_path = attachments / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    summary = json.loads(subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)],
        check=True, capture_output=True, text=True,
    ).stdout)
    repo_root = pathlib.Path(__file__).resolve().parents[2]
    revision = subprocess.run(
        ["git", "rev-parse", "HEAD"], check=True, capture_output=True, text=True,
        cwd=repo_root,
    ).stdout.strip()
    source_diff = subprocess.run(
        ["git", "diff", "HEAD", "--binary"], check=True, capture_output=True,
        cwd=repo_root,
    ).stdout
    source_status = subprocess.run(
        ["git", "status", "--porcelain"], check=True, capture_output=True, text=True,
        cwd=repo_root,
    ).stdout
    groups = []
    for test in manifest:
        images = []
        for attachment in test.get("attachments", []):
            filename = attachment.get("exportedFileName", "")
            if pathlib.Path(filename).suffix.lower() not in {".png", ".jpg", ".jpeg"}:
                continue
            image_path = attachments / filename
            if not image_path.is_file():
                continue
            caption = attachment.get("suggestedHumanReadableName") or filename
            images.append({
                "file": filename,
                "caption": caption,
                "timestamp": attachment.get("timestamp"),
                "device": attachment.get("deviceName"),
                "configuration": attachment.get("configurationName"),
            })
        if images:
            groups.append((test.get("testIdentifier", "UI test"), images))

    page = [
        "<!doctype html>", '<html lang="en"><meta charset="utf-8">',
        '<meta name="viewport" content="width=device-width, initial-scale=1">',
        "<title>Verdi UI test screenshots</title>",
        "<style>body{font:16px system-ui;margin:2rem;background:#17191b;color:#eee}"
        "h1{margin-bottom:.25rem}h2{margin-top:2rem;border-bottom:1px solid #555;padding-bottom:.4rem}"
        ".grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:1rem}"
        "figure{margin:0;padding:.6rem;background:#25282b;border-radius:8px}"
        "img{width:100%;height:auto;border-radius:4px}figcaption{padding:.5rem 0;overflow-wrap:anywhere}"
        "a{color:#55aaff}</style>",
        "<body><h1>Verdi UI test screenshots</h1>",
        f"<p>{sum(len(images) for _, images in groups)} screenshots from {len(groups)} UI tests. "
        "Source screenshots and manifest are in <code>attachments/</code>.</p>",
    ]
    for test_name, images in groups:
        page.append(f"<section><h2>{html.escape(test_name)}</h2><div class=\"grid\">")
        for image in images:
            filename, caption = image["file"], image["caption"]
            safe_name = html.escape(filename, quote=True)
            page.append(
                f'<figure><a href="attachments/{safe_name}"><img loading="lazy" '
                f'src="attachments/{safe_name}" alt="{html.escape(caption, quote=True)}"></a>'
                f"<figcaption>{html.escape(caption)}</figcaption></figure>"
            )
        page.append("</div></section>")
    page.append("</body></html>")
    (output / "index.html").write_text("\n".join(page) + "\n", encoding="utf-8")
    run_manifest = {
        "schema_version": 1,
        "created_at": datetime.now(timezone.utc).isoformat(),
        "source_revision": revision,
        "source_worktree_dirty": bool(source_status.strip()),
        "source_diff_sha256": hashlib.sha256(source_diff).hexdigest(),
        "result_bundle": result.name,
        "test_summary": {
            key: summary.get(key)
            for key in ("title", "result", "totalTestCount", "passedTests", "failedTests", "skippedTests",
                        "expectedFailures", "environmentDescription", "startTime", "finishTime")
        },
        "tests": [{"test": name, "screenshots": images} for name, images in groups],
    }
    (output / "gallery-manifest.json").write_text(
        json.dumps(run_manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(f"Exported {sum(len(images) for _, images in groups)} screenshots to {output / 'index.html'}")
    return sum(len(images) for _, images in groups)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xcresult", type=pathlib.Path, help="XCUITest .xcresult bundle")
    parser.add_argument("--output-dir", required=True, type=pathlib.Path)
    args = parser.parse_args()
    try:
        count = export(args.xcresult, args.output_dir)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"gallery export failed: {error}", file=sys.stderr)
        return 1
    return 0 if count else 2


if __name__ == "__main__":
    raise SystemExit(main())
