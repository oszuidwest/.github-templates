# GitHub Actions Templates

Shared GitHub Actions for repositories at oszuidwest. Two delivery models:

- **Copy-paste templates** (`workflow-templates/`, `config-templates/`) - drop-in files. Use for project-shaped pieces (Dockerfile linting, Trivy scan, shellcheck) where the consumer barely customizes.
- **Reusable workflows** (`.github/workflows/`) - normally called via `uses: oszuidwest/.github-templates/.github/workflows/<name>.yml@v3`. The two Docker security workflows use `@main`. Use for the larger Go CI/release/Docker pipeline where parameterization replaces copy-paste drift.

## Copy-paste templates

```bash
# Workflows
cp workflow-templates/docker-quality.yml   .github/workflows/
cp workflow-templates/docker-security.yml  .github/workflows/
cp workflow-templates/shell-quality.yml    .github/workflows/

# Config
cp config-templates/.hadolint.yaml         ./
cp config-templates/dependabot.yml         .github/
cp config-templates/phpcs.xml.dist         ./   # WordPress plugin baseline
```

| Workflow | Purpose | Fails on |
|----------|---------|----------|
| docker-quality | Dockerfile, YAML and Compose linting | Lint errors |
| docker-security | Thin caller for centralized Trivy scanning | Never; reports only |
| shell-quality | ShellCheck (only on .sh changes) | Lint errors |

### Customization

**Dockerfile not in root?** Call `docker-security-build.yml` directly and pass
`dockerfile-path`; see the reusable workflow section below.

**Adjust Hadolint rules?** Edit `.hadolint.yaml`, not the workflow.

### `phpcs.xml.dist` - WordPress plugin baseline

Shared phpcs ruleset for oszuidwest WordPress plugins. Drop into the plugin root as `phpcs.xml` (or `phpcs.xml.dist`) and prepend the per-plugin specifics. Required additions:

```xml
<file>my-plugin.php</file>
<file>includes</file>

<config name="text_domain" value="my-plugin"/>

<rule ref="WordPress.NamingConventions.PrefixAllGlobals">
    <properties>
        <property name="prefixes" type="array">
            <element value="my_plugin"/>
            <element value="MY_PLUGIN"/>
        </properties>
    </properties>
</rule>
```

The baseline locks down `WordPress-Extra` + `WordPress-Docs` + `PHPCompatibilityWP` against `8.4-` / WP 6.8+. Override this file's `<config name="testVersion"/>` only when a plugin needs a wider PHP range.

## Reusable workflows

Call from the consumer repo's own `.github/workflows/` files. Most reusable
workflows should pin to the moving major tag (`@v3`) so template fixes follow
automatically, or to a patch tag (`@v3.5.2`) to freeze. The Docker security
callers currently pin to `@main` because the whole point is to absorb scanning
policy updates centrally without rolling every repository.

### `docker-security-build.yml` - reusable Docker image scan

Builds the caller repository's Docker image locally and scans it with Trivy.
SARIF is uploaded to GitHub Security only for public non-PR runs; pull requests
and private repositories still get a non-blocking high/critical table summary.
The image is always built without layer cache: cached RUN layers freeze
package installs, so a cached scan keeps reporting stale packages and misses
security updates that a fresh build would pull in.

Public non-PR runs also scan the image that is already published and upload
those results under their own category, `<category or docker-security>-published`.
A fresh build cannot show what a published image still contains. If the
registry answers `manifest unknown` or `denied` the scan is skipped with a
notice. Other errors from that check skip it with a warning. A failure in the
scan or upload itself fails the job.

