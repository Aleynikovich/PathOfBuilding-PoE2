# This fork

Personal fork of [PathOfBuildingCommunity/PathOfBuilding-PoE2](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2).

## Branches

- `main`: the working branch, upstream plus this fork's changes. Default branch.
- `dev`: an exact mirror of upstream `dev`. Never commit to it.

## Staying in sync

`.github/workflows/fork-sync.yml` runs nightly (or by hand from the Actions tab):

1. Mirrors upstream `dev` into `dev`.
2. Merges it into a `sync/upstream` branch and runs the tests.
3. If they pass, fast-forwards `main`. If the merge conflicts or the tests fail,
   `main` is left alone and an issue titled "Upstream sync needs attention" is opened.

Manual sync:

```
git fetch upstream
git checkout main
git merge upstream/dev
git push origin main
```

Local remotes: `origin` is this fork, `upstream` is the community repo (fetch only).

## Keeping merges painless

- Put new features in new files and folders (for example `src/Ext/`); upstream never touches them.
- Keep edits to upstream files to small hooks, and don't reformat upstream code.
- Leave `manifest.xml` alone: running from a clone is dev mode and never self-updates,
  so the manifest only matters for installers.
