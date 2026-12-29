#!/usr/bin/env python3
"""Generate HTML gallery from fixture run evidence and screenshots."""

import argparse
import json
import os
import pathlib
import sys


def generate_gallery(evidence_path: pathlib.Path, screenshots_dir: pathlib.Path, output_path: pathlib.Path):
    """Generate HTML gallery from operations.jsonl and screenshots."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    
    # Read evidence
    operations = []
    if evidence_path.exists():
        with open(evidence_path) as f:
            for line in f:
                line = line.strip()
                if line:
                    try:
                        operations.append(json.loads(line))
                    except json.JSONDecodeError:
                        pass
    
    # Group by scenario
    scenarios = {}
    for op in operations:
        scenario = op.get("scenario", "unknown")
        if scenario not in scenarios:
            scenarios[scenario] = []
        scenarios[scenario].append(op)
    
    # Generate HTML
    html = """<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <title>Verdi Fixture Gallery</title>
    <style>
        body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 40px; background: #f5f5f7; }
        h1 { color: #1d1d1f; }
        .scenario { background: white; border-radius: 12px; padding: 24px; margin-bottom: 24px; box-shadow: 0 1px 3px rgba(0,0,0,0.1); }
        .scenario h2 { margin-top: 0; color: #1d1d1f; border-bottom: 1px solid #d2d2d7; padding-bottom: 12px; }
        .screenshots { display: grid; grid-template-columns: repeat(auto-fill, minmax(300px, 1fr)); gap: 16px; margin-top: 16px; }
        .screenshot { border: 1px solid #d2d2d7; border-radius: 8px; overflow: hidden; background: white; }
        .screenshot img { width: 100%; height: auto; display: block; }
        .screenshot .meta { padding: 12px; font-size: 13px; color: #86868b; }
        .screenshot .name { font-weight: 600; color: #1d1d1f; margin-bottom: 4px; }
        .operations { font-family: monospace; font-size: 12px; background: #1d1d1f; color: #f5f5f7; padding: 16px; border-radius: 8px; overflow-x: auto; }
        .op { margin: 4px 0; }
        .op .ts { color: #8e8e93; }
        .op .name { color: #30d158; }
        .op .details { color: #ff9f0a; }
        .summary { display: flex; gap: 24px; margin-bottom: 24px; }
        .stat { background: white; padding: 16px 24px; border-radius: 12px; box-shadow: 0 1px 3px rgba(0,0,0,0.1); }
        .stat .value { font-size: 32px; font-weight: 700; color: #1d1d1f; }
        .stat .label { font-size: 13px; color: #86868b; text-transform: uppercase; }
    </style>
</head>
<body>
    <h1>Verdi Fixture Gallery</h1>
"""
    
    # Summary stats
    total_ops = len(operations)
    total_screenshots = sum(1 for op in operations if op.get("op") == "screenshot")
    total_scenarios = len(scenarios)
    
    html += f"""
    <div class="summary">
        <div class="stat"><div class="value">{total_scenarios}</div><div class="label">Scenarios</div></div>
        <div class="stat"><div class="value">{total_screenshots}</div><div class="label">Screenshots</div></div>
        <div class="stat"><div class="value">{total_ops}</div><div class="label">Operations</div></div>
    </div>
"""
    
    for scenario_name, ops in scenarios.items():
        html += f'<div class="scenario"><h2>{scenario_name}</h2>'
        
        # Screenshots
        screenshots = [op for op in ops if op.get("op") == "screenshot"]
        if screenshots:
            html += '<div class="screenshots">'
            for ss in screenshots:
                name = ss.get("name", "unknown")
                idx = ss.get("index", "?")
                img_path = screenshots_dir / f"{name}.png"
                rel_path = f"screenshots/{img_path.name}"
                if img_path.exists():
                    html += f'''
                    <div class="screenshot">
                        <img src="{rel_path}" alt="{name}">
                        <div class="meta">
                            <div class="name">{name}</div>
                            <div>#{idx} · {ss.get("ts", "")}</div>
                        </div>
                    </div>
'''
            html += '</div>'
        
        # Operations log
        html += '<div class="operations">'
        for op in ops:
            ts = op.get("ts", "")
            name = op.get("op", "")
            details = {k: v for k, v in op.items() if k not in ("ts", "op", "scenario", "name", "index")}
            details_str = json.dumps(details) if details else ""
            html += f'<div class="op"><span class="ts">{ts}</span> <span class="name">{name}</span> <span class="details">{details_str}</span></div>'
        html += '</div></div>'
    
    html += """
</body>
</html>
"""
    
    output_path.write_text(html)
    print(f"Gallery generated at {output_path}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", required=True, help="Path to operations.jsonl")
    parser.add_argument("--screenshots", required=True, help="Path to screenshots directory")
    parser.add_argument("--output", required=True, help="Output HTML file path")
    args = parser.parse_args()
    
    generate_gallery(
        pathlib.Path(args.evidence),
        pathlib.Path(args.screenshots),
        pathlib.Path(args.output)
    )


if __name__ == "__main__":
    main()