```yaml
name: Docker Security
"on":
  push: { branches: [main] }
  pull_request:
  schedule:
    - cron: "0 4 * * 0"
  workflow_dispatch:
permissions:
  contents: read
  security-events: write
jobs:
  security:
    uses: oszuidwest/.github-templates/.github/workflows/docker-security-build.yml@main
    with:
      event-name: ${{ github.event_name }}
      repository-private: ${{ github.event.repository.private }}
```

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `context` | string | no | `.` | Docker build context. |
| `dockerfile-path` | string | no | `Dockerfile` | Dockerfile path relative to repo root. |
| `image-ref` | string | no | `<owner>/<repo>:security-scan` | Local image ref used by Trivy. |
| `build-args` | string | no | `''` | Multiline Docker build args. |
| `category` | string | no | `''` | SARIF upload category. Set a unique value per image when one repo scans multiple images; empty uses the codeql-action default. |
| `published-image` | string | no | `ghcr.io/<owner>/<repo>:latest` | Published image to scan on public non-PR runs. Set it when the image name differs from the repo. |
| `event-name` | string | yes | n/a | Pass `${{ github.event_name }}` from the caller. |
| `repository-private` | boolean | yes | n/a | Pass `${{ github.event.repository.private }}`. |
| `sarif-severity` | string | no | `CRITICAL,HIGH,MEDIUM` | Severities uploaded to GitHub Security. |
| `summary-severity` | string | no | `CRITICAL,HIGH` | Severities shown in logs. |
| `scanners` | string | no | `vuln,secret` | Trivy scanners. |
| `timeout-minutes` | number | no | `30` | Job timeout. |

Example for a non-root Dockerfile with build args:

```yaml
jobs:
  security:
    uses: oszuidwest/.github-templates/.github/workflows/docker-security-build.yml@main
    with:
      dockerfile-path: docker/Dockerfile
      build-args: |
        TOOL=odr-padenc
        VERSION=${{ needs.env.outputs.odr-padenc-version }}
      event-name: ${{ github.event_name }}
      repository-private: ${{ github.event.repository.private }}
```

When one Dockerfile produces multiple images (different build args), call the
workflow with a matrix and give every image its own `category`. Without a
unique category the SARIF uploads share one analysis and overwrite each other,
so only the last-uploaded image is visible in the Security tab:

```yaml
jobs:
  security:
    name: ${{ matrix.image }}
    strategy:
      fail-fast: false
      matrix:
        include:
          - { image: odr-padenc, tool: odr-padenc, variant: "" }
          - { image: odr-audioenc-full, tool: odr-audioenc, variant: full }
    uses: oszuidwest/.github-templates/.github/workflows/docker-security-build.yml@main
    with:
      dockerfile-path: docker/Dockerfile
      build-args: |
        TOOL=${{ matrix.tool }}
        VARIANT=${{ matrix.variant }}
      category: security-scan-${{ matrix.image }}
      event-name: ${{ github.event_name }}
      repository-private: ${{ github.event.repository.private }}
```

### `docker-security-images.yml` - reusable existing image scan

Scans one or more existing image references. Use this for deployment repos that
pin upstream images in Compose instead of building a local Dockerfile.

```yaml
jobs:
  images:
    runs-on: ubuntu-latest
    outputs:
      images-json: ${{ steps.images.outputs.images-json }}
    steps:
      - uses: actions/checkout@v7
      - id: images
        run: |
          IMAGE="$(awk '$2 ~ /^example:/ { print $2; exit }' docker-compose.yml)"
          echo "images-json=$(jq -cn --arg image "$IMAGE" \
            '[{name:"app", image:$image, category:"container-app"}]')" \
            >> "$GITHUB_OUTPUT"

  security:
    needs: images
    uses: oszuidwest/.github-templates/.github/workflows/docker-security-images.yml@main
    with:
      images-json: ${{ needs.images.outputs.images-json }}
      event-name: ${{ github.event_name }}
      repository-private: ${{ github.event.repository.private }}
```

`images-json` is a JSON array. Each entry supports:

| Field | Required | Notes |
|-------|----------|-------|
| `name` | yes | Matrix display name. |
| `image` | yes | Image reference for Trivy. |
| `category` | yes | SARIF category, e.g. `container-caddy`. |
| `pkg_types` | no | Trivy package types. Defaults to `os,library`; use `os` for OS-only scans. |

### `go-ci.yml` - Go CI

