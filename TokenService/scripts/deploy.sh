#!/bin/bash
# Creates or updates the token service in Azure. Safe to run again.
# Provider keys are never passed to this script. They live only in Key Vault.
set -euo pipefail

EXPECTED_SUBSCRIPTION="AgenticFi Credits Account"
LOCATION="swedencentral"
RESOURCE_GROUP="rg-armenian-voice-swe"
APPLE_APP_ID="C59ZF7H754.com.sarenabgaryan.armenianvoice"

SERVICE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

SUBSCRIPTION_NAME="$(az account show --query name -o tsv)"
if [ "$SUBSCRIPTION_NAME" != "$EXPECTED_SUBSCRIPTION" ]; then
  echo "Refusing to deploy: active subscription is not $EXPECTED_SUBSCRIPTION" >&2
  exit 1
fi
SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
SUFFIX="$(printf '%s' "$SUBSCRIPTION_ID-armenian-voice" | shasum -a 256 | cut -c1-6)"
STORAGE="starmvoice$SUFFIX"
VAULT="kv-armvoice-$SUFFIX"
FUNCTION_APP="func-armenian-voice-$SUFFIX"

echo "Resource group"
az group create -n "$RESOURCE_GROUP" -l "$LOCATION" --tags project=armenian-voice -o none

echo "Storage"
if ! az storage account show -n "$STORAGE" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  az storage account create -n "$STORAGE" -g "$RESOURCE_GROUP" -l "$LOCATION" \
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 --allow-blob-public-access false -o none
fi
STORAGE_KEY="$(az storage account keys list -n "$STORAGE" -g "$RESOURCE_GROUP" --query '[0].value' -o tsv)"
AZURE_STORAGE_KEY="$STORAGE_KEY" az storage table create -n speechdevices --account-name "$STORAGE" -o none
unset STORAGE_KEY

echo "Key Vault"
if ! az keyvault show -n "$VAULT" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  az keyvault create -n "$VAULT" -g "$RESOURCE_GROUP" -l "$LOCATION" --enable-rbac-authorization true -o none
fi
VAULT_ID="$(az keyvault show -n "$VAULT" -g "$RESOURCE_GROUP" --query id -o tsv)"
VAULT_URI="$(az keyvault show -n "$VAULT" -g "$RESOURCE_GROUP" --query properties.vaultUri -o tsv)"
USER_ID="$(az ad signed-in-user show --query id -o tsv)"
az role assignment create --assignee-object-id "$USER_ID" --assignee-principal-type User \
  --role "Key Vault Secrets Officer" --scope "$VAULT_ID" -o none

echo "Function App"
if ! az functionapp show -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  az functionapp create -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" --storage-account "$STORAGE" \
    --flexconsumption-location "$LOCATION" --runtime node --runtime-version 22 -o none
fi
PRINCIPAL_ID="$(az functionapp identity assign -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" --query principalId -o tsv)"
STORAGE_ID="$(az storage account show -n "$STORAGE" -g "$RESOURCE_GROUP" --query id -o tsv)"
az role assignment create --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
  --role "Key Vault Secrets User" --scope "$VAULT_ID" -o none
az role assignment create --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
  --role "Storage Table Data Contributor" --scope "$STORAGE_ID" -o none

echo "Challenge secret"
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
  if az keyvault secret show --vault-name "$VAULT" -n challenge-secret --query id -o none 2>/dev/null; then
    break
  fi
  if openssl rand -base64 48 | tr -d '\n' > "$WORK_DIR/challenge" \
    && az keyvault secret set --vault-name "$VAULT" -n challenge-secret --file "$WORK_DIR/challenge" -o none 2>/dev/null; then
    break
  fi
  rm -f "$WORK_DIR/challenge"
  [ "$attempt" = 12 ] && { echo "Could not write to Key Vault" >&2; exit 1; }
  # A new role assignment can take a minute to apply.
  perl -e 'select(undef,undef,undef,10)'
done
rm -f "$WORK_DIR/challenge"

echo "App settings"
az functionapp config appsettings set -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" -o none --settings \
  "APPLE_APP_ID=$APPLE_APP_ID" \
  "TABLE_ACCOUNT_NAME=$STORAGE" \
  "DEVICE_DAILY_LIMIT=200" \
  "GLOBAL_DAILY_LIMIT=3000" \
  "NETWORK_DAILY_LIMIT=1000" \
  "NEW_DEVICES_PER_NETWORK=10" \
  "NEW_DEVICES_DAILY=300" \
  "ALLOW_APP_ATTEST_DEVELOPMENT=false" \
  "CHALLENGE_SECRET=@Microsoft.KeyVault(SecretUri=${VAULT_URI}secrets/challenge-secret/)" \
  "ELEVENLABS_API_KEY=@Microsoft.KeyVault(SecretUri=${VAULT_URI}secrets/elevenlabs-api-key/)" \
  "GEMINI_API_KEY=@Microsoft.KeyVault(SecretUri=${VAULT_URI}secrets/gemini-api-key/)"

echo "Security settings"
az functionapp update -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" --set httpsOnly=true -o none
for policy in scm ftp; do
  az resource update -g "$RESOURCE_GROUP" -n "$FUNCTION_APP/basicPublishingCredentialsPolicies/$policy" \
    --resource-type Microsoft.Web/sites/basicPublishingCredentialsPolicies \
    --set properties.allow=false -o none
done

echo "Package"
mkdir -p "$WORK_DIR/package"
cp -R "$SERVICE_DIR/src" "$SERVICE_DIR/host.json" "$SERVICE_DIR/package.json" "$SERVICE_DIR/package-lock.json" "$WORK_DIR/package/"
[ -d "$SERVICE_DIR/certs" ] && cp -R "$SERVICE_DIR/certs" "$WORK_DIR/package/"
(cd "$WORK_DIR/package" && npm ci --omit=dev --omit=optional --no-audit --no-fund --silent && zip -qr "$WORK_DIR/service.zip" .)

echo "Deploy"
az functionapp deployment source config-zip -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" --src "$WORK_DIR/service.zip" -o none

echo "FUNCTION_APP=$FUNCTION_APP"
echo "VAULT=$VAULT"
echo "URL=https://$(az functionapp show -n "$FUNCTION_APP" -g "$RESOURCE_GROUP" --query "properties.defaultHostName || defaultHostName" -o tsv)"
