#!/usr/bin/env bash

# ==========================================
# Oracle ARM Free Tier Auto Retry Script
# ==========================================

# Exit cleanly on Ctrl+C
trap "echo ''; echo 'Stopped by user.'; exit 0" INT

# Per-instance resource policy. Values may be reduced through the environment,
# but this launcher must not request more than 2 OCPUs or 12 GB of memory.
MAX_OCPUS=2
MAX_MEMORY_GB=12
OCPUS="${OCPUS:-2}"
MEMORY="${MEMORY:-12}"
PROFILE="${PROFILE:-DEFAULT}"
DISPLAY_NAME="${DISPLAY_NAME:-free-arm}"
SSH_PUBLIC_KEY_FILE="${SSH_PUBLIC_KEY_FILE:-$HOME/.ssh/id_rsa.pub}"
ASSIGN_PUBLIC_IP="${ASSIGN_PUBLIC_IP:-true}"
SLEEP_SECONDS="${SLEEP_SECONDS:-120}"
RATE_LIMIT_SLEEP_SECONDS="${RATE_LIMIT_SLEEP_SECONDS:-300}"
SHAPE_CONFIG_FILE="${SHAPE_CONFIG_FILE:-shape.json}"
DRY_RUN="${DRY_RUN:-false}"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "$1 is not installed or not in PATH."
}

require_resource_limit() {
  value="$1"
  maximum="$2"
  label="$3"

  awk -v value="$value" -v maximum="$maximum" '
    BEGIN { exit !(value ~ /^[0-9]+([.][0-9]+)?$/ && value > 0 && value <= maximum) }
  ' || fail "$label must be a positive number no greater than $maximum."
}

oci_cli() {
  oci --profile "$PROFILE" "$@"
}

