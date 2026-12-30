# The rendered workflows

golang-ci-library renders the CI and release workflows every Go service archetype ships. A change
here reaches every service generated after the library's `v1` tag moves, so the rules below are
checked against a render of the library itself, before release.

Each normative sentence carries a `<!-- claim: id -->` anchor. A proof in [proofs/](../../proofs/)
names the claims it proves with `covers`, and CI fails when a claim has no passing proof or a proof
has no claim. The claims describe what the library renders today.

## What renders

<!-- claim: renders-two-workflows -->
The library renders exactly two files: `.github/workflows/build.yaml`, the one pipeline for pull
requests, merges to `main` and manual releases, and `.github/workflows/promote.yaml`, the manual
promotion of a release to an environment. The project name fills `IMAGE_NAME` and
`APPLICATION_NAME` in both, and no template marker survives the render.

## When they run

<!-- claim: build-triggers -->
`build.yaml` runs on a push to `main`, on every pull request, and on a manual dispatch, and on
nothing else. The dispatch takes one optional input, `version-level`, a choice of `patch`, `minor`
or `major` that defaults to `patch`. No trigger names a `dev` branch or a tag.

<!-- claim: promote-trigger -->
`promote.yaml` runs only on a manual dispatch, with two required inputs: `environment`, a choice
of `stg` or `prd`, and `tag`, the release tag to promote. Its one job, `promote`, runs in the
chosen GitHub environment.

## Permissions

<!-- claim: workflow-permissions -->
`build.yaml` grants its token exactly `contents: write` and `id-token: write`, and `promote.yaml`
exactly `contents: write`, both at the workflow level. No job sets permissions of its own.

## The jobs

<!-- claim: build-jobs -->
`build.yaml` has four jobs: `build`, `platforms`, `image`, which needs `build` and `platforms`, and
`publish`, which needs `build` and `image`. The `image` job runs once per entry of the matrix
`platforms` outputs, on that entry's runner, with `fail-fast` off. The release tail runs only on
`main`: the version cut, both registry logins, the image push, the digest export and upload, and
the whole `publish` job. A pull request builds every platform's image without pushing it.

## The actions they call

<!-- claim: actions-called -->
Each job calls these actions, in this order, and no others:

- `build`: `actions/checkout@v5` with `fetch-depth: 0`, `p6m-actions/golang-setup@v1`,
  `p6m-actions/golang-cut-tag@v1` with `version-level` from the dispatch input or `patch`, and
  `p6m-actions/golang-build@v1`. golang-cut-tag reads the next version from the latest git tag,
  which is why the checkout fetches the full history.
- `image`: `actions/checkout@v5`, `docker/setup-buildx-action@v4`, `docker/login-action@v4`,
  `docker/build-push-action@v7` and `actions/upload-artifact@v6`.
- `publish`: `actions/download-artifact@v7`, `docker/login-action@v4`,
  `ncipollo/release-action@v1` and `p6m-actions/platform-application-manifest-dispatch@v1`.
- `promote`: `p6m-actions/release-promote-to-environment@v1`.

`platforms` calls no action; it runs one script.

<!-- claim: actions-on-major-tags -->
Every `uses:` names an action by `owner/repo@vN`, a floating major-version tag. A branch, a minor
tag or a missing ref fails, so a generated service never rides an action's development branch.

<!-- claim: actions-resolve -->
Every action tag the workflows name exists, and an unauthenticated client can read it. A generated
service runs in an organization that holds no p6m credentials, so an action that resolves only with
ours is as broken as one with no tag.

<!-- claim: node24-majors -->
The GitHub-authored actions are on their Node 24 majors or later: `actions/checkout@v5`,
`actions/upload-artifact@v6` and `actions/download-artifact@v7`. A slip back to a Node 20 major
fails.

<!-- claim: inputs-match-actions -->
Every input a step passes in `with:` is one the action declares in its `action.yml` at the tag
the step pins, and every input the action marks required with no default is passed. An action that
renames or removes an input fails this check before a generated service's build does.

## Valid workflows

<!-- claim: actionlint-clean -->
Both rendered workflows pass actionlint, including its shellcheck pass over every `run:` script,
with one known finding: shellcheck's SC2086 note on the manifest step's unquoted `${SOURCES}`,
which splits the digest list into one argument per platform. Any other finding fails: a workflow
GitHub would reject, an expression that names an unknown context, or a second script that word
splits fails here instead of in a generated service's first run.

## The platform matrix

<!-- claim: native-platforms -->
The `platforms` job turns the organization variable `P6M_IMAGE_PLATFORMS`, by default
`linux/amd64,linux/arm64`, into the image matrix. `linux/amd64` builds on `ubuntu-latest` and
`linux/arm64` on `ubuntu-24.04-arm`, each on its native runner, and spaces in the variable are
ignored. A value that selects no known platform fails the job. No step sets up QEMU.

## The multi-arch manifest

<!-- claim: manifest-needs-every-digest -->
The `publish` job's `Assemble the multi-arch manifest` step makes one source per platform digest
file the image jobs uploaded, and fails before it creates a manifest when it can't read those
files. A missing digest never publishes a manifest with no platforms under the version tag.

## Release and promotion

<!-- claim: release-wiring -->
The image builds from `.platform/docker/prd/Dockerfile`. The `publish` job creates a GitHub release
named for the cut version, on the cut tag, with `digest.txt` attached, holding the manifest's
digest. It then dispatches that digest to the `dev` environment with `image-name` set to
`IMAGE_NAME` and `directory-name` set to `APPLICATION_NAME`. `promote.yaml` promotes the chosen tag
with the same two names, so a promotion updates the manifest directory the build populated.
