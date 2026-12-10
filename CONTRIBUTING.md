# Contributing

This repository is a template: one Pi agent in an OpenShell sandbox, with its
tool calls checked by Kei. Keep it small enough that someone can read all of
it before they run `./setup.sh`.

## Ground rules

- **No secrets anywhere.** No credential, token or model key goes into a file,
  an argument, a log or the terminal. `setup.sh` passes the runtime credential
  from `kei bot credential` straight into `openshell provider create`; keep
  it that way. `.setup/state` holds names and ids only.
- **Pin what the image installs.** Every tool in `images/agent/Containerfile`
  is pinned to a version and a checksum. A bump changes both.
- **Don't widen the sandbox casually.** `openshell/sandbox-policy.yaml` is the
  boundary (see `docs/security.md`). A change that opens a path, a host or a
  binary says why in the pull request.
- **`AGENTS.md` and `skill/` belong to the agent.** They are what Pi reads at
  start. Keep contributor guidance here, not there.
- **No internal references.** No ticket ids, internal doc names, personal
  paths or customer names in files, commits or pull requests.

## Making a change

1. Branch from `main`. Don't push to `main` directly.
2. Run the tests before you push:

   ```sh
   bash scripts/test/setup_test.sh
   (cd examples/strict-guard && npm ci && npm test && npx tsc --noEmit)
   ```

   CI runs the same two jobs on every pull request.
3. If you change `setup.sh`, add or update a case in
   `scripts/test/setup_test.sh`. The tests use stand-ins for `kei`,
   `openshell` and `podman`, so they run without either service.
4. Update the README or `docs/` in the same pull request when behavior
   changes.

## Pull requests

- One commit per pull request, with a conventional subject:
  `feat: ...`, `fix: ...`, `docs: ...`, `chore: ...`.
- Say what changed and how you tested it.
- Every path is covered by `.github/CODEOWNERS`, so a code owner reviews each
  change. Merge only after an approval and green CI.

## Releasing

A release is a tag. Push a `v*` tag from `main` and `release.yml` does the
rest: it builds the agent image for linux/amd64 and linux/arm64,
smoke-tests both, pushes them to `public.ecr.aws/o1a1k4g0/pi-agent`, and
attaches `IMAGE_DIGEST.txt` to the GitHub release.

```sh
git checkout main && git pull
git tag v0.1.0
git push origin v0.1.0
```

- Use `vX.Y.Z`. A `vX.Y.Z-rc.N` tag makes a pre-release; cut the final
  `vX.Y.Z` as its own tag, never by moving one.
- Tags are immutable: the release refuses a tag that is already published.
  To fix a release, cut a new tag.
- If a tag's run failed before it pushed, rerun it from Actions → release →
  Run workflow, with the tag.
- Consumers pull by the digest in `IMAGE_DIGEST.txt`, never by tag.

## License

MIT (see `LICENSE`). Don't add code or content that isn't MIT-compatible.