```yaml
name: CI
"on":
  push: { branches: [main], paths: ['**.go', 'go.mod', 'go.sum'] }
  pull_request: { branches: [main], paths: ['**.go', 'go.mod', 'go.sum'] }
permissions: { contents: read }
jobs:
  ci:
    uses: oszuidwest/.github-templates/.github/workflows/go-ci.yml@v3
```

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `go-version-file` | string | no | `go.mod` | Passed to `actions/setup-go`. |
| `enable-frontend` | boolean | no | `false` | Adds the frontend lint job. |
| `frontend-tool` | string | no | `bun` | Only `bun` is supported. |
| `enable-deadcode` | boolean | no | `true` | Installs and runs deadcode analysis. |

The Go job runs `go test -race -shuffle=on -v ./...`, `go vet`, `go fmt` with diff check, golangci-lint, `deadcode`, and `govulncheck`. Staticcheck is available through golangci-lint and is controlled by each consumer's linter configuration, avoiding a duplicate standalone installation and scan. Analysis tool versions are managed centrally by this repository and cannot be overridden by consumers.

`enable-deadcode: false` skips only deadcode installation and execution; use it only as a temporary escape hatch for an upstream analysis regression. `govulncheck` and the golangci-lint suite remain enabled.

### `go-release.yml` - Go release

```yaml
name: Release
"on":
  push: { tags: ['v*'] }
  workflow_dispatch:
    inputs:
      version: { description: 'Version to build', required: true, default: 'edge' }
permissions:
  contents: read
jobs:
  release:
    uses: oszuidwest/.github-templates/.github/workflows/go-release.yml@v3
    with:
      project-name: zwfm-metadata
      ldflags-target: zwfm-metadata/utils
      build-matrix: '[{"os":"linux","arch":"amd64"},{"os":"linux","arch":"arm64"},{"os":"darwin","arch":"arm64"}]'
      version: ${{ inputs.version }}
    permissions:
      contents: write
```

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `project-name` | string | yes | n/a | Binary basename and edge artifact prefix. |
| `ldflags-target` | string | yes | n/a | Package path containing `Version`, `Commit`, and `BuildTime`. |
| `build-matrix` | string | yes | n/a | JSON array of `{os, arch, arm?, ldflags?}` build targets; optional `ldflags` is appended after the injected symbols, e.g. `{"os":"windows","arch":"amd64","ldflags":"-H windowsgui"}`. |
| `main-package` | string | no | `.` | Set to `./cmd/foo` for non-root commands. |
| `version` | string | no | `''` | Forward the caller's `workflow_dispatch` input; leave empty for tag pushes. |
| `allow-tag-rebuild` | boolean | no | `false` | Permit a manual rebuild of a pre-existing tag whose commit differs from the dispatch ref. |
| `release-body` | string | no | `''` | Optional markdown prepended to generated release notes. |
| `package-script` | string | no | `''` | Bash script in the caller's repository, e.g. `deploy/package.sh`, that runs between build and publish. Non-hidden files directly in `dist/` are published. |

Outputs:

| Output | Notes |
|--------|-------|
| `version` | Resolved release version. `vX.Y.Z` for tagged runs, `edge-<short-sha>` for edge. |
| `is_release` | `'true'` for tagged releases (including prereleases), `'false'` for edge. Gate downstream Docker publish on this. |
| `commit` | Resolved build commit SHA. Usually matches `github.sha`; differs only for explicit tag rebuilds. |

**LDFLAGS contract:** the workflow injects PascalCase symbols `Version`, `Commit`, `BuildTime` at the package path you pass in `ldflags-target`. The Go package must declare those exact identifiers (e.g. `var Version, Commit, BuildTime string`). Lowercase names (`version`, `buildTime`) are not patched.

Binaries are built with `CGO_ENABLED=0`, `-trimpath` (source paths are recorded as module paths, not runner paths) and `-ldflags "-s -w"` (no symbol table or DWARF; panic traces keep function names and file:line).

For manual releases, `version: vX.Y.Z` creates the tag on the dispatch commit
when it does not already exist. If the tag already exists, the workflow only
reuses it by default when it points at the same commit as the dispatch ref. This
keeps caller-side `needs:` gates aligned with the binaries that are published.
Set `allow-tag-rebuild: true` only when intentionally rebuilding an existing
tag from its original commit.

