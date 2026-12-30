#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$REPO_ROOT" <<'PY'
import hashlib
import json
import os
import pathlib
import re
import sys

ALLOWED_LICENSES = {"MIT", "Apache-2.0", "CC0-1.0", "BSD-2-Clause", "BSD-3-Clause"}
VALID_KINDS = {"scrape", "crawl", "batch", "watch", "research", "pipeline"}
KIND_RE = re.compile(r"^kind:\s*['\"]?([a-z]+)['\"]?\s*(?:#.*)?$")

repo_root = pathlib.Path(sys.argv[1]).resolve()
meta_path = repo_root / "metadata.json"
packs_dir = repo_root / "packs"
recipes_dir = repo_root / "recipes"

if not meta_path.is_file():
    sys.exit(f"build-index: missing {meta_path}")

meta = json.loads(meta_path.read_text(encoding="utf-8"))
base_url = meta.get("base_url", "").rstrip("/")
if not base_url.startswith("https://"):
    sys.exit(f"build-index: base_url must start with https:// (got {base_url!r})")

pack_meta = meta.get("packs", {})
recipe_meta = meta.get("recipes", {})


def file_digest_and_size(path: pathlib.Path) -> tuple[str, int]:
    raw = path.read_bytes()
    return hashlib.sha256(raw).hexdigest(), len(raw)


def validate_meta(kind_label: str, key: str, m: dict) -> None:
    for field in ("title", "description", "license", "author", "magpie_min_version", "updated_at"):
        val = m.get(field)
        if not isinstance(val, str) or not val.strip():
            sys.exit(f"build-index: {kind_label} {key!r}: missing or empty metadata field {field!r}")
    if m["license"] not in ALLOWED_LICENSES:
        sys.exit(
            f"build-index: {kind_label} {key!r}: license {m['license']!r} not in allowlist {sorted(ALLOWED_LICENSES)}"
        )
    tags = m.get("tags")
    if not isinstance(tags, list) or not tags or not all(isinstance(t, str) and t.strip() for t in tags):
        sys.exit(f"build-index: {kind_label} {key!r}: tags must be a non-empty list of strings")


def extract_recipe_kind(path: pathlib.Path) -> str:
    for line in path.read_text(encoding="utf-8").splitlines():
        m = KIND_RE.match(line)
        if m:
            kind = m.group(1)
            if kind not in VALID_KINDS:
                sys.exit(f"build-index: {path.name}: unsupported kind {kind!r}")
            return kind
    sys.exit(f"build-index: {path.name}: could not find top-level 'kind:' field")


packs = []
pack_files = sorted(p for p in packs_dir.iterdir() if p.is_file())
seen_pack_ids = set()
for p in pack_files:
    if not p.name.endswith(".json"):
        sys.exit(f"build-index: unexpected non-.json file in packs/: {p.name}")
    pack_id = p.name[: -len(".json")]
    if pack_id not in pack_meta:
        sys.exit(f"build-index: pack {p.name} missing entry in metadata.json")
    m = pack_meta[pack_id]
    validate_meta("pack", pack_id, m)

    doc = json.loads(p.read_text(encoding="utf-8"))
    if doc.get("pack_version") != 1:
        sys.exit(f"build-index: {p.name}: expected pack_version 1 (got {doc.get('pack_version')!r})")
    entries = doc.get("entries")
    if not isinstance(entries, list) or not entries:
        sys.exit(f"build-index: {p.name}: pack must contain at least one entry")
    domains = {e.get("domain") for e in entries}
    if domains != {pack_id}:
        sys.exit(f"build-index: {p.name}: entry domains {sorted(domains)} must match filename {pack_id!r}")
    engine_versions = [e.get("engine_version") for e in entries]
    if not all(isinstance(v, int) and not isinstance(v, bool) and 1 <= v <= 3 for v in engine_versions):
        sys.exit(f"build-index: {p.name}: invalid engine_version values {engine_versions!r}")

    sha256, size_bytes = file_digest_and_size(p)
    packs.append(
        {
            "id": pack_id,
            "domain": pack_id,
            "title": m["title"],
            "description": m["description"],
            "license": m["license"],
            "author": m["author"],
            "tags": m["tags"],
            "path": f"packs/{p.name}",
            "sha256": sha256,
            "size_bytes": size_bytes,
            "engine_version": max(engine_versions),
            "magpie_min_version": m["magpie_min_version"],
            "updated_at": m["updated_at"],
        }
    )
    seen_pack_ids.add(pack_id)

extra_pack_meta = sorted(set(pack_meta.keys()) - seen_pack_ids)
if extra_pack_meta:
    sys.exit(f"build-index: metadata.json lists packs without files: {extra_pack_meta}")

recipes = []
recipe_files = sorted(p for p in recipes_dir.iterdir() if p.is_file())
seen_recipe_slugs = set()
for p in recipe_files:
    if not p.name.endswith(".magpie.yaml"):
        sys.exit(f"build-index: unexpected non-.magpie.yaml file in recipes/: {p.name}")
    slug = p.name[: -len(".magpie.yaml")]
    if slug not in recipe_meta:
        sys.exit(f"build-index: recipe {p.name} missing entry in metadata.json")
    m = recipe_meta[slug]
    validate_meta("recipe", slug, m)

    kind = extract_recipe_kind(p)
    sha256, size_bytes = file_digest_and_size(p)
    recipes.append(
        {
            "id": slug,
            "slug": slug,
            "kind": kind,
            "title": m["title"],
            "description": m["description"],
            "license": m["license"],
            "author": m["author"],
            "tags": m["tags"],
            "path": f"recipes/{p.name}",
            "sha256": sha256,
            "size_bytes": size_bytes,
            "magpie_min_version": m["magpie_min_version"],
            "updated_at": m["updated_at"],
        }
    )
    seen_recipe_slugs.add(slug)

extra_recipe_meta = sorted(set(recipe_meta.keys()) - seen_recipe_slugs)
if extra_recipe_meta:
    sys.exit(f"build-index: metadata.json lists recipes without files: {extra_recipe_meta}")

all_updated = [entry["updated_at"] for entry in packs + recipes]
generated_at = os.environ.get("GENERATED_AT") or (max(all_updated) if all_updated else "1970-01-01T00:00:00Z")

index_doc = {
    "schema_version": 1,
    "generated_at": generated_at,
    "base_url": base_url,
    "packs": packs,
    "recipes": recipes,
}

out_path = repo_root / "index.json"
tmp_path = repo_root / "index.json.tmp"
tmp_path.write_text(json.dumps(index_doc, indent=2) + "\n", encoding="utf-8")
os.replace(tmp_path, out_path)
print(f"build-index: wrote {out_path} ({len(packs)} packs, {len(recipes)} recipes)")
PY
