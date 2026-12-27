@AGENTS.md

## Quick Commands

- Evaluate package drvPath (after `git add` on new files):
  `nix eval --raw .#packages.<system>.<pkg>.drvPath`
- Build & run `installCheckPhase` on current arch:
  `nix build -L --no-link .#packages.<system>.<pkg>`
- Validate shell / Python scripts before pushing:
  `bash -n scripts/*.sh && python3 -m py_compile scripts/*.py`
- Recompute ArmadaOS-Freedom / Armada sparse slice hashes:
  `python3 scripts/compute-slice-hashes.py pkgs/armada-freedom/sources.json --write`