get_config_value() {
  awk -F= -v key="$1" '
    $0 == "[" profile "]" { in_profile=1; next }
    /^\[/ { in_profile=0 }
    in_profile && $1 == key { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit }
  ' profile="$PROFILE" "$HOME/.oci/config"
}

require_command oci
[ -f "$HOME/.oci/config" ] || fail "Missing $HOME/.oci/config. Run: oci setup config"
[ -f "$SSH_PUBLIC_KEY_FILE" ] || fail "Missing SSH public key: $SSH_PUBLIC_KEY_FILE"
require_resource_limit "$OCPUS" "$MAX_OCPUS" "OCPUS"
require_resource_limit "$MEMORY" "$MAX_MEMORY_GB" "MEMORY"

# Use the tenancy as the default compartment unless COMPARTMENT_ID is supplied.
COMPARTMENT_ID="${COMPARTMENT_ID:-$(get_config_value tenancy)}"
[ -n "$COMPARTMENT_ID" ] || fail "Could not read tenancy from profile $PROFILE in $HOME/.oci/config."

if [ -z "${SUBNET_ID:-}" ]; then
  if [ "$ASSIGN_PUBLIC_IP" = "true" ]; then
    # Pick a subnet that can receive a public IP. Selecting data[0] can choose a
    # private subnet and make instance launch fail while creating the primary VNIC.
    SUBNET_ID=$(oci_cli network subnet list \
      --compartment-id "$COMPARTMENT_ID" \
      --all \
      --query 'data[?"prohibit-public-ip-on-vnic"==`false`]|[0].id' \
      --raw-output)
  else
    SUBNET_ID=$(oci_cli network subnet list \
      --compartment-id "$COMPARTMENT_ID" \
      --all \
      --query 'data[0].id' \
      --raw-output)
  fi
fi

[ -n "$SUBNET_ID" ] && [ "$SUBNET_ID" != "null" ] || fail "No usable subnet found in compartment $COMPARTMENT_ID."

SUBNET_BLOCKS_PUBLIC_IP=$(oci_cli network subnet get \
  --subnet-id "$SUBNET_ID" \
  --query 'data."prohibit-public-ip-on-vnic"' \
  --raw-output)

if [ "$ASSIGN_PUBLIC_IP" = "true" ] && [ "$SUBNET_BLOCKS_PUBLIC_IP" = "true" ]; then
  fail "SUBNET_ID points to a private subnet. Use a public subnet or run with ASSIGN_PUBLIC_IP=false."
fi

# Get latest Ubuntu ARM image
IMAGE_ID="${IMAGE_ID:-$(oci_cli compute image list \
  --compartment-id "$COMPARTMENT_ID" \
  --operating-system "Canonical Ubuntu" \
  --operating-system-version "22.04" \
  --shape VM.Standard.A1.Flex \
  --all \
  --sort-by TIMECREATED \
  --sort-order DESC \
  --query 'data[0].id' \
  --raw-output)}"

[ -n "$IMAGE_ID" ] && [ "$IMAGE_ID" != "null" ] || fail "Could not find a Canonical Ubuntu 22.04 ARM image."

# Get first Availability Domain
AD="${AD:-$(oci_cli iam availability-domain list \
  --compartment-id "$COMPARTMENT_ID" \
  --query 'data[0].name' \
  --raw-output | tr -d '"')}"

[ -n "$AD" ] && [ "$AD" != "null" ] || fail "Could not find an availability domain."

# Create shape config JSON file
printf '{"ocpus":%s,"memoryInGBs":%s}\n' "$OCPUS" "$MEMORY" > "$SHAPE_CONFIG_FILE"

# Debug info
echo "=========================="
echo "PROFILE=$PROFILE"
echo "COMPARTMENT_ID=$COMPARTMENT_ID"
echo "SUBNET_ID=$SUBNET_ID"
echo "SUBNET_BLOCKS_PUBLIC_IP=$SUBNET_BLOCKS_PUBLIC_IP"
echo "IMAGE_ID=$IMAGE_ID"
echo "AD=$AD"
echo "OCPUS=$OCPUS"
echo "MEMORY=$MEMORY"
echo "ASSIGN_PUBLIC_IP=$ASSIGN_PUBLIC_IP"
echo "SSH_PUBLIC_KEY_FILE=$SSH_PUBLIC_KEY_FILE"
echo "DRY_RUN=$DRY_RUN"
echo "=========================="

# Retry forever
while true; do
  echo ""
  echo "[$(date)] Trying ARM instance..."

  echo ""
  echo "Executing command:"
  echo "oci compute instance launch \\"
  echo "  --compartment-id \"$COMPARTMENT_ID\" \\"
  echo "  --availability-domain \"$AD\" \\"
  echo "  --shape \"VM.Standard.A1.Flex\" \\"
  echo "  --shape-config file://$SHAPE_CONFIG_FILE \\"
  echo "  --subnet-id \"$SUBNET_ID\" \\"
  echo "  --image-id \"$IMAGE_ID\" \\"
  echo "  --assign-public-ip \"$ASSIGN_PUBLIC_IP\" \\"
  echo "  --display-name \"$DISPLAY_NAME\" \\"
  echo "  --ssh-authorized-keys-file \"$SSH_PUBLIC_KEY_FILE\" \\"
  echo "  --max-retries 0"
  echo ""

  if [ "$DRY_RUN" = "true" ]; then
    echo "DRY_RUN=true, so no instance was launched."
    exit 0
  fi

  OUTPUT=$(oci_cli compute instance launch \
    --compartment-id "$COMPARTMENT_ID" \
    --availability-domain "$AD" \
    --shape "VM.Standard.A1.Flex" \
    --shape-config "file://$SHAPE_CONFIG_FILE" \
    --subnet-id "$SUBNET_ID" \
    --image-id "$IMAGE_ID" \
    --assign-public-ip "$ASSIGN_PUBLIC_IP" \
    --display-name "$DISPLAY_NAME" \
    --ssh-authorized-keys-file "$SSH_PUBLIC_KEY_FILE" \
    --max-retries 0 2>&1)

  EXIT_CODE=$?

  echo "$OUTPUT"

  echo ""
  echo "EXIT_CODE=$EXIT_CODE"

  if [ $EXIT_CODE -eq 0 ]; then
    echo ""
    echo "SUCCESS! ARM instance created."
    break
  fi

  if echo "$OUTPUT" | grep -Eq "InvalidParameter|NotAuthorizedOrNotFound|LimitExceeded|Authorization failed"; then
    echo ""
    echo "OCI returned a non-retryable setup or quota error. Fix the message above, then run this script again."
    exit "$EXIT_CODE"
  fi

  # Handle OCI rate limiting
  if echo "$OUTPUT" | grep -q "TooManyRequests"; then
    SLEEP="$RATE_LIMIT_SLEEP_SECONDS"
    echo ""
    echo "Rate limited by OCI. Retry in ${SLEEP}s..."
  else
    SLEEP="$SLEEP_SECONDS"
    echo ""
    echo "Retry in ${SLEEP}s..."
  fi

  sleep $SLEEP
done
