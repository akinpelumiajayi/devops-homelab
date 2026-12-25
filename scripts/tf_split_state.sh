#!/usr/bin/env bash
# One-time move of the kind lab's Terraform state from the old single root (terraform/)
# into the two stages (terraform/kind/cluster and terraform/kind/platform).
#
# Nothing in the cluster changes. The old state is copied into both stages, and each
# copy keeps only its own half: module.cluster in the cluster stage, everything else in
# the platform stage. The resource addresses are the same as before, so the next
# `make up` changes nothing in the cluster. The one planned update is the local edge
# chart's path (now ../../modules/...): same chart, same values, Helm revision 2.
# The old file is kept as terraform.tfstate.pre-split.
#
# make up runs this; it does nothing when there is no old state or the stages already
# have state of their own.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
old="$root/terraform/terraform.tfstate"
cluster="$root/terraform/kind/cluster/terraform.tfstate"
platform="$root/terraform/kind/platform/terraform.tfstate"

[[ -s "$old" ]] || exit 0
if [[ -e "$cluster" || -e "$platform" ]]; then
  echo "terraform/terraform.tfstate is left from before the split, but the stages already have state; not touching either." >&2
  echo "If the stages are current, move the old file away: mv $old $old.pre-split" >&2
  exit 0
fi
command -v jq >/dev/null || { echo "jq is needed to split the state" >&2; exit 1; }

echo "Splitting terraform/terraform.tfstate into the cluster and platform stages"
# Each half keeps the lineage and gets a higher serial, as Terraform would write it.
# Outputs are dropped; each stage recomputes its own on the next apply.
jq '.serial += 1 | .outputs = {} | .resources |= map(select((.module // "") | startswith("module.cluster")))' \
  "$old" > "$cluster"
jq '.serial += 1 | .outputs = {} | .resources |= map(select((.module // "") | startswith("module.cluster") | not))' \
  "$old" > "$platform"

echo "  cluster stage:  $(jq '.resources | length' "$cluster") resources"
echo "  platform stage: $(jq '.resources | length' "$platform") resources"
mv "$old" "$old.pre-split"
[[ -e "$old.backup" ]] && mv "$old.backup" "$old.backup.pre-split"

if [[ -f "$root/terraform/terraform.tfvars" ]]; then
  echo "Note: terraform/terraform.tfvars is no longer read. Move its settings into" >&2
  echo "terraform/kind/cluster/terraform.tfvars and terraform/kind/platform/terraform.tfvars" >&2
  echo "(see the .example file in each)." >&2
fi
