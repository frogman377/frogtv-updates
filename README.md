# FrogTV updates

This repository is the update channel for FrogTV boxes. A box fetches a signed list from here a few times a day and
installs newer versions of the FrogTV apps when nothing is playing.

- Channels as the box labels them: `stable` (every box, folder `prod/`), `beta` (testers, folder `test/`), `dev` (newest work first, folder `dev/`).
- The publish tool takes `--channel dev|beta|stable` and maps them to those folders.
- The folders `stable/` and `beta/` are copies of `prod/` and `dev/` for boxes whose updater is older than 0.1.5 (not the `beta` channel).
- `index.json` is the list of add-ons with their versions and SHA-256 checksums; `index.json.sig` is its signature.
  A box ignores any list that is not signed with the FrogTV key, and any file that does not match the list.
- `zips/` holds the add-on files.

The files here are written by `frogtv-publish.py`; do not edit them by hand, an edited list no longer matches its
signature and boxes will ignore it. Nothing about any box or its owner is stored here, and boxes send nothing but
plain download requests.