Supported triggers are tag pushes (`refs/tags/*`) and `workflow_dispatch`. Any
other event — including branch pushes, `schedule`, and `release` — fails fast
instead of being treated as a release.

#### Releasing with a Docker image

To publish a Docker image, compose with `docker-publish.yml` from a second job in the caller workflow, gated on the release outputs:

```yaml
jobs:
  release:
    uses: oszuidwest/.github-templates/.github/workflows/go-release.yml@v3
    with:
      project-name: zwfm-metadata
      ldflags-target: zwfm-metadata/utils
      build-matrix: '[{"os":"linux","arch":"amd64"},{"os":"linux","arch":"arm64"}]'
      version: ${{ inputs.version }}
    permissions:
      contents: write

  docker:
    needs: release
    if: needs.release.outputs.is_release == 'true'
    uses: oszuidwest/.github-templates/.github/workflows/docker-publish.yml@v3
    with:
      version: ${{ needs.release.outputs.version }}
      image-labels: |
        org.opencontainers.image.title=ZuidWest FM Metadata
        org.opencontainers.image.licenses=MIT
    permissions:
      contents: read
      packages: write
```

The `if:` skips Docker for edge runs; `needs.release.outputs.version` forwards the resolved tag (with `v` prefix) so `docker-publish.yml`'s semver patterns produce the expected `:1.2.3`, `:1.2`, `:1`, `:latest` tags. Each job declares only the permissions it needs - non-Docker callers stay at `contents: write` only.

### `docker-publish.yml` - reusable Docker build/push

Called from a release flow alongside `go-release.yml` (see "Releasing with a Docker image" above) or directly from a tag push when no Go binary is involved. `github.ref_name` resolves to the tag - empty values and `edge` are rejected by the workflow:

```yaml
name: Publish Docker
"on":
  push: { tags: ['v*'] }
permissions: { contents: read }
jobs:
  publish:
    uses: oszuidwest/.github-templates/.github/workflows/docker-publish.yml@v3
    with:
      version: ${{ github.ref_name }}
    permissions:
      contents: read
      packages: write
```

The workflow sets up QEMU before Buildx so the default
`linux/amd64,linux/arm64` platforms build on GitHub-hosted runners.
The image is always built without layer cache: a cached RUN layer would ship
the packages of an earlier build, even in a new release.

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `version` | string | yes | n/a | Release version. Empty and `edge` are rejected. |
| `image-name` | string | no | `''` | Empty resolves to `${{ github.repository }}`. |
| `dockerfile-path` | string | no | `Dockerfile` | Dockerfile path relative to repo root. |
| `platforms` | string | no | `linux/amd64,linux/arm64` | Comma-separated Docker buildx platforms. |
| `image-labels` | string | no | `''` | Multiline OCI labels passed to metadata/build. |

### `wp-ci.yml` - WordPress plugin lint

PHP matrix `["8.4", "8.5", "8.6"]`, fixed `wp-plugin-check` check exclusions, optional path exclusions for development-only files and directories, and an optional translations job that auto-runs when `languages/*.pot` exists.

```yaml
name: Lint
"on":
  push: { branches: [main], paths: ['**/*.php', 'composer.json', 'composer.lock', 'phpcs.xml', 'phpstan.neon', 'languages/**'] }
  pull_request: { paths: ['**/*.php', 'composer.json', 'composer.lock', 'phpcs.xml', 'phpstan.neon', 'languages/**'] }
  workflow_dispatch:
permissions: { contents: read }
jobs:
  lint:
    permissions:
      contents: read
      pull-requests: write
    uses: oszuidwest/.github-templates/.github/workflows/wp-ci.yml@v3
    with:
      plugin-check-exclude-directories: |
        scripts
        tests
```

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `plugin-check-exclude-files` | string | no | `''` | Multiline list of files excluded from Plugin Check. |
| `plugin-check-exclude-directories` | string | no | `''` | Multiline list of directories excluded from Plugin Check. |
| `phpstan-memory-limit` | string | no | `2G` | Value passed to `phpstan analyse --memory-limit`. |

