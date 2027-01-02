# go-build

Builds Go binaries for one or more target architectures in a single job and persists them to the workspace.

**How it works:**
- Runs [`go-test`](go-test.md) (with optional `pre_test_target` and `test_target`), including its [`gosec` scan](go-test.md#security-scanning-with-gosec). A job whose checks already passed [can skip most of it](#skipping-checks-that-already-passed).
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
- `skip_checks_file`: Path of a file that lets the job build without the tests and checks that already passed (default: empty, all checks run). See [Skipping checks that already passed](#skipping-checks-that-already-passed).
- `build_concurrency`: Maximum number of architectures to compile concurrently. `"1"` (default) builds sequentially; `"auto"` uses the executor's CPUs (its cgroup CPU quota where one is set); an integer caps it. See [Build speed and concurrency](#build-speed-and-concurrency).
- `resource_class`: CircleCI resource class for the job.
- `clone_depth`: Commits to keep in local git history after checkout (default: `1`, i.e. CircleCI's default shallow clone). Use `0` for full history. Greater than `1` deepens to that many commits. Set to `0` when build steps rely on `git log` / `git rev-list` (e.g. `go generate` embedding the commit SHA of the last change to a template).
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

## Skipping checks that already passed

A release tag often has the same files as a commit whose checks already passed.
With `skip_checks_file`, the job can then build without a second run of these
checks. The job decides this at run time, from a file that an earlier step of the
same job writes.

```yaml
- architect/go-build:
    binary: myapp
    skip_checks_file: /tmp/checks-passed
    pre-steps:
      - run:
          name: Allow the build without checks
          # Replace this condition with your own proof that the checks passed.
          command: |
            if my-proof-that-the-checks-passed; then
              echo "${CIRCLE_WORKFLOW_JOB_ID}" > /tmp/checks-passed
            fi
```

The contract of the file:

- The first word is the id of the running job, `CIRCLE_WORKFLOW_JOB_ID`. The job
  ignores the words after it, so the file can also say which files were tested.
- In each other case all checks run: no file, an empty file, the id of another
  job, no job id, or a file that the job cannot read. The file alone is not
  sufficient, because a cache or a workspace can bring a copy from another job.
- Use an absolute path outside the working directory. A pre-step runs before the
  checkout, and a new file in the working directory gives the binary a `+dirty`
  version.
- The job does not verify that the checks passed. The step that writes the file
  is responsible for that.

Skipped (each step prints a line that says so):

- the check that `go.mod` and `go.sum` are tidy
- the check for non-ASCII file names
- `goimports` and `gofmt`
- the unit tests (`test_target` or `go test`)
- `gosec`

Always run:

- `pre_test_target`
- the step that writes `.ldflags`, so the binaries get the same link flags
- the [`nancy` vulnerability scan](go-test.md#dependency-scanning-with-nancy),
  because a new vulnerability can become known after the checks passed
- the build, the signing, and the workspace and cache steps

Limits:

- The build must not need files that `test_target` writes or changes. Generate code
  in `pre_test_target` instead. This does not work for link flags: the job writes
  `.ldflags` after `pre_test_target`. Do not use `skip_checks_file` when the build
  needs flags that `test_target` adds to `.ldflags`.
- The vulnerability scan can still fail the job.
- The job can save caches without the test parts. CircleCI writes each cache key
  one time. When this job is the first one that saves the key of its `go.sum`, the
  Go build cache has no new compiled test code, and the module cache can miss
  modules that only the tests need. Later jobs with the same key then compile and
  download these again, until `go.sum` changes or the cache expires.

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
