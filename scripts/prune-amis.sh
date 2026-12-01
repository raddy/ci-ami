#!/usr/bin/env bash
# Deregister old ci-runner-x86_64 AMIs and delete their EBS snapshots, keeping at least KEEP newest available
# images and skipping any AMI still referenced by an active or stopped EC2 instance.
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: prune-amis.sh <region> <profile> <keep>=2+ <dry_run:0|1>" >&2
  exit 2
fi

REGION="$1"
PROFILE="$2"
KEEP="$3"
DRY_RUN="$4"

[[ "$DRY_RUN" == "0" || "$DRY_RUN" == "1" ]] || { echo "prune-amis: DRY_RUN must be 0 or 1 (got: $DRY_RUN)" >&2; exit 2; }
[[ "$KEEP" =~ ^[1-9][0-9]*$ ]] && (( KEEP >= 2 )) || { echo "prune-amis: KEEP must be an integer >= 2 (got: $KEEP)" >&2; exit 2; }

AWS=(aws --region "$REGION" --profile "$PROFILE" ec2)

images="$("${AWS[@]}" describe-images \
  --owners self \
  --filters Name=tag:image_family,Values=ci-runner-x86_64 Name=state,Values=available \
  --output json)"

sorted="$(jq -c '.Images | sort_by(.CreationDate) | reverse' <<<"$images")"
total="$(jq 'length' <<<"$sorted")"
candidates="$(jq -c --argjson k "$KEEP" '.[$k:]' <<<"$sorted")"
cand_count="$(jq 'length' <<<"$candidates")"

echo "prune-amis: found $total available ci-runner-x86_64 AMI(s); keeping newest $KEEP ($cand_count candidate(s))"
if [ "$cand_count" -eq 0 ]; then
  exit 0
fi

cand_csv="$(jq -r 'map(.ImageId) | join(",")' <<<"$candidates")"
in_use="$("${AWS[@]}" describe-instances \
  --filters "Name=image-id,Values=$cand_csv" "Name=instance-state-name,Values=pending,running,shutting-down,stopping,stopped" \
  --query 'Reservations[].Instances[].ImageId' \
  --output json)"

while IFS= read -r img; do
  ami_id="$(jq -r '.ImageId' <<<"$img")"
  ami_name="$(jq -r '.Name // ""' <<<"$img")"
  if jq -e --arg id "$ami_id" 'index($id) != null' <<<"$in_use" >/dev/null; then
    echo "prune-amis: skip $ami_id ($ami_name): referenced by an instance"
    continue
  fi

  mapfile -t snaps < <(jq -r '(.BlockDeviceMappings // [])[] | .Ebs.SnapshotId? // empty' <<<"$img")
  if [ "$DRY_RUN" = "1" ]; then
    echo "prune-amis: [dry-run] deregister $ami_id ($ami_name); delete snapshots: ${snaps[*]:-(none)}"
    continue
  fi

  echo "prune-amis: deregister $ami_id ($ami_name)"
  "${AWS[@]}" deregister-image --image-id "$ami_id"
  for snap in "${snaps[@]}"; do
    echo "prune-amis: delete snapshot $snap"
    "${AWS[@]}" delete-snapshot --snapshot-id "$snap"
  done
done < <(jq -c '.[]' <<<"$candidates")