The caller grants `pull-requests: write` to the reusable workflow so Plugin Check can publish or update its pull-request result comment. The called workflow keeps this permission on the `php` job; the separate `translations` job remains read-only.

The `php` job runs on PHP 8.4, 8.5 and 8.6: `php --syntax-check` on every `*.php` file in the repository except `.git/`, `vendor/` and `node_modules/` (any compile-time message, deprecations included, fails the step), `composer validate --strict --no-check-publish` (warnings such as a missing `license` fail), `composer install`, `phpcs` (checkstyle/cs2pr) and `phpstan` with `--memory-limit` (checkstyle/cs2pr). On PHP 8.4 it also runs `composer audit --locked --no-interaction`, which fails on security advisories and abandoned packages in `composer.lock`. All run steps use bash, so a failing command on the left of a pipe fails the step, and checkout does not keep the token in the git config. `wordpress/plugin-check-action@v1` runs once, on PHP 8.4, with wp-env pinned to PHP 8.4 via `WP_ENV_PHP_VERSION`. Plugin-check check exclusions are fixed to `late_escaping`, `plugin_review_phpcs`, `file_type`, `plugin_readme`, and `plugin_updater`. The exclude inputs are for development-only paths such as `scripts/` and `tests/`; production code that fails other checks is fixed in code rather than by configuring the workflow.

The `translations` job auto-detects `languages/*.pot`, runs `wp i18n make-pot` against a fresh copy, and fails on missing strings. It only compares `msgid` lines: stale references and strings that are no longer used do not fail. A repository that wants a full comparison keeps its own check next to this one. It also fails when the POT's `Report-Msgid-Bugs-To` is not `https://github.com/<owner>/<repo>/issues`. `make-pot` defaults to a wordpress.org support URL, so set the header in a root `wp-cli.yml`:

```yaml
i18n make-pot:
  headers:
    Report-Msgid-Bugs-To: https://github.com/<owner>/<repo>/issues
```

Slug and domain are derived from the POT filename (e.g. `languages/foo.pot` -> slug+domain `foo`).

Consumer requirements: `composer.json` declares `phpcs` and `phpstan` as dev dependencies and passes `composer validate --strict`; `composer.lock` is committed; `phpcs.xml` (or `phpcs.xml.dist`) and `phpstan.neon` exist at repo root.

### `wp-js-ci.yml` - WordPress plugin JS lint

Strict shape, no inputs. Node 24, `npm ci`, `npm run lint`. Convention: consumer's `package.json` defines `lint` (typically `biome check assets/`).

```yaml
name: JS Lint
"on":
  push: { branches: [main], paths: ['**/*.js', '**/*.ts', '**/*.css', 'package.json', 'package-lock.json', 'biome.json'] }
  pull_request: { paths: ['**/*.js', '**/*.ts', '**/*.css', 'package.json', 'package-lock.json', 'biome.json'] }
  workflow_dispatch:
permissions: { contents: read }
jobs:
  lint:
    uses: oszuidwest/.github-templates/.github/workflows/wp-js-ci.yml@v3
```

### `wp-release.yml` - WordPress plugin release

Manual `workflow_dispatch`. Reads the `Version:` header from `<plugin-slug>.php`, compares against the latest git tag, and tags + zips + publishes when bumped (or when `force: true`). Translations are auto-compiled when `languages/*.po` exists.

```yaml
name: Release
"on":
  workflow_dispatch:
    inputs:
      force:
        description: 'Release even if the version was not bumped'
        type: boolean
        default: false
permissions: { contents: read }
jobs:
  release:
    uses: oszuidwest/.github-templates/.github/workflows/wp-release.yml@v3
    with:
      force: ${{ inputs.force }}
      # plugin-slug: zuidwest-cache-manager  # override only if slug != repo name
    permissions:
      contents: write
```

Inputs:

| Input | Type | Required | Default | Notes |
|-------|------|----------|---------|-------|
| `plugin-slug` | string | no | repo name | Used as zip rootdir, zip filename, and expected main file (`<slug>.php` at repo root). Override only when slug differs from repo name. |
| `force` | boolean | no | `false` | Release even when the version is not bumped. |

Outputs:

