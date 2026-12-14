# OCI ARM retry launcher

Oracle's Always Free ARM allowance — `VM.Standard.A1.Flex`, 2 OCPUs and 12 GB total (expressed as 1,500 OCPU hours and 9,000 GB hours per month) — is capacity-constrained in most regions. `oci compute instance launch` fails with `Out of host capacity` and there is no queue. This is a 200-line Bash loop that keeps trying until the instance exists: no Terraform, no SDK, no daemon.

It exists because the manual version of this job is a `while true` you paste from a forum thread, and that version usually gets three things wrong. This one doesn't.

## What it fixes

| Trap | What this script does |
|---|---|
| Asking for more than the free allowance | Caps `ocpus` at 2 and `memoryInGBs` at 12, validated before OCI is called. Lower values are allowed; higher are rejected locally. |
| OCI refuses `--assign-public-ip true` because the auto-selected subnet is private | Picks the first subnet whose `prohibit-public-ip-on-vnic` is `false`, then re-checks the subnet it is about to use. |
| Hammering the API during a rate-limit window | Distinct backoff for `TooManyRequests` (default 300s) vs. ordinary "no capacity" (default 120s). |
| Retrying errors that will never succeed | `InvalidParameter`, `NotAuthorizedOrNotFound`, `LimitExceeded` and `Authorization failed` abort immediately with the real message. |
| The OCI CLI silently retrying underneath your loop | Launches with `--max-retries 0`; the loop is the retry strategy. |

## Requirements

- [OCI CLI](https://docs.oracle.com/iaas/Content/API/SDKDocs/cliinstall.htm) — `brew install oci-cli`, or Oracle's installer script
- A configured profile — `oci setup config`, producing `~/.oci/config`
- An SSH public key (defaults to `~/.ssh/id_rsa.pub`)
- Bash 4+, `awk` — macOS and Linux

## Setup

```bash
# 1. CLI + profile
brew install oci-cli
oci setup config
oci iam region list --output table          # sanity check

# 2. SSH key, if you don't have one
test -f ~/.ssh/id_rsa.pub || ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa

# 3. Confirm you have a public subnet
COMPARTMENT_ID="$(awk -F= '/^tenancy=/{print $2}' ~/.oci/config)"
oci network subnet list --compartment-id "$COMPARTMENT_ID" --all \
  --query 'data[].{name:"display-name",id:id,private:"prohibit-public-ip-on-vnic"}' --output table
```

## Run

```bash
chmod +x retry.sh
DRY_RUN=true ./retry.sh     # prints the exact launch command, creates nothing
./retry.sh                  # loop until the instance exists
```

Leave it running — in a `tmux`/`screen` window or under `nohup` — and stop it with `Ctrl+C` once it reports success. The script traps `SIGINT` and exits cleanly.

## Environment overrides

Everything below is optional and read from the environment:

| Variable | Default | Purpose |
|---|---|---|
| `OCPUS` | `2` | OCPUs per instance, max 2 |
| `MEMORY` | `12` | GB of RAM, max 12 |
| `PROFILE` | `DEFAULT` | `~/.oci/config` profile |
| `COMPARTMENT_ID` | tenancy from profile | Where the instance is created |
| `SUBNET_ID` | first public subnet | Skip subnet auto-selection |
| `AD` | first availability domain | Target a specific AD |
| `IMAGE_ID` | newest Canonical Ubuntu 22.04 ARM | Override the image |
| `DISPLAY_NAME` | `free-arm` | Instance display name |
| `ASSIGN_PUBLIC_IP` | `true` | Set `false` for a private instance |
| `SSH_PUBLIC_KEY_FILE` | `~/.ssh/id_rsa.pub` | Key installed on the instance |
| `SLEEP_SECONDS` | `120` | Wait between capacity retries |
| `RATE_LIMIT_SLEEP_SECONDS` | `300` | Wait after `TooManyRequests` |
| `SHAPE_CONFIG_FILE` | `shape.json` | Where the shape config is written |
| `DRY_RUN` | `false` | Print the command, launch nothing |

```bash
DRY_RUN=true ./retry.sh
OCPUS=1 MEMORY=6 ./retry.sh
DISPLAY_NAME="free-arm-1" ASSIGN_PUBLIC_IP=false ./retry.sh
SLEEP_SECONDS=180 RATE_LIMIT_SLEEP_SECONDS=600 ./retry.sh
```

The launcher's 2 OCPU / 12 GB request consumes the whole Always Free A1 allowance, so one successful run is the allowance; to split it, run with `OCPUS=1 MEMORY=6` twice, with different `DISPLAY_NAME` values.

## How it works

1. Validates `oci` on `PATH`, `~/.oci/config`, the SSH key, and the resource caps — all locally, before any API call.
2. Resolves the compartment from the profile's tenancy, then the subnet (public-capable when a public IP was requested), the newest Ubuntu 22.04 ARM image, and the first availability domain.
3. Writes `{"ocpus":N,"memoryInGBs":M}` to `shape.json`, since `--shape-config` takes a file, not inline JSON.
4. Prints the fully resolved launch command, then calls `oci compute instance launch` with `--max-retries 0`.
5. On success, breaks. On a known-fatal error, exits with OCI's own message. Otherwise sleeps and tries again.

After it succeeds:

```bash
INSTANCE_ID="$(oci compute instance list --compartment-id "$COMPARTMENT_ID" \
  --display-name free-arm --query 'data[0].id' --raw-output)"
VNIC_ID="$(oci compute vnic-attachment list --compartment-id "$COMPARTMENT_ID" \
  --instance-id "$INSTANCE_ID" --query 'data[0]."vnic-id"' --raw-output)"
oci network vnic get --vnic-id "$VNIC_ID" --query 'data."public-ip"' --raw-output
ssh ubuntu@PUBLIC_IP_HERE
```

## Notes

- Nothing is stored except `shape.json`; no state file means no "already running" bookkeeping. One invocation = one instance.
- The loop is intentionally dumb. Compute capacity frees up unpredictably, so a fixed 2-minute poll is about as good as exponential backoff and much easier to reason about.
- `LimitExceeded` is treated as fatal — it means the allowance is already spent, not that capacity is missing.

## Idle instances get reclaimed

Oracle considers an Always Free instance idle if, over 7 days, its 95th-percentile CPU utilization is under 20%, its network utilization is under 20%, and — for A1 shapes — its memory utilization is under 20%; idle Always Free instances may be reclaimed. This launcher only provisions the box; keeping it requires something legitimately running on it, or accepting the risk of reclamation.

## License

MIT
