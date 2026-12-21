#!/usr/bin/env bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Reproduces the verification every (arch, nixpkgs) pair in lib/media.nix was checked against
# before being committed: `pacman -Si` (and, for the one AUR-only name, the AUR RPC) for the Arch
# side; a force-evaluating `nix eval` for the nixpkgs side. This is the manual, human-readable
# half — experiments/validate-nixpkgs-names.nix is the machine-checkable half for the nixpkgs
# side alone (wire it into CI; this script is for re-running the FULL verification by hand after
# touching lib/media.nix, the way it was actually done to build this catalogue in the first
# place, against a CachyOS host's pacman and a pinned nixpkgs rev).
#
# The arch name lists verified below are derived at run time from lib/media.nix
# (partitioned by each entry's `aur` flag, default false), so this script cannot
# drift from the catalogue: re-running it after touching lib/media.nix always
# checks exactly the names the catalogue now declares.
#
# Usage: ./experiments/verify-package-names.sh [nixpkgs-rev]
#   Defaults to the nixpkgs rev that was pinned when this catalogue was built.
set -euo pipefail
rev="${1:-1d4e0f865d68258aada31e68e6d79c8c463f3b34}"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Derive the arch name lists from lib/media.nix by Nix evaluation (the same
# `import ../lib/media.nix { }` shape flake.nix exposes as `lib.catalogue`),
# partitioned by each entry's `aur` flag (default false when absent): official
# names are checked with `pacman -Si` below; AUR names, which pacman -Si cannot
# see at all, are checked against the AUR's own RPC instead.
if ! command -v jq >/dev/null 2>&1; then
  echo "error: jq is required to derive the package lists from lib/media.nix; install jq and re-run" >&2
  exit 1
fi
catalogue_lists="$(nix eval --json --impure --expr '
  let cat = import ./lib/media.nix { };
      all = builtins.concatLists (map builtins.attrValues
              [ cat.players cat.plugins cat.transcode cat.library ]);
  in {
    official = builtins.map (e: e.arch) (builtins.filter (e: !(e.aur or false)) all);
    aur      = builtins.map (e: e.arch) (builtins.filter (e: e.aur or false) all);
  }')" || {
  echo "error: failed to evaluate lib/media.nix while deriving the package lists; see the nix error above" >&2
  exit 1
}
if [[ -z "$catalogue_lists" ]] \
  || ! jq -e '(.official | type == "array") and (.aur | type == "array")' >/dev/null <<<"$catalogue_lists"; then
  echo "error: evaluating lib/media.nix produced no package lists; refusing to verify an empty list" >&2
  exit 1
fi
mapfile -t official_names < <(jq -r '.official[]' <<<"$catalogue_lists")
mapfile -t aur_names < <(jq -r '.aur[]' <<<"$catalogue_lists")
if [[ ${#official_names[@]} -eq 0 && ${#aur_names[@]} -eq 0 ]]; then
  echo "error: lib/media.nix produced no arch names; refusing to verify an empty list" >&2
  exit 1
fi

echo "== Arch official repos (pacman -Si) =="
official_status=0
for pkg in "${official_names[@]}"; do
  if pacman -Si "$pkg" >/dev/null 2>&1; then
    echo "OK   $pkg"
  else
    echo "MISS $pkg -- not in an official repo on this host; check whether lib/media.nix still marks it aur = false"
    official_status=1
  fi
done

echo
echo "== AUR-only names (aur.archlinux.org RPC v5 -- pacman -Si never sees these) =="
aur_status=0
for pkg in "${aur_names[@]}"; do
  if curl -sf "https://aur.archlinux.org/rpc/v5/info?arg[]=$pkg" | grep -q '"resultcount":1'; then
    echo "OK   $pkg (AUR)"
  else
    echo "MISS $pkg -- not found in the AUR either; lib/media.nix's arch name is wrong"
    aur_status=1
  fi
done

echo
echo "== nixpkgs, force-evaluated against rev $rev (delegates to validate-nixpkgs-names.nix) =="
result="$(nix-instantiate --eval --strict \
  --arg nixpkgs "(fetchTarball \"https://github.com/NixOS/nixpkgs/archive/${rev}.tar.gz\")" \
  experiments/validate-nixpkgs-names.nix)"
echo "$result"
nixpkgs_status=0
if [[ "$result" != *"missing = [ ]"* ]]; then
  nixpkgs_status=1
fi

echo
if [[ $official_status -eq 0 && $aur_status -eq 0 && $nixpkgs_status -eq 0 ]]; then
  echo "All names verified against real repositories."
else
  echo "One or more names failed verification -- see MISS/missing lines above." >&2
  exit 1
fi