| Output | Notes |
|--------|-------|
| `version` | Version extracted from the plugin header. |
| `released` | `'true'` when a GitHub release was created, `'false'` when skipped. |

**Packaging behavior:**

- Version regex: `^[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$`. Pre-release versions (`X.Y.Z-beta.N`, etc.) are auto-marked `prerelease` on the GitHub release.
- Production build: PHP 8.4 + `composer install --no-dev --optimize-autoloader`.
- Translations: `msgfmt` runs over `languages/*.po` when any exist. `vendor/` and the compiled `.mo` files are bundled into the zip.
- Additional excludes: add an optional `.distignore` at the repository root with one rsync exclude pattern per line. Blank lines and lines starting with `#` or `;` are ignored. The workflow fails if a pattern excludes the main `<plugin-slug>.php` file.
- Built-in rsync exclude list (kept identical across consumers): `release/`, `.git/`, `.github/`, `.claude/`, `.distignore`, `wp-cli.yml`, `node_modules/`, `composer.json`, `composer.lock`, `package.json`, `package-lock.json`, `biome.json`, `phpcs.xml`, `phpcs.xml.dist`, `phpstan.neon`, `phpstan-bootstrap.php`, `phpstan-bootstrap.stub`, `*.log`, `.gitignore`, `CLAUDE.md`, `AGENTS.md`, `.DS_Store`. `vendor/` and `README.md` are kept in the zip.

The release job tags the current commit, builds `<slug>-<version>.zip`, and creates a GitHub release with `--generate-notes`. If the latest tag already matches the header version and `force` is `false`, the workflow exits with a notice and the `released` output is `'false'`. Versions are compared by SemVer precedence, so `1.0.0` counts as a bump after `1.0.0-rc.1`. When the workflow goes on to release and a tag for the header version already exists (for example with `force: true`), that tag must point at the checked-out commit, or the job fails. `tests/version-gt.sh` checks the compare function against a table of cases.

The `plugin-slug` input exists for plugins where the slug currently differs from the repo name (`zw-cacheman` -> `zuidwest-cache-manager`, `zw-liveblog` -> `zuidwest-liveblog`, `zw-gr26-wp` -> `zw-gr26`). Those plugins have open rename issues; once landed, they can drop the override.

### Composing custom pre-release gates

`go-release.yml` is build-and-ship only - it does not run tests, lint, or fmt. The assumption is that PR CI already gated the merge into main, so a tag on main is releasable by construction. This is the standard "trust main" model: don't repeat verification work in the release path.

If a consumer needs an extra pre-release check that PR CI doesn't cover (integration tests against a live service, smoke tests, etc.), gate the release on it via `needs:` instead of asking the template to grow another input:

```yaml
name: Release
"on":
  push: { tags: ['v*'] }
  workflow_dispatch:
    inputs:
      version: { description: 'Version to build', required: true, default: 'edge' }
permissions:
  contents: read
jobs:
  pre-release:
    uses: ./.github/workflows/integration-test.yml

  release:
    needs: pre-release
    uses: oszuidwest/.github-templates/.github/workflows/go-release.yml@v3
    with:
      project-name: my-service
      ldflags-target: github.com/org/my-service/version
      build-matrix: '[{"os":"linux","arch":"amd64"}]'
      version: ${{ inputs.version }}
    permissions:
      contents: write
```

The custom job lives in the consumer repo, the template stays small, and
`needs:` short-circuits the release if the gate fails. On manual releases of an
existing `vX.Y.Z` tag, the release workflow also verifies that the tag points at
the same commit as the dispatch ref. That prevents a gate on `main` from
accidentally approving binaries rebuilt from an older tag. If you must rebuild
an existing tag, set `allow-tag-rebuild: true` on the release job and treat that
run as an explicit bypass of caller-side gates for the tag commit.

## Maintenance contract

