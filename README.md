# magpie-registry

Static community index of audited **selector packs** and **recipes** for [Magpie](https://github.com/motherlodelab/magpie) (`index.json` schema v1).

Every entry in `index.json` carries a SHA-256 digest and byte size verified by CI and enforced client-side by `magpie pack install` and `magpie recipe install` before anything is parsed or written.

## Repository layout

```text
index.json                   # Generated static v1 index (do not hand-edit)
metadata.json                # Curated metadata (title, description, license, tags)
packs/<domain>.json          # Audited selector packs (pack_version: 1, engine_version: 1..4)
recipes/<slug>.magpie.yaml   # Audited recipes (version: 1)
scripts/build-index.sh       # Deterministically regenerates index.json
scripts/verify-index.sh      # Verifies index.json, digests, paths, and dry-run CLI checks
.github/workflows/verify.yml # GitHub Actions CI gate
```

## Contributing a selector pack

1. Export and audit a clean selector pack from Magpie:
   ```bash
   magpie cache export --domain example.com -o packs/example.com.json
   ```
2. Verify the pack contains no credentials, cookies, tokens, or personal data, and uses `pack_version: 1` with `engine_version` `1..4`.
3. Add the pack's catalog entry to `metadata.json` under `"packs"`.
4. Regenerate `index.json` and run verification:
   ```bash
   ./scripts/build-index.sh
   MAGPIE_BIN=magpie ./scripts/verify-index.sh
   ```
5. Open a pull request. CI must pass all checks before merge.

## Contributing a recipe

1. Add a version-1 recipe under `recipes/<slug>.magpie.yaml` (`kind: pipeline|scrape|crawl|batch|watch|research`) with safe default values under `vars:` so `magpie run --dry-run` succeeds without external files or secrets.
2. Add the recipe's catalog entry to `metadata.json` under `"recipes"`.
3. Regenerate `index.json` and run verification:
   ```bash
   ./scripts/build-index.sh
   MAGPIE_BIN=magpie ./scripts/verify-index.sh
   ```
4. Open a pull request.

## Licensing requirements

All contributed packs and recipes must declare one of the following approved SPDX license identifiers in `metadata.json` (and reflected in `index.json`):

- `MIT`
- `Apache-2.0`
- `CC0-1.0`
- `BSD-2-Clause`
- `BSD-3-Clause`

Contributions using unapproved licenses, missing licenses, non-public target credentials, or failing `scripts/verify-index.sh` are automatically rejected by CI.
