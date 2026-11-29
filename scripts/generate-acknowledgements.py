#!/usr/bin/env python3
"""Generate the acknowledgements from what the app actually ships.

Inputs:
  - scripts/acknowledgements/config.json: output paths, the bridge crate, and
    every component that does not come from Cargo, with its license files.
  - `cargo metadata` on the bridge crate, for each target platform the bridge is
    built for. Only crates whose code is linked are listed: normal dependencies,
    not dev or build dependencies, and not proc macros (they run on the build
    machine and are not linked).
  - Each crate's license files, read from its registry source.

Outputs, from one model so they cannot drift:
  - the JSON resource the app reads at runtime (identical license texts stored once)
  - THIRD_PARTY_NOTICES.md

Usage:
  scripts/generate-acknowledgements.py           write both outputs
  scripts/generate-acknowledgements.py --check   exit 1 if either output is stale

The same script is used by obadh-ios and obadh-macos; only config.json differs.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "scripts" / "acknowledgements" / "config.json"
SCHEMA = 1
LICENSE_FILE = re.compile(r"^(LICEN[CS]E|COPYING|UNLICENSE|NOTICE)", re.IGNORECASE)


class AcknowledgementError(Exception):
    pass


def normalize_text(raw: bytes) -> str:
    text = raw.decode("utf-8").lstrip("﻿").replace("\r\n", "\n").replace("\r", "\n")
    return "\n".join(line.rstrip() for line in text.split("\n")).strip("\n") + "\n"


def cargo_metadata(manifest: Path, platform: str) -> dict:
    command = [
        "cargo", "metadata", "--format-version", "1", "--locked",
        "--manifest-path", str(manifest), "--filter-platform", platform,
    ]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise AcknowledgementError(f"cargo metadata failed for {platform}:\n{result.stderr}")
    return json.loads(result.stdout)


def linked_crates(manifest: Path, platforms: list[str]) -> dict[str, dict]:
    """Packages linked into the bridge on any of the platforms, keyed by package id."""
    linked: dict[str, dict] = {}
    for platform in platforms:
        metadata = cargo_metadata(manifest, platform)
        packages = {package["id"]: package for package in metadata["packages"]}
        nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
        root = metadata["resolve"]["root"]
        stack, seen = [root], {root}
        while stack:
            node = nodes[stack.pop()]
            for dependency in node["deps"]:
                if not any(kind["kind"] is None for kind in dependency["dep_kinds"]):
                    continue
                package = packages[dependency["pkg"]]
                if any("proc-macro" in target["kind"] for target in package["targets"]):
                    continue
                if dependency["pkg"] not in seen:
                    seen.add(dependency["pkg"])
                    stack.append(dependency["pkg"])
        seen.discard(root)
        for package_id in seen:
            linked[package_id] = packages[package_id]
    return linked


def crate_license_files(package: dict) -> list[Path]:
    directory = Path(package["manifest_path"]).parent
    if package.get("license_file"):
        return [directory / package["license_file"]]
    return sorted(path for path in directory.iterdir() if path.is_file() and LICENSE_FILE.match(path.name))


def resolve_path(reference: str, crates_by_name: dict[str, dict]) -> Path:
    """A repository-relative path, or `crate:<name>/<path>` inside a linked crate's source."""
    if reference.startswith("crate:"):
        name, _, inner = reference[len("crate:"):].partition("/")
        if name not in crates_by_name:
            raise AcknowledgementError(f"{reference}: {name} is not a linked crate")
        return Path(crates_by_name[name]["manifest_path"]).parent / inner
    return ROOT / reference


def check_version(component: dict, crates_by_name: dict[str, dict]) -> None:
    rule = component.get("versionFrom")
    if not rule:
        return
    path = resolve_path(rule["path"], crates_by_name)
    match = re.search(rule["pattern"], path.read_text(encoding="utf-8"))
    if not match:
        raise AcknowledgementError(f"{component['name']}: version pattern not found in {rule['path']}")
    if match.group(1) != component["version"]:
        raise AcknowledgementError(
            f"{component['name']}: config says {component['version']}, "
            f"{rule['path']} says {match.group(1)}. Review its license and update config.json."
        )


def model_entries(catalog_path: Path, note: str) -> list[dict]:
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    entries = []
    for model in catalog["models"]:
        # A Hugging Face revision links to the repository; a GitHub Release
        # download base links to the release page.
        url = model["baseURL"].split("/resolve/")[0].rstrip("/").replace("/releases/download/", "/releases/tag/")
        entries.append({
            "name": model["attribution"],
            "version": "",
            "license": model["license"],
            "url": url,
            "note": note.format(displayName=model["displayName"]),
            "files": [],
        })
    return entries


