#!/bin/bash
# Adds the downloaded "Developer ID Application" certificate and its private key to the
# login keychain:  ./scripts/import-certificate.sh ~/Downloads/developerID_application.cer
set -euo pipefail
cd "$(dirname "$0")/.."
KEY=build/signing/devid.key CER="${1:?Pass the path of the downloaded .cer file}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
hash_of() { openssl md5 | awk '{print $NF}'; }
if [ "$(openssl x509 -inform der -in "$CER" -noout -pubkey | hash_of)" != "$(openssl rsa -in "$KEY" -pubout 2>/dev/null | hash_of)" ]; then
  echo "This certificate wasn't made from build/signing/Fillm.certSigningRequest, so it won't work with our key."
  exit 1
fi
security import "$KEY" -k "$KEYCHAIN" -T /usr/bin/codesign
security import "$CER" -k "$KEYCHAIN"
if security find-identity -v -p codesigning | grep "Developer ID Application"; then
  rm -f "$KEY" # the keychain has it now
else
  echo "The certificate was added, but macOS doesn't list it as valid yet. The key file was kept."
  exit 1
fi
