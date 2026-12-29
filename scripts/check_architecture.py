#!/usr/bin/env python3
"""Small regression checks for the refactored boundaries, not a general Swift linter."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]

def inspect_view_credentials(source: str) -> list[str]:
    if re.search(r"\bCredentialStore\s*\(", source):
        return ["Views must use the injected credential store, never construct a Keychain store"]
    return []


def inspect_test_isolation(app_source: str, project: str) -> list[str]:
    issues = []
    project = project.partition("\ntargets:\n")[2] or project
    for marker in ("XCTestConfigurationFilePath", "isRunningTests", "XCTestCase", "XCTestBundlePath"):
        if marker in app_source:
            issues.append(f"Production startup must not detect tests: {marker}")
    for target in ("VerdiTests", "VerdiIntegrationTests"):
        section = re.search(rf"^  {target}:\n(.*?)(?=^  \w+:|\Z)", project, re.M | re.S)
        if not section or 'target: VerdiCore' not in section[1]:
            issues.append(f"{target} must link the shared framework directly")
        elif 'TEST_HOST: ""' not in section[1] or 'BUNDLE_LOADER: ""' not in section[1]:
            issues.append(f"{target} must have no production app host")
    ui = re.search(r"^  VerdiUITests:\n(.*?)(?=^  \w+:|\Z)", project, re.M | re.S)
    if ui and ('target: VerdiFixtureApp' not in ui[1]
               or 'TEST_TARGET_NAME: VerdiFixtureApp' not in ui[1]):
        issues.append("UI smoke tests must launch the isolated fixture app, not production Keychain services")
    return issues


def inspect_sources(github: str, headless: str, provider: str, sheets: str) -> list[str]:
    issues = []
    # ExecutableFinder retains a synchronous compatibility API for background callers.
    github_service = github.split("enum ExecutableFinder", 1)[0]
    if "waitUntilExit()" in github_service or "readDataToEndOfFile()" in github_service:
        issues.append("GitHubService must capture processes through AsyncProcessRunner")
    if "waitUntilExit()" in headless:
        issues.append("Review coordination must not block on subprocess waits")
    if "Task { @MainActor in store.applyProgress" in headless:
        issues.append("Progress events must use the ordered delivery consumer")
    for name in ("struct ClaudeCodeProvider", "struct CodexProvider", "struct CustomReviewProvider"):
        if name in provider:
            issues.append(f"Move {name} to its adapter file")
    if sheets.count("AppSheetHeader(") < 4:
        issues.append("Review sheets must retain shared non-scrolling headers")
    if "ClaudeCodeProvider(" in sheets or "CodexProvider(" in sheets:
        issues.append("Shared review UI must not instantiate provider adapters")
    return issues


def main() -> int:
    source = ROOT / "Verdi/Verdi"
    issues = inspect_sources(
        (source / "Services/GitHubService.swift").read_text(),
        (source / "Services/HeadlessPRReview.swift").read_text(),
        (source / "Services/PRReviewProvider.swift").read_text(),
        (source / "Views/ReviewProgressSheet.swift").read_text(),
    )
    production_sources = [path for path in source.rglob("*.swift")
                          if not path.name.startswith(("Fake", "Fixture"))
                          and path.name != "VerdiFixtureApp.swift"]
    for path in (source / "Views").rglob("*.swift"):
        issues += inspect_view_credentials(path.read_text())
    issues += inspect_test_isolation(
        "\n".join(path.read_text() for path in production_sources),
        (ROOT / "Verdi/project.yml").read_text(),
    )
    for issue in issues:
        print(issue, file=sys.stderr)
    if not issues:
        print("Architecture boundary checks passed.")
    return bool(issues)


if __name__ == "__main__":
    raise SystemExit(main())
