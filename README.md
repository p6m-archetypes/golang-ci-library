# golang-ci-library

Baseline `main`. All implementation lives on the long-running `dev` branch and lands
here via a reviewed pull request (SOC 2 change management).

## Proofs

The rules the rendered workflows follow are specified in
[docs/design/workflows.md](docs/design/workflows.md), one claim per rule. The Prova proofs in
[proofs/](proofs/) render this library and check each claim: the files rendered, the triggers,
permissions and jobs, the actions each job calls and the inputs it passes them, actionlint with
shellcheck, the platform matrix, the multi-arch manifest step and the release and promotion wiring.
Run `prova` from the repository root; the Proofs workflow runs the same suite on every pull request.