def build_model(config: dict) -> dict:
    bridge = config["bridge"]
    crates = linked_crates(ROOT / bridge["manifest"], bridge["platforms"])
    crates_by_name = {package["name"]: package for package in crates.values()}

    entries: dict[str, list[dict]] = {section["id"]: [] for section in config["sections"]}

    for package in crates.values():
        if not package.get("license"):
            raise AcknowledgementError(f"{package['name']} {package['version']} declares no license")
        files = crate_license_files(package)
        if not files:
            raise AcknowledgementError(f"{package['name']} {package['version']} ships no license file")
        entries[bridge["section"]].append({
            "name": package["name"],
            "version": package["version"],
            "license": package["license"],
            "url": package.get("repository") or f"https://crates.io/crates/{package['name']}",
            "note": bridge.get("notes", {}).get(package["name"], bridge["note"]),
            "files": files,
        })

    for component in config["components"]:
        check_version(component, crates_by_name)
        files = [resolve_path(reference, crates_by_name) for reference in component["licenseFiles"]]
        for path in files:
            if not path.is_file():
                raise AcknowledgementError(f"{component['name']}: missing license file {path}")
        entries[component["section"]].append({
            "name": component["name"],
            "version": component.get("version", ""),
            "license": component["license"],
            "url": component["url"],
            "note": component["note"],
            "files": files,
        })

    catalog = config.get("voiceModelCatalog")
    if catalog:
        entries[catalog["section"]].extend(model_entries(ROOT / catalog["path"], catalog["note"]))

    # Identical texts are stored once. Whitespace differences (rewrapped lines,
    # indentation) do not make a text different; the first copy seen is kept.
    texts: list[str] = []
    text_index: dict[str, int] = {}
    sections = []
    for section in config["sections"]:
        components = []
        for entry in sorted(entries[section["id"]], key=lambda item: (item["name"].lower(), item["version"])):
            indices = []
            for path in entry["files"]:
                text = normalize_text(path.read_bytes())
                key = " ".join(text.split())
                if key not in text_index:
                    text_index[key] = len(texts)
                    texts.append(text)
                if text_index[key] not in indices:
                    indices.append(text_index[key])
            shipped = section.get("shipped", True)
            if shipped and not indices:
                raise AcknowledgementError(f"{entry['name']} ships with the app but has no license text")
            components.append({
                "name": entry["name"],
                "version": entry["version"],
                "license": entry["license"],
                "url": entry["url"],
                "note": entry["note"],
                "texts": indices,
            })
        if components:
            sections.append({
                "title": section["title"],
                "footer": section.get("footer", ""),
                "shipped": section.get("shipped", True),
                "components": components,
            })

    inputs = {}
    for reference in config["fingerprint"]:
        inputs[reference] = hashlib.sha256((ROOT / reference).read_bytes()).hexdigest()

    return {"schema": SCHEMA, "inputs": inputs, "sections": sections, "texts": texts}


def render_json(model: dict) -> str:
    return json.dumps(model, ensure_ascii=False, indent=1) + "\n"


def fence_for(text: str) -> str:
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    return "`" * max(3, longest + 1)


def cell(value: str) -> str:
    return value.replace("|", "\\|")


def render_markdown(model: dict, config: dict) -> str:
    lines = ["# Third-party notices", "", config["notices"]["intro"], ""]
    users: dict[int, list[str]] = {}
    for section in model["sections"]:
        lines += [f"## {section['title']}", ""]
        if section["footer"]:
            lines += [section["footer"], ""]
        lines += ["| Component | Version | License | Used for |", "|---|---|---|---|"]
        for component in section["components"]:
            lines.append(
                f"| [{cell(component['name'])}]({component['url']}) | {cell(component['version'])} "
                f"| {cell(component['license'])} | {cell(component['note'])} |"
            )
            label = component["name"] + (f" {component['version']}" if component["version"] else "")
            for index in component["texts"]:
                users.setdefault(index, []).append(label)
        lines.append("")
    lines += ["## License texts", "", "Each text appears once, followed by the components it covers.", ""]
    for index, text in enumerate(model["texts"]):
        fence = fence_for(text)
        lines += [f"### Text {index + 1}", "", "Covers: " + ", ".join(users.get(index, [])) + ".", "",
                  fence + "text", text.rstrip("\n"), fence, ""]
    return "\n".join(lines).rstrip("\n") + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="fail if the outputs are stale instead of writing them")
    args = parser.parse_args()

    config = json.loads(CONFIG.read_text(encoding="utf-8"))
    try:
        model = build_model(config)
    except AcknowledgementError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    outputs = {
        ROOT / config["resource"]: render_json(model),
        ROOT / config["notices"]["path"]: render_markdown(model, config),
    }
    stale = [path for path, content in outputs.items()
             if not path.is_file() or path.read_text(encoding="utf-8") != content]
    if args.check:
        if stale:
            for path in stale:
                print(f"stale: {path.relative_to(ROOT)}", file=sys.stderr)
            print("The shipped dependencies changed. Run scripts/generate-acknowledgements.py and commit the result.",
                  file=sys.stderr)
            return 1
        print("Acknowledgements are up to date.")
        return 0
    for path, content in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"wrote {path.relative_to(ROOT)}")
    component_count = sum(len(section["components"]) for section in model["sections"])
    print(f"{component_count} components, {len(model['texts'])} distinct license texts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
