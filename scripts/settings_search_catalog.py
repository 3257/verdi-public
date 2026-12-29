#!/usr/bin/env python3
"""Index actual Settings copy before a pane opens. Dynamic values register at runtime.

Source boundaries map shared views to their real section, without mounting hidden panes or
running their onAppear tasks. The generated Swift is checked by verify_all.py.
"""
import argparse
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
SETTINGS = ROOT / "Verdi/Verdi/Views/Settings"
OUTPUT = SETTINGS / "SettingsSearchCorpus.swift"

# A marker changes the destination for subsequent copy in the file. Shared controls may
# appear at more than one destination. Missing markers fail generation rather than drifting.
SOURCES = {
    "CredentialsSettingsTab.swift": [("", "general.integrations")],
    "BitriseSettingsSection.swift": [("", "general.integrations")],
    "GeneralSettingsPane.swift": [
        ("", "general.integrations"),
        ('.settingsSearchSection("general.integrations")', "general.ai"),
        ('.settingsSearchSection("general.ai")', "general.privacy"),
        ('.settingsSearchSection("general.privacy")', "general.filters"),
        ('.settingsSearchSection("general.filters")', "general.appearance"),
        ('.settingsSearchSection("general.appearance")', "general.display"),
        ('.settingsSearchSection("general.display")', "general.setup"),
        ("private struct PalettePreview", "general.appearance"),
        ("private struct GitHubAuthModeRow", "general.integrations"),
    ],
    "LayoutSettingsPane.swift": [
        ("", "layout.window"),
        ('.settingsSearchSection("layout.window")', "layout.review"),
        ('.settingsSearchSection("layout.review")', "layout.review-header"),
        ('.settingsSearchSection("layout.review-header")', "layout.findings"),
        ('.settingsSearchSection("layout.findings")', "layout.finding-actions"),
        ('.settingsSearchSection("layout.finding-actions")', "layout.diff"),
        ('.settingsSearchSection("layout.diff")', "layout.quick-actions"),
        ('.settingsSearchSection("layout.quick-actions")', "layout.quick-actions"),
    ],
    "RepositoriesSettingsTab.swift": [("", "repositories.list")],
    "RepositoryIdentityPickers.swift": [("", "repositories.list")],
    "RepositoryDiscoverySheet.swift": [("", "repositories.list")],
    "ReviewSettingsPane.swift": [
        ("", "review.provider"),
        ("private var reviewSettings", "review.configuration"),
        ('.settingsSearchSection("review.severity")', "review.readiness"),
        ('.settingsSearchSection("review.readiness")', "review.posting"),
        ('.settingsSearchSection("review.posting")', "review.batch"),
        ("private var revalidationSettings", "review.revalidation"),
        ("private struct ClaudeConfigPicker", "review.provider"),
    ],
    "ReviewPresetSettingsSection.swift": [("", "review.configuration")],
    "ReviewCustomModelsSection.swift": [("", "review.configuration")],
    "SeveritySchemePicker.swift": [("", "review.severity repositories.list")],
    "ReviewWorktreeSettingsSection.swift": [("", "review.worktrees")],
    "SettingsValueControls.swift": [("", "review.configuration review.revalidation repositories.list")],
    "MultiAgentSettingsSection.swift": [
        ("", "watch.schedule"),
        ("struct MultiAgentSettingsSection", "review.configuration"),
        ("struct ReviewAgentContextSection", "review.context"),
        ("struct PRWatchSettingsSection", "watch.schedule"),
    ],
    "WatchSettingsPane.swift": [
        ("", "watch.schedule"),
        ('.settingsSearchSection("watch.schedule")', "watch.notifications"),
        ('.settingsSearchSection("watch.notifications")', "watch.reminders"),
    ],
    "NotesSettingsPane.swift": [
        ("", "notes.sync"),
        ("private struct NotesListSection", "notes.list"),
    ],
    "ExportEncryptionSettingsSection.swift": [("", "notes.encryption")],
    "HealthCheckSection.swift": [("", "health.checks")],
    "InsightsSettingsTab.swift": [
        ("", "insights.top"),
        ("private struct ReviewMemorySection", "insights.memory"),
    ],
    "AuthorOutcomesSection.swift": [("", "insights.top")],
    "DebugSettingsTab.swift": [
        ("", "debug.recording"),
        ("private var exportSection", "debug.export"),
        ("private var statisticsSection", "debug.statistics"),
        ("private var crashReportingSection", "debug.crashes"),
        ("struct RecentCommandsSection", "debug.commands"),
    ],
    "../AboutView.swift": [("", "about.features")],
}
CALL = re.compile(r'\b(?:SettingsSearchableText|SettingsLabel|SettingsButton|SettingsToggle|'
                  r'SettingsPicker|SettingsSection|SettingsLabeledContent|SettingsTextField|SettingsSecureField|'
                  r'SettingsUnavailableView|SettingsRelativeText|TextField|SecureField|AppMessageBanner|'
                  r'ProgressView|ModelPickerRow|SettingsEffortControl|SettingsIntegerSlider)\(\s*(?:(?:title|message|prefix):\s*)?')