- **Versioning:** semver. Patch for compatible bug fixes and documentation clarifications, minor for additive optional inputs and for stricter checks that every current consumer already passes, major for breaking changes (renamed/removed inputs, permission model changes, or default changes that break consumers, including a stricter check that a current consumer fails). Each major line keeps an immutable `vX.Y.Z` and a moving `vX` tag; most consumers pin to `@vX` to follow fixes or `@vX.Y.Z` to freeze. Docker security callers use `@main` to follow scanning policy changes.
- **Active major lines:** `v3` only.
- **Release tags:** after a validated merge to `main`, tag the exact merge commit and move the major tag. Set `VERSION` to the new `vX.Y.Z` and `MERGE_SHA` to the merge commit first:
  ```bash
  (
    set -e
    : "${VERSION:?Set VERSION to the new vX.Y.Z tag}"
    : "${MERGE_SHA:?Set MERGE_SHA to the validated merge commit}"
    MAJOR=${VERSION%%.*}
    REMOTE=$(git ls-remote --tags origin "refs/tags/$VERSION" "refs/tags/$MAJOR" "refs/tags/$MAJOR^{}")
    if awk -v ref="refs/tags/$VERSION" '$2 == ref { found = 1 } END { exit !found }' <<<"$REMOTE"; then
      echo "$VERSION already exists on origin" >&2
      exit 1
    fi
    OLD_MAJOR=$(awk -v ref="refs/tags/$MAJOR" '$2 == ref { print $1 }' <<<"$REMOTE")
    OLD_COMMIT=$(awk -v ref="refs/tags/$MAJOR" '$2 == ref { c = $1 } $2 == ref "^{}" { p = $1 } END { print (p == "" ? c : p) }' <<<"$REMOTE")
    git fetch --no-tags origin refs/heads/main
    git merge-base --is-ancestor "$MERGE_SHA" FETCH_HEAD
    if [ -n "$OLD_MAJOR" ] && ! git merge-base --is-ancestor "$OLD_COMMIT" "$MERGE_SHA"; then
      echo "could not confirm that $MAJOR on origin is an ancestor of $MERGE_SHA" >&2
      exit 1
    fi
    git push --atomic --no-follow-tags --force-with-lease="refs/tags/$MAJOR:$OLD_MAJOR" origin "$MERGE_SHA^{commit}:refs/tags/$VERSION" "$MERGE_SHA^{commit}:refs/tags/$MAJOR"
  )
  ```
- **Consumer bumps:** `@vX` consumers receive fixes when the moving tag is updated; monitor their next CI/release runs after each template release. Patch-pinned consumers (`@vX.Y.Z`) need a PR that changes the workflow ref and records the smoke test performed.
- **Dependabot:** keep the `github-actions` ecosystem enabled in this repo and in consumers:
  ```yaml
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule: { interval: "weekly" }
  ```
  Language ecosystems (`gomod`, `npm`, `pip`, `cargo`) remain consumer-specific. The template file keeps them commented so each repo opts into the ecosystems it actually uses.
- **Phase 0 standards** (locked in): action major-pinning, `golangci-lint` pinned, race detection required (`-race -shuffle=on`), strict deadcode findings, `:edge` Docker tag NOT published (artifacts only), `BUILD_TIME` from `date -u`, `provenance: false` and `sbom: false` (opt-in only).
- **Action-pinning exceptions:** major-pinning is the default. Some upstream actions don't publish a moving major tag - for those, pin to the most specific tag they publish:
  - `ludeeus/action-shellcheck` - patch tag (e.g. `@2.0.0`); upstream has no `@v2`/`@2`.
  - `aquasecurity/trivy-action` - release tag (e.g. `@0.36.0`); upstream uses `0.x.0` schema, no major tag.
- **Drift before templating:** new copy-paste templates only after audiologger-style hand-alignment proves the shape on at least two consumers. Don't template a shape that hasn't stabilized.

## Troubleshooting

| Problem | Solution |
|---------|----------|
| Hadolint can't find Dockerfile | Set `dockerfile` on the Hadolint step, or remove the step if there is none |
| Security scan fails | Dockerfile must be buildable |
| Compose warning about an unset variable | No action needed if it may be empty; a required variable or `env_file` must exist |
| Shell workflow doesn't run | Only triggers on `.sh` changes |
| Reusable workflow can't see secrets | `workflow_call` only forwards `GITHUB_TOKEN`; declare other secrets explicitly |
