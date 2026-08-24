# OCI ARM retry launcher

This folder contains `retry.sh`, a small OCI CLI loop for creating an Always Free ARM instance with the `VM.Standard.A1.Flex` shape. Its per-instance resource policy is capped at **2 OCPUs and 12 GB RAM**; lower values are allowed, but higher values are rejected before OCI is called.

The script now avoids the common primary VNIC error where OCI refuses `--assign-public-ip true` because the selected subnet is private. By default it selects the first subnet with `prohibit-public-ip-on-vnic=false`.

## 1. Install the OCI CLI

macOS with Homebrew:

```bash
brew update
brew install oci-cli
oci --version
```

Linux or macOS with Oracle's installer:

```bash
bash -c "$(curl -L https://raw.githubusercontent.com/oracle/oci-cli/master/scripts/install/install.sh)"
exec "$SHELL"
oci --version
```

Official docs:

- https://docs.oracle.com/iaas/Content/API/SDKDocs/cliinstall.htm
- https://docs.oracle.com/iaas/Content/API/SDKDocs/cliconfigure.htm

## 2. Configure OCI CLI

Run the interactive setup:

```bash
oci setup config
```

You will need these values from the OCI Console:

- Tenancy OCID
- User OCID
- Region, for example `ap-batam-1`
- API key fingerprint
- Private key path, usually created by the setup wizard

After setup, test the profile:

```bash
oci iam region list --output table
oci iam availability-domain list --compartment-id "$(awk -F= '/^tenancy=/{print $2}' ~/.oci/config)" --output table
```

## 3. Create or check your SSH key

The script defaults to `~/.ssh/id_rsa.pub`.

```bash
test -f ~/.ssh/id_rsa.pub || ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa
```

To use a different key:

```bash
SSH_PUBLIC_KEY_FILE="$HOME/.ssh/id_ed25519.pub" ./retry.sh
```

## 4. Check networking

The instance needs a subnet. For SSH from the internet, use a public subnet.

List subnets:

```bash
COMPARTMENT_ID="$(awk -F= '/^tenancy=/{print $2}' ~/.oci/config)"
oci network subnet list \
  --compartment-id "$COMPARTMENT_ID" \
  --all \
  --query 'data[].{name:"display-name",id:id,private:"prohibit-public-ip-on-vnic"}' \
  --output table
```

Use a subnet where `private` is `False`, or run with `ASSIGN_PUBLIC_IP=false` if you intentionally want a private instance.

## 5. Run the retry script

From the folder that contains `retry.sh`:

```bash
chmod +x retry.sh
DRY_RUN=true ./retry.sh
./retry.sh
```

Useful overrides:

```bash
DRY_RUN=true ./retry.sh
OCPUS=1 MEMORY=6 ./retry.sh
PROFILE=DEFAULT ./retry.sh
COMPARTMENT_ID="ocid1.compartment..." ./retry.sh
SUBNET_ID="ocid1.subnet..." ./retry.sh
DISPLAY_NAME="free-arm-1" ./retry.sh
ASSIGN_PUBLIC_IP=false ./retry.sh
SLEEP_SECONDS=180 RATE_LIMIT_SLEEP_SECONDS=600 ./retry.sh
```

Stop the loop with `Ctrl+C`.

## 6. After success

Get the instance public IP:

```bash
INSTANCE_ID="$(oci compute instance list \
  --compartment-id "$(awk -F= '/^tenancy=/{print $2}' ~/.oci/config)" \
  --display-name free-arm \
  --query 'data[0].id' \
  --raw-output)"

VNIC_ID="$(oci compute vnic-attachment list \
  --compartment-id "$(awk -F= '/^tenancy=/{print $2}' ~/.oci/config)" \
  --instance-id "$INSTANCE_ID" \
  --query 'data[0]."vnic-id"' \
  --raw-output)"

oci network vnic get --vnic-id "$VNIC_ID" --query 'data."public-ip"' --raw-output
```

Connect:

```bash
ssh ubuntu@PUBLIC_IP_HERE
```
