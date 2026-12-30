#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAGPIE_BIN="${MAGPIE_BIN:-magpie}"

if ! command -v "$MAGPIE_BIN" >/dev/null 2>&1 && [[ ! -x "$MAGPIE_BIN" ]]; then
  echo "verify-index: MAGPIE_BIN ($MAGPIE_BIN) not found or not executable" >&2
  exit 1
fi

# 1. Verify index.json schema, SPDX allowlist, path safety, SHA256, size_bytes, and full coverage.
python3 - "$REPO_ROOT" <<'PY'
import hashlib
import json
import pathlib
import re
import sys

ALLOWED_LICENSES = {"MIT", "Apache-2.0", "CC0-1.0", "BSD-2-Clause", "BSD-3-Clause"}
VALID_KINDS = {"scrape", "crawl", "batch", "watch", "research", "pipeline"}
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
KIND_RE = re.compile(r"^kind:\s*['\"]?([a-z]+)['\"]?\s*(?:#.*)?$")

repo_root = pathlib.Path(sys.argv[1]).resolve()
index_path = repo_root / "index.json"
packs_dir = (repo_root / "packs").resolve()
recipes_dir = (repo_root / "recipes").resolve()

errors: list[str] = []


def fail(msg: str) -> None:
    errors.append(msg)


if not index_path.is_file():
    sys.exit(f"verify-index: missing {index_path}")

try:
    idx = json.loads(index_path.read_text(encoding="utf-8"))
except Exception as exc:
    sys.exit(f"verify-index: invalid JSON in index.json: {exc}")

if not isinstance(idx, dict):
    sys.exit("verify-index: index.json root must be a JSON object")

sv = idx.get("schema_version")
if sv != 1 or isinstance(sv, bool):
    fail(f"schema_version must be integer 1 (got {sv!r})")

if not isinstance(idx.get("generated_at"), str) or not idx["generated_at"].strip():
    fail("generated_at must be a non-empty string")

base_url = idx.get("base_url")
if not isinstance(base_url, str) or not base_url.startswith("https://"):
    fail(f"base_url must be a non-empty https:// URL (got {base_url!r})")

packs = idx.get("packs")
recipes = idx.get("recipes")
if not isinstance(packs, list) or len(packs) == 0:
    fail("packs must be a non-empty array")
    packs = []
if not isinstance(recipes, list) or len(recipes) == 0:
    fail("recipes must be a non-empty array")
    recipes = []


def check_safe_relpath(raw_path: object, expected_prefix: str, expected_suffix: str, base_dir: pathlib.Path, label: str) -> pathlib.Path | None:
    if not isinstance(raw_path, str) or not raw_path:
        fail(f"{label}: path must be a non-empty string")
        return None
    if raw_path.startswith("/") or raw_path.startswith("\\"):
        fail(f"{label}: path {raw_path!r} must not start with '/' or '\\'")
        return None
    if "\\" in raw_path:
        fail(f"{label}: path {raw_path!r} must use forward slashes")
        return None
    parts = raw_path.split("/")
    if any(part in ("", ".", "..") for part in parts):
        fail(f"{label}: path {raw_path!r} contains illegal traversal or empty segment")
        return None
    if not raw_path.startswith(expected_prefix) or not raw_path.endswith(expected_suffix):
        fail(f"{label}: path {raw_path!r} must match {expected_prefix}*{expected_suffix}")
        return None
    candidate = (repo_root / raw_path).resolve()
    try:
        candidate.relative_to(base_dir)
    except ValueError:
        fail(f"{label}: path {raw_path!r} escapes {base_dir.name}/")
        return None
    if not candidate.is_file():
        fail(f"{label}: file does not exist: {raw_path}")
        return None
    return candidate


def check_common(entry: object, label: str, required_str_fields: tuple[str, ...]) -> bool:
    if not isinstance(entry, dict):
        fail(f"{label}: entry must be an object")
        return False
    for f in required_str_fields:
        v = entry.get(f)
        if not isinstance(v, str) or not v.strip():
            fail(f"{label}: field {f!r} must be a non-empty string")
    lic = entry.get("license")
    if lic not in ALLOWED_LICENSES:
        fail(f"{label}: license {lic!r} is not in SPDX allowlist {sorted(ALLOWED_LICENSES)}")
    tags = entry.get("tags")
    if not isinstance(tags, list) or not tags or not all(isinstance(t, str) and t.strip() for t in tags):
        fail(f"{label}: tags must be a non-empty list of strings")
    sha = entry.get("sha256")
    if not isinstance(sha, str) or not HEX64_RE.match(sha):
        fail(f"{label}: sha256 must be 64 lowercase hex characters (got {sha!r})")
    sz = entry.get("size_bytes")
    if not isinstance(sz, int) or isinstance(sz, bool) or sz <= 0:
        fail(f"{label}: size_bytes must be a positive integer (got {sz!r})")
    return True


