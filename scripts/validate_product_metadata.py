#!/usr/bin/env python3
"""Validate Arras's version-independent public product contract."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parent.parent


class ValidationError(Exception):
    """A product-contract validation failure."""


def fail(message: str) -> None:
    raise ValidationError(message)


def require_mapping(value: Any, label: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        fail(f"{label} must be an object")
    return value


def require_string(value: Any, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        fail(f"{label} must be a non-empty string")
    return value


def require_boolean(value: Any, label: str) -> bool:
    if not isinstance(value, bool):
        fail(f"{label} must be a boolean")
    return value


def require_integer(value: Any, label: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        fail(f"{label} must be an integer")
    return value


def require_https_url(value: Any, label: str, *, allow_fragment: bool = False) -> str:
    url = require_string(value, label)
    parsed = urlparse(url)
    if (
        parsed.scheme != "https"
        or not parsed.netloc
        or parsed.username is not None
        or parsed.password is not None
        or (parsed.fragment and not allow_fragment)
    ):
        fail(f"{label} must be a well-formed HTTPS URL without credentials or a fragment")
    return url


def require_string_list(value: Any, label: str) -> list[str]:
    if (
        not isinstance(value, list)
        or not value
        or any(not isinstance(item, str) or not item.strip() for item in value)
    ):
        fail(f"{label} must be a non-empty array of non-empty strings")
    return value


def load_project_scalars(path: Path) -> dict[tuple[str, ...], str]:
    """Read scalar mapping values from the simple project.yml without PyYAML."""
    scalars: dict[tuple[str, ...], str] = {}
    stack: list[tuple[int, str]] = []
    key_value = re.compile(r"^(\s*)([A-Za-z0-9_.-]+):(?:\s*(.*?))?\s*$")

    for line_number, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not raw_line.strip() or raw_line.lstrip().startswith("#"):
            continue
        match = key_value.match(raw_line)
        if match is None:
            continue
        indentation, key, raw_value = match.groups()
        if "\t" in indentation:
            fail(f"project.yml:{line_number}: tabs are not supported in indentation")
        indent = len(indentation)
        while stack and stack[-1][0] >= indent:
            stack.pop()
        path_parts = tuple(item[1] for item in stack) + (key,)
        value = (raw_value or "").split(" #", 1)[0].strip()
        if value:
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            scalars[path_parts] = value
        else:
            stack.append((indent, key))
    return scalars


def project_value(scalars: dict[tuple[str, ...], str], path: tuple[str, ...]) -> str:
    try:
        return scalars[path]
    except KeyError:
        fail(f"project.yml is missing {'.'.join(path)}")


def validate_local_doc_links(root: Path, documents: list[str]) -> None:
    """Reject broken repository-relative Markdown links in required documents."""
    link_pattern = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)(?:\s+[^)]*)?\)")
    for document in documents:
        document_path = root / document
        for line_number, line in enumerate(document_path.read_text(encoding="utf-8").splitlines(), 1):
            for target in link_pattern.findall(line):
                target = target.strip("<>")
                if target.startswith(("#", "https://", "http://", "mailto:", "tel:")):
                    continue
                relative_target = target.split("#", 1)[0].split("?", 1)[0]
                if not relative_target:
                    continue
                linked_path = (document_path.parent / relative_target).resolve()
                try:
                    linked_path.relative_to(root.resolve())
                except ValueError:
                    fail(f"{document}:{line_number}: local link leaves the repository: {target}")
                if not linked_path.exists():
                    fail(f"{document}:{line_number}: local link target does not exist: {target}")


def validate_documentation(root: Path) -> None:
    documents = [
        "README.md",
        "SECURITY.md",
        "FEATURES.md",
        "ARCHITECTURE.md",
        "CHANGELOG.md",
        "docs/APP_STORE_METADATA.md",
    ]
    for document in documents:
        if not (root / document).is_file():
            fail(f"required documentation is missing: {document}")

    readme = (root / "README.md").read_text(encoding="utf-8")
    if len(readme.splitlines()) > 200:
        fail("README.md exceeds the 200-line budget")
    if re.search(
        r"(?im)^#{1,6}\s+.*\bHomebrew\b|\bbrew\s+(?:tap|trust)\b|\bbrew\s+install\s+--cask\s+arras\b",
        readme,
    ):
        fail("README.md must not advertise Homebrew distribution")

    current_docs = {
        document: (root / document).read_text(encoding="utf-8")
        for document in ("README.md", "SECURITY.md", "FEATURES.md", "docs/APP_STORE_METADATA.md")
    }
    deprecated_trust_phrases = re.compile(
        r"(?i)(?:"
        r"does not establish that a download is safe|"
        r"does not establish whether an app is safe|"
        r"matching checksum verifies bytes, not safety|"
        r"only proceed if you trust\b[^.\n]*|"
        r"if you trust (?:that(?: the official)?|the official) download|"
        r"do not bypass a warning about (?:detected )?malware or a damaged app|"
        r"material distribution limitations?"
        r")"
    )
    for document, contents in current_docs.items():
        normalized = re.sub(r"\s+", " ", contents)
        if deprecated_trust_phrases.search(normalized):
            fail(f"{document} contains deprecated trust or quarantine guidance")
    notarized = json.loads((root / "product-metadata.json").read_text())["publicRelease"]["notarized"]
    for document in ("README.md", "SECURITY.md"):
        contents = current_docs[document]
        if notarized:
            if not re.search(r"(?i)developer id", contents) or not re.search(r"(?i)notarized", contents):
                fail(f"{document} must explain Developer ID signing and notarized installation")
        else:
            if "Open Anyway" not in contents:
                fail(f"{document} must explain the macOS Open Anyway path")
            if not re.search(r"(?i)password\s+or\s+touch id", contents):
                fail(f"{document} must explain the Mac password or Touch ID confirmation")

    features = (root / "FEATURES.md").read_text(encoding="utf-8")
    if re.search(r"(?im)^#{1,6}\s+.*\b\d+\.\d+(?:\.\d+)?\b", features):
        fail("FEATURES.md headings must describe durable behavior, not a release version")
    if re.search(r"(?im)^#{1,6}\s+.*\bshipped scope\b", features):
        fail("FEATURES.md must not contain release-specific shipped-scope headings")

    validate_local_doc_links(root, documents)


def validate_app_store(app_store: dict[str, Any], scalars: dict[tuple[str, ...], str]) -> None:
    if app_store.get("status") != "live":
        fail('appStore.status must be "live"')
    if app_store.get("target") != "ArrasAppStore":
        fail('appStore.target must be "ArrasAppStore"')
    expected_store_bundle = project_value(
        scalars,
        ("targets", "ArrasAppStore", "settings", "base", "PRODUCT_BUNDLE_IDENTIFIER"),
    )
    if app_store.get("bundleIdentifier") != expected_store_bundle:
        fail(f"appStore.bundleIdentifier must match project.yml ({expected_store_bundle})")
    if app_store.get("listingName") != "Arras: Desktop Photo Widgets":
        fail('appStore.listingName must be "Arras: Desktop Photo Widgets"')
    if app_store.get("subtitle") != "Collages, slideshows & frames":
        fail('appStore.subtitle must be "Collages, slideshows & frames"')
    if require_boolean(app_store.get("sandboxed"), "appStore.sandboxed") is not True:
        fail("appStore.sandboxed must be true")
    if require_boolean(app_store.get("telemetry"), "appStore.telemetry") is not False:
        fail("appStore.telemetry must be false")
    if app_store.get("updates") != "Mac App Store":
        fail('appStore.updates must be "Mac App Store"')
    if app_store.get("appleId") != "6824271927":
        fail('appStore.appleId must be "6824271927"')
    if require_https_url(app_store.get("url"), "appStore.url") != "https://apps.apple.com/app/id6824271927":
        fail("appStore.url must be the canonical Mac App Store listing URL")

    price = require_mapping(app_store.get("price"), "appStore.price")
    if price.get("currency") != "USD":
        fail('appStore.price.currency must be "USD"')
    if price.get("amount") != "0.00":
        fail('appStore.price.amount must be "0.00" for the free App Store edition')
    if require_boolean(price.get("free"), "appStore.price.free") is not True:
        fail("appStore.price.free must be true")

    in_app_purchases = require_mapping(app_store.get("inAppPurchases"), "appStore.inAppPurchases")
    pro = require_mapping(in_app_purchases.get("pro"), "appStore.inAppPurchases.pro")
    if pro.get("name") != "Arras Pro":
        fail('appStore.inAppPurchases.pro.name must be "Arras Pro"')
    if pro.get("priceUSD") != "9.99":
        fail('appStore.inAppPurchases.pro.priceUSD must be "9.99"')
    if require_integer(pro.get("trialDays"), "appStore.inAppPurchases.pro.trialDays") != 14:
        fail("appStore.inAppPurchases.pro.trialDays must be 14")
    if pro.get("type") != "one-time":
        fail('appStore.inAppPurchases.pro.type must be "one-time"')

    custom_pages = require_mapping(app_store.get("customProductPages"), "appStore.customProductPages")
    for key in ("moveFromDirect", "reddit", "website"):
        page_url = require_https_url(custom_pages.get(key), f"appStore.customProductPages.{key}")
        if not page_url.startswith("https://apps.apple.com/app/id6824271927?ppid="):
            fail(f"appStore.customProductPages.{key} must point to an App Store custom product page for id6824271927")

    if app_store.get("directEditionStatus") != "final-release-no-further-updates":
        fail('appStore.directEditionStatus must be "final-release-no-further-updates"')


def validate(repository_root: Path = ROOT) -> None:
    metadata_path = repository_root / "product-metadata.json"
    project_path = repository_root / "project.yml"
    if not metadata_path.is_file():
        fail("product-metadata.json does not exist")
    try:
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read product-metadata.json: {error}")

    root = require_mapping(metadata, "product metadata")
    if root.get("schemaVersion") != 2:
        fail("schemaVersion must be 2")
    if root.get("name") != "Arras":
        fail('name must be "Arras"')
    if require_https_url(root.get("canonicalUrl"), "canonicalUrl") != "https://tryarras.tech/":
        fail("canonicalUrl must be https://tryarras.tech/")
    if require_https_url(root.get("repositoryUrl"), "repositoryUrl") != "https://github.com/yashashwi-s/Arras":
        fail("repositoryUrl must be the canonical Arras repository")

    publisher = require_mapping(root.get("publisher"), "publisher")
    if publisher.get("name") != "Yashashwi Singhania":
        fail('publisher.name must be "Yashashwi Singhania"')
    if require_https_url(publisher.get("url"), "publisher.url") != "https://yashashwi.me/":
        fail("publisher.url must be https://yashashwi.me/")
    require_string(root.get("category"), "category")
    require_string(root.get("shortDescription"), "shortDescription")
    require_string(root.get("repositoryDescription"), "repositoryDescription")
    require_string_list(root.get("historicalNames"), "historicalNames")
    if not re.fullmatch(r"\d+\.\d+", require_string(root.get("minimumMacOS"), "minimumMacOS")):
        fail("minimumMacOS must use major.minor form")

    documentation = require_mapping(root.get("documentation"), "documentation")
    expected_documentation = {
        "mainUrl": "https://tryarras.tech/",
        "installationUrl": "https://tryarras.tech/#install",
        "quickStartUrl": "https://tryarras.tech/faq#how-to-use",
        "faqUrl": "https://tryarras.tech/faq",
        "securityUrl": "https://tryarras.tech/security",
        "featureContractUrl": "https://github.com/yashashwi-s/Arras/blob/main/FEATURES.md",
        "architectureUrl": "https://github.com/yashashwi-s/Arras/blob/main/ARCHITECTURE.md",
        "securityPolicyUrl": "https://github.com/yashashwi-s/Arras/blob/main/SECURITY.md",
    }
    for key, expected_url in expected_documentation.items():
        if require_https_url(
            documentation.get(key), f"documentation.{key}", allow_fragment=True
        ) != expected_url:
            fail(f"documentation.{key} must be {expected_url}")

    public_release = require_mapping(root.get("publicRelease"), "publicRelease")
    architectures = require_string_list(public_release.get("architectures"), "publicRelease.architectures")
    if architectures != ["arm64", "x86_64"]:
        fail('publicRelease.architectures must be ["arm64", "x86_64"] for the shipped universal artifact')
    if require_https_url(public_release.get("sourceUrl"), "publicRelease.sourceUrl") != "https://github.com/yashashwi-s/Arras/releases/latest":
        fail("publicRelease.sourceUrl must be the GitHub latest-release URL")
    signing = public_release.get("signing")
    if signing not in ("ad-hoc", "developer-id"):
        fail('publicRelease.signing must be "ad-hoc" or "developer-id"')
    notarized = require_boolean(public_release.get("notarized"), "publicRelease.notarized")
    if notarized and signing != "developer-id":
        fail("A notarized distribution requires Developer ID signing")

    source_build = require_mapping(root.get("sourceBuild"), "sourceBuild")
    if require_https_url(source_build.get("sourceUrl"), "sourceBuild.sourceUrl") != "https://github.com/yashashwi-s/Arras":
        fail("sourceBuild.sourceUrl must be the Arras source repository")
    require_boolean(source_build.get("intelSupported"), "sourceBuild.intelSupported")

    build_script = repository_root / "build.sh"
    if not build_script.is_file():
        fail("build.sh is missing")
    build_script_text = build_script.read_text(encoding="utf-8")
    if not re.search(r"ARCHS=['\"]arm64 x86_64['\"]", build_script_text) or "ONLY_ACTIVE_ARCH=NO" not in build_script_text:
        fail("build.sh must explicitly build the universal arm64/x86_64 architecture set")

    license_data = require_mapping(root.get("license"), "license")
    if license_data.get("spdx") != "MIT":
        fail('license.spdx must be "MIT"')
    require_https_url(license_data.get("url"), "license.url")
    if not (repository_root / "LICENSE").is_file():
        fail("LICENSE does not exist")
    require_boolean(root.get("telemetry"), "telemetry")

    feature_contract = require_string(root.get("featureContractPath"), "featureContractPath")
    feature_path = (repository_root / feature_contract).resolve()
    try:
        feature_path.relative_to(repository_root.resolve())
    except ValueError:
        fail("featureContractPath must stay inside the repository")
    if not feature_path.is_file():
        fail(f"featureContractPath does not exist: {feature_contract}")

    if "homebrew" in root:
        fail("product metadata must not define a Homebrew distribution")

    scalars = load_project_scalars(project_path)
    project_bundle = project_value(
        scalars,
        ("targets", "Arras", "settings", "base", "PRODUCT_BUNDLE_IDENTIFIER"),
    )
    if root.get("bundleIdentifier") != project_bundle:
        fail(f"bundleIdentifier must match project.yml ({project_bundle})")
    deployment_target = project_value(scalars, ("options", "deploymentTarget", "macOS"))
    build_target = project_value(scalars, ("settings", "base", "MACOSX_DEPLOYMENT_TARGET"))
    if deployment_target != build_target:
        fail("project.yml deploymentTarget.macOS and MACOSX_DEPLOYMENT_TARGET disagree")
    if root.get("minimumMacOS") != deployment_target:
        fail(f"minimumMacOS must match project.yml ({deployment_target})")

    app_store = require_mapping(root.get("appStore"), "appStore")
    validate_app_store(app_store, scalars)
    validate_documentation(repository_root)


def main() -> int:
    try:
        validate()
    except ValidationError as error:
        print(f"product metadata validation failed: {error}", file=sys.stderr)
        return 1
    print("product-metadata.json is valid")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
