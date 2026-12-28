# go-build

Builds Go binaries for one or more target architectures in a single job and persists them to the workspace.

**How it works:**
- Runs [`go-test`](go-test.md) (with optional `pre_test_target` and `test_target`), including its [`gosec` scan](go-test.md#security-scanning-with-gosec).
- Loops over each entry in `architectures` and runs `go build` cross-compiled for that GOOS/GOARCH.
- Each binary is named `<binary>-<GOOS>-<GOARCH>`. For `linux/amd64` (when included), a copy is also written to `<binary>` for backward compatibility.
- The resolved architecture list is written to `.platforms` in the workspace so `push-to-registries` can auto-derive `--platform`.

## Parameters

- `binary`: Name of the output binary (required).
- `architectures`: Comma-separated list of target architectures (e.g., `"linux/amd64,linux/arm64"`). Default: `"linux/amd64,linux/arm64"`.
- `path`: Path to the Go package to build (default: `"."`).
- `pre_test_target`: Makefile target to run before tests/lints (optional).
- `tags`: Additional Go build tags (optional).
- `test_target`: Makefile target to run for tests (optional).
- `build_concurrency`: Maximum number of architectures to compile concurrently. `"1"` (default) builds sequentially; `"auto"` uses the executor's CPUs (its cgroup CPU quota where one is set); an integer caps it. See [Build speed and concurrency](#build-speed-and-concurrency).
- `resource_class`: CircleCI resource class for the job.
- `clone_depth`: Commits to keep in local git history after checkout (default: `1`, i.e. CircleCI's default shallow clone). Use `0` for full history. Greater than `1` deepens to that many commits. Set to `0` when build steps rely on `git log` / `git rev-list` (e.g. `go generate` embedding the commit SHA of the last change to a template).
- `prune_build_cache`: Save only the Go build cache entries that the job used (default: `false`). See [Pruning the build cache](#pruning-the-build-cache).
- `sign`: Sign each produced binary with cosign keyless OIDC (default: `true`). Public repos only — private repos are skipped at runtime. See [Signing](#signing).

## Example usage

### Multi-arch (default)

```yaml
version: 2.1
orbs:
  architect: giantswarm/architect@x.y.z
workflows:
  build:
    jobs:
      - architect/go-build:
          binary: myapp
      - architect/push-to-registries:
          requires: [architect/go-build]
```

`architectures` defaults to `linux/amd64,linux/arm64`, so the default invocation builds both binaries in a single job. Tests run once (not per arch), CircleCI startup overhead is paid once, and `push-to-registries` auto-derives `--platform` from the `.platforms` file written to the workspace.

### Restricting to a single architecture

Set `architectures` explicitly when you only need one target:

```yaml
- architect/go-build:
    binary: myapp
    architectures: "linux/amd64"
```

Dockerfile (any arch list):
```dockerfile
FROM gcr.io/distroless/static:nonroot
ARG TARGETARCH
COPY myapp-linux-${TARGETARCH} /myapp
ENTRYPOINT ["/myapp"]
```

## Dockerfile contract

`go-build` writes binaries named `<binary>-<GOOS>-<GOARCH>` (e.g. `myapp-linux-amd64`, `myapp-linux-arm64`) to the workspace. The Dockerfile that ships those binaries must select on `TARGETARCH`:

```dockerfile
FROM gcr.io/distroless/static:nonroot
ARG TARGETARCH
COPY myapp-linux-${TARGETARCH} /myapp
ENTRYPOINT ["/myapp"]
```

A Dockerfile that does `COPY myapp myapp` (no per-arch selector) will silently ship the same binary for both architectures and the arm64 variant will crash with `exec format error` on arm64 hosts.

See [`push-to-registries`](./push-to-registries.md) for the full Dockerfile contract, including the compile-in-Dockerfile pattern (`--platform=$BUILDPLATFORM` builder).

## Build speed and concurrency

The job persists two caches across runs: the Go module cache (`/go/pkg/mod`),
keyed on `go.sum`, and the Go build cache (`GOCACHE`), keyed on the Go version
and `go.sum`. The Go version is the executor's `go version` plus the `go` and
`toolchain` lines of `go.mod`. The build cache holds compiled stdlib and
dependency objects for every GOOS/GOARCH, which are the bulk of build time;
keying on `go.sum` keeps one cache object per dependency set rather than one per
commit. A `go.sum` change restores the latest cache of the same Go version, so
only the changed dependencies and the repo's own packages recompile. A Go
version change starts cold.

Cross-compiling each architecture is independent work. `build_concurrency`
controls how many run at once:

- `"1"` (default): sequential, one `go build` at a time. A single `go build`
  already saturates both cores of a `medium` executor (2 vCPU), so on `medium`
  parallelism buys little and risks OOM.
- `"auto"` or an integer `> 1`: compile that many architectures concurrently.
  Worth it only with spare CPU and RAM, i.e. a larger `resource_class`.

Each build of a wave is given `-p` the executor's CPUs divided by
`build_concurrency`, at least 1, so the whole wave runs about as many compile
processes as the executor has CPUs. `go build` otherwise defaults `-p` to
`GOMAXPROCS` and a wave of four starts four times that many compilers. That is
invisible while the build cache answers, because almost nothing is compiled, and
it exhausts the executor on the first cold run: one cold cross-compile of a
mid-sized binary peaks at about 700 MiB at `-p 1` and about 1.4 GiB at `-p 12`.

The executor's CPUs are its cgroup CPU quota, rounded up (`cpu.max` on cgroup v2,
`cpu.cfs_quota_us` / `cpu.cfs_period_us` on v1), and `nproc` only where no quota
is lower. In a Docker executor `nproc` counts the host's CPUs, not the resource
class's: 36 on a `medium` executor whose quota is 4. The step `Resolve the
compile parallelism` prints what it chose, there `Compiling 1 architecture(s) at
a time, -p 4 each (4 CPU(s), from the cgroup CPU quota).`

For three or more architectures, set `resource_class: large` (4 vCPU) or
`xlarge` (8 vCPU) and `build_concurrency` to roughly the vCPU count. CircleCI
Docker credit rates scale with the class (medium 10/min, large 20/min, xlarge
40/min), so a larger class that finishes proportionally faster is often cheaper
as well as quicker: a 10-minute `medium` build (100 credits) that drops to 4
minutes on `large` costs 80 credits.

```yaml
- architect/go-build:
    binary: myapp
    architectures: "linux/amd64,linux/arm64,darwin/amd64,darwin/arm64"
    resource_class: large
    build_concurrency: "4"
```

### Pruning the build cache

After a `go.sum` change the job restores the latest cache and saves all of it
under the new key, together with what it compiled. Go itself deletes only the
entries that no `go` command used for about 5 days: it does this at the end
of a `go` command, at most once a day. So the archive also holds what earlier
jobs used in the last 5 days, with another `go.sum` or on another branch. That is
more than one job needs, and it takes longer to restore and to save.

`prune_build_cache: true` saves only what the job used. After the restore, the
job gives all build cache entries a time of 2 days ago. Go gives the current time
to each entry that it uses. Before the save, the job deletes the entries that
still have the old time, and prints how many it deleted and kept, and the size of
the cache before and after. The cache keys and the module cache do not change.

```yaml
- architect/go-build:
    binary: myapp
    prune_build_cache: true
```

A job that restores the cache of its own key (the same `go.sum` and Go version)
does neither step, because CircleCI writes each key one time and skips the save.
So a job that always gets such an exact hit, because another job saves first,
does not pay for the two scans of the cache. To find an exact hit, the job
compares `go.sum` and the Go version with a fingerprint that the job that saved
the archive wrote to `architect-cache-fingerprint.txt` in the build cache folder.
An archive that was saved without the option has no fingerprint, or an old one,
and does not count as an exact hit.

After an exact hit the job also writes the current time to `trim.txt` in the build
cache folder, where Go keeps the time of its last cleanup, so that Go does not
clean up during the job. The restored files have the times they had at the save
(observed in CircleCI jobs), and a key gets no new archive while the old one
exists. When the archive is older than about 5 days, an early `go` command of the
job would otherwise delete the entries that it did not use, and the next steps
would compile them again. This would occur in each job until `go.sum` changes or
the archive expires.

The limit: the archive then has only what the job that saved it used. `go-build`
and `go-test` jobs with the same Go version and `go.sum` share one cache key, and
the first job that saves a key wins, because CircleCI does not overwrite a cache.
If that job does less work than another one (fewer architectures, other build
tags, tests only), the other job compiles the rest again in each run until
`go.sum` changes. So the jobs that share the key must do the same work, or only
one of them must save: the one whose work includes the work of the others. Both
jobs always try to save, so make the others require that job; it then saves
first. A `go-build` job runs all `go-test` steps, so with the same `path`,
`pre_test_target` and `test_target` its work includes that of a `go-test` job.

Set the option on all jobs that share the key. A job without it that saves first
saves all that it restored, also what this `go.sum` does not need.

## Signing

`sign: true` (default) signs each `<binary>-<GOOS>-<GOARCH>` with cosign
keyless OIDC and writes a sibling `<binary>-<GOOS>-<GOARCH>.bundle`
Sigstore bundle. The bundle is verified immediately with
`cosign verify-blob` before the job exits. Bundles are persisted alongside
the binaries via the existing workspace glob.

Skipped at runtime when the source repo is private — signing would
publish digest + timestamp metadata to the public Rekor transparency log.

To upload signed binaries (and their `.bundle` siblings) to a GitHub
Release, follow `go-build` with the `upload-release-assets` job.

See [Cosign signing](../cosign-signing.md) for the verification command
and the end-to-end identity model.