def string_at(source, start):
    """Read a Swift string, retaining copy around interpolated expressions."""
    assert source[start] == '"'
    result, i = [], start + 1
    while i < len(source):
        char = source[i]
        if char == '"':
            return "".join(result), i + 1
        if source.startswith('\\(', i):
            depth, i = 1, i + 2
            while depth and i < len(source):
                if source[i] == '"':
                    _, i = string_at(source, i)
                    continue
                depth += (source[i] == '(') - (source[i] == ')')
                i += 1
            result.append(" ")
            continue
        if char == '\\':
            i += 1
            result.append({"n": "\n", "t": "\t", "r": "\r"}.get(source[i], source[i]))
        else:
            result.append(char)
        i += 1
    raise ValueError("Unterminated Swift string")


def joined_string_at(source, start):
    """Read a Swift string and the literals appended to it with +, as one piece of copy."""
    text, end = string_at(source, start)
    while (joined := re.match(r'\s*\+\s*"', source[end:])):
        more, end = string_at(source, end + joined.end() - 1)
        text += more
    return text, end


def catalog():
    unowned = {p.name for p in SETTINGS.glob("*.swift")} - set(SOURCES) - {OUTPUT.name}
    if unowned:
        raise ValueError(f"Add Settings source destinations for: {sorted(unowned)}")
    copy = {}
    for name, mappings in SOURCES.items():
        source = (SETTINGS / name).read_text()
        if re.search(r'\bText\(', source):
            raise ValueError(f"Unsearchable Text in {name}; use SettingsSearchableText")
        boundaries = []
        for marker, anchors in mappings:
            if marker and marker not in source:
                raise ValueError(f"Missing destination marker {name}: {marker}")
            boundaries.append((source.index(marker) if marker else 0, anchors.split()))
        boundaries.sort()
        for call in CALL.finditer(source):
            if call.end() >= len(source) or source[call.end()] != '"':
                continue
            text, _ = joined_string_at(source, call.end())
            if not text.strip():
                continue
            anchors = next(anchors for offset, anchors in reversed(boundaries) if offset <= call.start())
            for anchor in anchors:
                copy.setdefault(anchor, set()).add(text)
    for line in (ROOT / "FEATURES.md").read_text().splitlines():
        if line.startswith("- **"):
            copy.setdefault("about.features", set()).add(line.removeprefix("- ").replace("**", ""))
    return copy


def render():
    lines = ["// Generated by scripts/settings_search_catalog.py. Do not edit by hand.\n",
             "// Static UI copy is searchable before views load; dynamic content joins at runtime.\n",
             "enum SettingsSearchCorpus {\n", "    static let byAnchor: [String: Set<String>] = [\n"]
    for anchor, strings in sorted(catalog().items()):
        lines.append(f'        "{anchor}": [\n')
        for text in sorted(strings):
            lines.append("            " + json.dumps(text, ensure_ascii=False) + ",\n")
        lines.append("        ],\n")
    lines.extend(["    ]\n", "}\n"])
    return "".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    expected = render()
    if args.check:
        if not OUTPUT.exists() or OUTPUT.read_text() != expected:
            raise SystemExit("Settings search copy changed; run python3 scripts/settings_search_catalog.py")
    else:
        OUTPUT.write_text(expected)
    print(f"Settings search copy: {sum(len(v) for v in catalog().values())} strings across {len(catalog())} sections")


if __name__ == "__main__":
    main()