indexed_pack_paths: set[str] = set()
seen_pack_ids: set[str] = set()
for i, entry in enumerate(packs):
    label = f"packs[{i}]"
    if not check_common(
        entry,
        label,
        ("id", "domain", "title", "description", "license", "author", "path", "sha256", "magpie_min_version", "updated_at"),
    ):
        continue
    ev = entry.get("engine_version")
    if not isinstance(ev, int) or isinstance(ev, bool) or not (1 <= ev <= 3):
        fail(f"{label}: engine_version must be integer 1..3 (got {ev!r})")
    pid = entry.get("id", "")
    if pid in seen_pack_ids:
        fail(f"{label}: duplicate pack id {pid!r}")
    seen_pack_ids.add(pid)
    resolved = check_safe_relpath(entry.get("path"), "packs/", ".json", packs_dir, label)
    if resolved is not None:
        rel = entry["path"]
        if rel in indexed_pack_paths:
            fail(f"{label}: duplicate pack path {rel!r}")
        indexed_pack_paths.add(rel)
        raw = resolved.read_bytes()
        actual_sha = hashlib.sha256(raw).hexdigest()
        actual_size = len(raw)
        if actual_sha != entry.get("sha256"):
            fail(f"{label} ({rel}): sha256 mismatch (index={entry.get('sha256')}, actual={actual_sha})")
        if actual_size != entry.get("size_bytes"):
            fail(f"{label} ({rel}): size_bytes mismatch (index={entry.get('size_bytes')}, actual={actual_size})")
        try:
            pack_doc = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            fail(f"{label} ({rel}): invalid JSON: {exc}")
        else:
            pack_entries = pack_doc.get("entries", [])
            if isinstance(pack_entries, list) and pack_entries:
                actual_max_ev = max(
                    e.get("engine_version", 0)
                    for e in pack_entries
                    if isinstance(e, dict) and isinstance(e.get("engine_version"), int)
                )
                if actual_max_ev != ev:
                    fail(f"{label} ({rel}): engine_version mismatch (index={ev}, actual={actual_max_ev})")

indexed_recipe_paths: set[str] = set()
seen_recipe_ids: set[str] = set()
seen_recipe_slugs: set[str] = set()
for i, entry in enumerate(recipes):
    label = f"recipes[{i}]"
    if not check_common(
        entry,
        label,
        ("id", "slug", "kind", "title", "description", "license", "author", "path", "sha256", "magpie_min_version", "updated_at"),
    ):
        continue
    rid = entry.get("id", "")
    slug = entry.get("slug", "")
    if rid in seen_recipe_ids:
        fail(f"{label}: duplicate recipe id {rid!r}")
    seen_recipe_ids.add(rid)
    if slug in seen_recipe_slugs:
        fail(f"{label}: duplicate recipe slug {slug!r}")
    seen_recipe_slugs.add(slug)
    kind = entry.get("kind")
    if kind not in VALID_KINDS:
        fail(f"{label}: kind {kind!r} not in {sorted(VALID_KINDS)}")
    resolved = check_safe_relpath(entry.get("path"), "recipes/", ".magpie.yaml", recipes_dir, label)
    if resolved is not None:
        rel = entry["path"]
        if rel in indexed_recipe_paths:
            fail(f"{label}: duplicate recipe path {rel!r}")
        indexed_recipe_paths.add(rel)
        raw = resolved.read_bytes()
        actual_sha = hashlib.sha256(raw).hexdigest()
        actual_size = len(raw)
        if actual_sha != entry.get("sha256"):
            fail(f"{label} ({rel}): sha256 mismatch (index={entry.get('sha256')}, actual={actual_sha})")
        if actual_size != entry.get("size_bytes"):
            fail(f"{label} ({rel}): size_bytes mismatch (index={entry.get('size_bytes')}, actual={actual_size})")
        file_kind = None
        for line in raw.decode("utf-8").splitlines():
            m = KIND_RE.match(line)
            if m:
                file_kind = m.group(1)
                break
        if file_kind != kind:
            fail(f"{label} ({rel}): kind mismatch (index={kind!r}, file={file_kind!r})")

# Check that every file in packs/ and recipes/ is indexed.
disk_packs = {f"packs/{p.name}" for p in packs_dir.iterdir() if p.is_file()}
unindexed_packs = sorted(disk_packs - indexed_pack_paths)
if unindexed_packs:
    fail(f"unindexed files in packs/: {unindexed_packs}")

disk_recipes = {f"recipes/{p.name}" for p in recipes_dir.iterdir() if p.is_file()}
unindexed_recipes = sorted(disk_recipes - indexed_recipe_paths)
if unindexed_recipes:
    fail(f"unindexed files in recipes/: {unindexed_recipes}")

if errors:
    for err in errors:
        print(f"verify-index: ERROR: {err}", file=sys.stderr)
    sys.exit(1)

print(f"verify-index: index.json metadata & integrity OK ({len(packs)} packs, {len(recipes)} recipes)")
PY

# 2. Run isolated magpie CLI dry-run validation against every pack and recipe.
TMP_HOME="$(mktemp -d)"
trap 'rm -rf "$TMP_HOME"' EXIT
export XDG_CONFIG_HOME="$TMP_HOME/config"
export XDG_DATA_HOME="$TMP_HOME/data"
export MAGPIE_CACHE_DB="$TMP_HOME/data/magpie/cache.db"
mkdir -p "$XDG_CONFIG_HOME/magpie" "$XDG_DATA_HOME/magpie"

pack_count=0
for pack in "$REPO_ROOT"/packs/*; do
  [[ -f "$pack" ]] || continue
  echo "verify-index: validating pack $(basename "$pack")"
  "$MAGPIE_BIN" cache import --dry-run "$pack" >/dev/null
  pack_count=$((pack_count + 1))
done
if [[ "$pack_count" -eq 0 ]]; then
  echo "verify-index: ERROR: no pack files found in packs/" >&2
  exit 1
fi

recipe_count=0
for recipe in "$REPO_ROOT"/recipes/*; do
  [[ -f "$recipe" ]] || continue
  echo "verify-index: validating recipe $(basename "$recipe")"
  "$MAGPIE_BIN" run --dry-run "$recipe" >/dev/null
  recipe_count=$((recipe_count + 1))
done
if [[ "$recipe_count" -eq 0 ]]; then
  echo "verify-index: ERROR: no recipe files found in recipes/" >&2
  exit 1
fi

echo "verify-index: ALL CHECKS PASSED ($pack_count packs, $recipe_count recipes)"
