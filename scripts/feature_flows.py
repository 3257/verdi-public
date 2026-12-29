#!/usr/bin/env python3
"""Compile the feature catalog and reviewed flow recipes into an execution plan.

No app launches, model calls, network requests or screenshots happen here. A future
UI runner consumes flows.json; planned screenshots are not execution evidence.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HEADING = re.compile(r"^(#{1,6})\s+(.+?)\s*#*\s*$")
BULLET = re.compile(r"^(\s*)[-*+]\s+\*\*(.+?)\*\*\s*(?:--|—|–|:)?\s*(.*)$")
MODES = {"smoke", "fixture", "integration", "manual"}


def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "feature"


def parse_catalog(path: Path, root: Path = ROOT) -> dict:
    """Preserve heading and indented-feature hierarchy; ignore fenced examples."""
    content = path.read_text(encoding="utf-8")
    try:
        source = path.resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        source = path.resolve().as_posix()
    tree = {"kind": "document", "title": path.stem, "source": source,
            "sha256": hashlib.sha256(content.encode()).hexdigest(), "children": []}
    headings = [(0, tree)]
    bullets = []
    fence = None
    last_feature = None
    for line_number, raw in enumerate(content.splitlines(), 1):
        stripped = raw.strip()
        marker = re.match(r"^(`{3,}|~{3,})", stripped)
        if marker:
            token = marker.group(1)
            if fence is None:
                fence = token
            elif token[0] == fence[0] and len(token) >= len(fence):
                fence = None
            continue
        if fence:
            continue
        heading = HEADING.match(raw)
        if heading:
            level, title = len(heading.group(1)), heading.group(2)
            while headings[-1][0] >= level:
                headings.pop()
            node = {"kind": "section", "title": title, "line": line_number, "children": []}
            headings[-1][1]["children"].append(node)
            headings.append((level, node))
            bullets = []
            last_feature = None
            continue
        bullet = BULLET.match(raw)
        if bullet:
            indent = len(bullet.group(1).expandtabs(4))
            while bullets and bullets[-1][0] >= indent:
                bullets.pop()
            node = {"kind": "feature", "title": bullet.group(2).strip(),
                    "description": bullet.group(3).strip(), "line": line_number, "children": []}
            parent = bullets[-1][1] if bullets else headings[-1][1]
            parent["children"].append(node)
            bullets.append((indent, node))
            last_feature = node
        elif stripped and raw[:1].isspace() and last_feature:
            last_feature["description"] += " " + stripped
        elif stripped:
            last_feature = None
    return tree


def walk_features(node: dict, source: str, parents: tuple = ()):
    """Recursive traversal supports future subheadings and nested feature bullets."""
    if node["kind"] == "feature":
        identity = source + "/" + "/".join((*parents, node["title"]))
        yield {"id": slug(node["title"]) + "-" + hashlib.sha256(identity.encode()).hexdigest()[:8],
               "name": node["title"], "description": node["description"],
               "hierarchy": list(parents), "source": source, "line": node["line"]}
    for child in node.get("children", []):
        ancestry = (*parents, node["title"]) if node["kind"] != "document" else parents
        yield from walk_features(child, source, ancestry)


def discover(inputs: list[Path]) -> list[Path]:
    files = set()
    for path in inputs:
        if path.is_dir():
            files.update(p.resolve() for p in path.rglob("FEATURES*.md") if ".git" not in p.parts)
        elif path.is_file():
            files.add(path.resolve())
        else:
            raise ValueError(f"Feature source does not exist: {path}")
    if not files:
        raise ValueError("No FEATURES*.md catalogs found")
    return sorted(files)


def compile_plan(paths: list[Path], recipe_path: Path) -> dict:
    catalogs = [parse_catalog(path) for path in paths]
    features = [f for catalog in catalogs for f in walk_features(catalog, catalog["source"])]
    if not features:
        raise ValueError("Catalog contains no named feature bullets")
    ids = [f["id"] for f in features]
    if len(ids) != len(set(ids)):
        raise ValueError("Duplicate feature within the same source and hierarchy")
    names = {}
    for feature in features:
        names.setdefault(feature["name"], []).append(feature)
    recipes = json.loads(recipe_path.read_text(encoding="utf-8"))
    if recipes.get("schema_version") != 1:
        raise ValueError("Unsupported recipe schema_version")
    reviewed_sources = recipes.get("reviewed_sources", {})
    changed_sources = [c["source"] for c in catalogs
                       if c["source"] in reviewed_sources and reviewed_sources[c["source"]] != c["sha256"]]
    flows = []
    seen = set()
    for recipe in recipes["flows"]:
        flow = dict(recipe)
        flow_id = flow["id"]
        if flow_id != slug(flow_id) or flow_id in seen:
            raise ValueError(f"Invalid or duplicate flow id: {flow_id}")
        seen.add(flow_id)
        if flow["mode"] not in MODES:
            raise ValueError(f"Invalid mode for {flow_id}")
        for field in ("title", "preconditions", "steps", "cleanup", "evidence", "features"):
            if not flow.get(field):
                raise ValueError(f"{flow_id} needs {field}")
        feature_ids = []
        for name in flow["features"]:
            matches = names.get(name, [])
            if len(matches) != 1:
                raise ValueError(f"{flow_id}: feature {name!r} is missing or ambiguous ({len(matches)} matches)")
            feature_ids.append(matches[0]["id"])
        flow["feature_ids"] = feature_ids
        flow["status"] = "planned"
        flow["steps"] = []
        for index, step in enumerate(recipe["steps"], 1):
            if not step.get("action") or not step.get("expected"):
                raise ValueError(f"{flow_id} step {index} needs action and expected")
            flow["steps"].append({**step, "id": f"{index:02d}", "status": "not_run",
                                  "screenshot": f"screenshots/{flow_id}/{index:02d}.png",
                                  "actual": None})
        flows.append(flow)
    for feature in features:
        feature["flows"] = [f["id"] for f in flows if feature["id"] in f["feature_ids"]]
        feature["planning_status"] = "mapped" if feature["flows"] else "needs_flow"
        feature["execution_status"] = "not_run"
    return {"schema_version": 1, "purpose": "Execution plan, not test results or captured examples",
            "catalogs": catalogs, "features": features, "flows": flows,
            "changed_sources": changed_sources,
            "summary": {"features": len(features), "mapped": sum(bool(f["flows"]) for f in features),
                        "needs_flow": sum(not f["flows"] for f in features), "flows": len(flows),
                        "screenshot_checkpoints": sum(len(f["steps"]) for f in flows),
                        "sources_needing_review": len(changed_sources), "executed": 0}}


def render_markdown(plan: dict) -> str:
    s = plan["summary"]
    lines = ["# Feature flow inventory", "", "Generated by `scripts/feature_flows.py`. All flows are planned; no tests have run and no screenshots have been captured.", "",
             f"{s['features']} features · {s['mapped']} mapped · {s['needs_flow']} need a flow · {s['flows']} flows · {s['screenshot_checkpoints']} screenshot checkpoints.", "",
             "## Coverage", "", "Feature | Source line | Flow IDs | Planning status", "--- | --- | --- | ---"]
    for f in plan["features"]:
        name = f["name"].replace("|", "\\|")
        lines.append(f"{name} | {f['source']}:{f['line']} | {', '.join(f['flows']) or '—'} | {f['planning_status']}")
    if plan["changed_sources"]:
        lines += ["", "Catalog changed since recipe review: " + ", ".join(plan["changed_sources"]) + ". Reconcile changed requirements before execution."]
    lines += ["", "## Flow recipes", ""]
    for flow in plan["flows"]:
        lines += [f"### {flow['id']}: {flow['title']}", "", f"Mode: **{flow['mode']}**. Status: **planned**.", "",
                  "Features: " + ", ".join(flow["features"]), "", "Preconditions: " + flow["preconditions"], ""]
        for step in flow["steps"]:
            lines += [f"{int(step['id'])}. {step['action']}", f"   Expected: {step['expected']}",
                      f"   Planned screenshot: `{step['screenshot']}`", ""]
        lines += ["Additional evidence: " + flow["evidence"], "", "Cleanup: " + flow["cleanup"], ""]
    lines += ["## Unmapped requirements", ""]
    for f in plan["features"]:
        if not f["flows"]:
            lines += [f"- **{f['name']}** ({f['source']}:{f['line']}): {f['description']}"]
    if not s["needs_flow"]:
        lines += ["Every feature has a planning recipe. This is not a claim of test coverage or complete branch coverage."]
    return "\n".join(lines) + "\n"


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sources", nargs="*", type=Path, help="Catalog files, or directories searched recursively for FEATURES*.md")
    parser.add_argument("--recipes", type=Path, default=ROOT / "docs/testing/flow-recipes.json")
    parser.add_argument("--output", type=Path, default=ROOT / "docs/testing/generated")
    parser.add_argument("--check", action="store_true", help="Validate complete mappings; do not write output")
    args = parser.parse_args(argv)
    try:
        plan = compile_plan(discover(args.sources or [ROOT / "FEATURES.md"]), args.recipes)
        if not args.check:
            args.output.mkdir(parents=True, exist_ok=True)
            (args.output / "flows.json").write_text(json.dumps(plan, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
            (args.output / "FLOWS.md").write_text(render_markdown(plan), encoding="utf-8")
        print(json.dumps(plan["summary"], sort_keys=True))
        if plan["summary"]["needs_flow"]:
            print("Unmapped features: " + ", ".join(f["name"] for f in plan["features"] if not f["flows"]), file=sys.stderr)
            return 1
        if plan["changed_sources"]:
            print("Recipe review required for changed catalogs: " + ", ".join(plan["changed_sources"]), file=sys.stderr)
            return 1
        return 0
    except (ValueError, OSError, KeyError, TypeError) as error:
        print(f"feature-flows: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
