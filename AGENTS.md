<!-- BEGIN devctl-managed: edits in this block are overwritten -->
<!-- markdownlint-disable-file MD041 -->

## Giant Swarm conventions

devctl maintains this block from [its template][devctl-agents-block] and
overwrites changes to it. Instructions for this repository go in the section
below. Where they differ from this block, they take precedence.

[devctl-agents-block]: https://github.com/giantswarm/devctl/blob/main/pkg/gen/input/llm/internal/file/agents_block.md.template

- Never put customer names or other customer information in code, commit
  messages, issues or pull requests. Most Giant Swarm repositories are public,
  and private ones are kept ready to become public.
- Giant Swarm's style guides are in <https://github.com/giantswarm/fmt>, one
  directory per topic (go, helm, kubernetes, prometheus, …). Read the relevant
  guide before you write or review that kind of code.
- Use conventional commits for commit messages and pull request titles.
- If `.github/workflows/zz_generated.auto_release.yaml` exists, GitHub Releases
  are written from pull request titles: do not edit CHANGELOG.md. Otherwise,
  add your change to CHANGELOG.md as described in
  <https://github.com/giantswarm/fmt/blob/main/releases/changelog.md>.
- If `.pre-commit-config.yaml` exists, run
  `pre-commit run --files <changed files>` before committing; not every clone
  has the hooks installed.
- Do not add linters, formatters or other tooling unless asked; use what the
  repository already has.
- Put documentation in `docs/` rather than growing README.md, which gives an
  overview and links into `docs/`. When a change affects documented behaviour,
  update the documentation in the same pull request.
- If the skills of the `giantswarm/claude-code` plugin marketplace are not
  available to you and the user works at Giant Swarm, tell them once that
  they can install the `gs-base` and `gs-dev`
  plugins from it.

<!-- END devctl-managed -->

This file provides guidance to AI agents working with code in this repository.

## What this repo is

`architect-orb` is a [CircleCI orb](https://circleci.com/developer/orbs/orb/giantswarm/architect) that
provides reusable CI/CD jobs and commands for Giant Swarm projects. It builds, tests, and publishes Go
binaries, Docker images, and Helm charts to Giant Swarm's image and chart registries.

## Development workflow

The orb is developed by pushing branches and testing against CircleCI. The one local test is
`bats src/tests` ([bats-core](https://github.com/bats-core/bats-core), with `git`, `go`, `gitsemver` and `scanelf` on the
path): it exercises the scripts under `src/scripts/` that commands include. The orb's own pipeline runs it
in the architect executor before publishing.

**Testing changes**: Each branch push publishes the dev orb under three tags: `dev:<branch-name>`,
`dev:<full-commit-sha>`, and `dev:alpha` (latest dev publish of any branch). Reference the branch-name
tag in a consuming repo's `.circleci/config.yml` — it always points at the latest push of the branch:

```yaml
orbs:
  architect: giantswarm/architect@dev:my-branch-name
```

Use the commit-SHA tag instead when a run must be pinned to an exact revision. Dev versions are mutable
and auto-deleted after 90 days.

**CI pipeline** (`.circleci/config.yml`):

1. `orb-tools/lint` — validates YAML structure
2. `orb-tools/pack` — assembles `src/` into a single packed orb, inlining `<<include(scripts/...)>>`
3. `bats/run` — runs `src/tests/*.bats` against `src/scripts/` in the architect executor
4. `executors-agree` — runs `.circleci/executors-agree.sh`: the architect and app-build-suite executor images
   of `src/executors` must compute the same `gitsemver get` for one dev commit, since the first tags the image
   and the second stamps the chart that references it
5. `orb-tools/publish` — publishes as dev version (branches) or production (tags matching `v\d+\.\d+\.\d+`)

## Source structure

```
src/
  @orb.yml          # Orb description only (no jobs/commands declared here)
  commands/         # Reusable steps (one YAML file per command)
  jobs/             # Job definitions (compose commands; no `run:` steps directly)
  executors/        # Executor definitions
  scripts/          # Shell scripts a command's step includes (`command: <<include(scripts/x.sh)>>`);
                    # parameters reach them as PARAM_* environment variables set on the step
  tests/            # bats tests of the scripts
docs/               # Job documentation (one .md per job)
```

The main executor (`src/executors/architect.yaml`) uses `gsoci.azurecr.io/giantswarm/architect:<version>`,
which bundles all required tools: `architect`, `gitsemver`, `helm`, `go`, `cosign`, `hadolint`, etc.

## Coding guidelines

- **Jobs call only commands** — no `run:` steps directly in `src/jobs/`. All logic lives in commands.
- **Step names are prefixed** with `architect/COMMAND_NAME:` and use imperative phrasing (e.g.,
  `architect/push-helm-package: Push chart archive to app catalog repo`).
- **Steps are small** — ideally a single binary call per step.
- **Conditional steps** use `when:` / `unless:` blocks. Multiline skipping (`[ condition ] && exit 0`) is
  acceptable when `when:`/`unless:` is awkward.
- **Inter-step state** is passed via files prefixed `.build_*`, scoped to a single command, and cleaned up in
  a final cleanup step.
- **Version stamping** uses `gitsemver version` (not `architect project version`). This is the canonical way
  to get the current build version.
- The pull request title is the release note. Do not edit `CHANGELOG.md`.

## Versioning and signing (v9+)

- `gitsemver version` computes semver from git state for all artifacts.
- Cosign keyless OIDC signing is on by default for images, charts, and binaries on **public** repos. Private
  repos are skipped to avoid Rekor transparency log leakage.
- `push-to-registries` uses `docker buildx` exclusively (no single-arch path). Platform list comes from the
  `.platforms` workspace file written by `go-build`, or defaults to `linux/amd64,linux/arm64`.

## Registries

- Public images/charts: `gsoci.azurecr.io` (auth via `ACR_GSOCI_USERNAME`/`ACR_GSOCI_PASSWORD`)
- Private images/charts: `gsociprivate.azurecr.io` (auth via `ACR_GSOCIPRIVATE_*`)
- Visibility is auto-detected from the GitHub API unless `force-public: true` is set.

## Releases

Done by github automation. Do not create releases manually.
