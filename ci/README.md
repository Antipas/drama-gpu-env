`github-actions-ci.yml` is the CI workflow (bash -n + pytest).
It lives here because the token used to publish this repo has no `workflow` scope.
To enable it, move it to `.github/workflows/ci.yml` from the GitHub web UI or with a token that has `workflow` scope.
