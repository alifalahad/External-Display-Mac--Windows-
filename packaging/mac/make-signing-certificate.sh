#!/bin/bash
# =============================================================================
# make-signing-certificate.sh — One certificate that signs every Mac release
# =============================================================================
# macOS remembers Accessibility and Screen Recording by an app's signature. An
# ad hoc signature (codesign --sign -) is a hash of that one build: after each
# update, System Settings still lists the app, switched on, but the switch no
# longer applies, and users had to remove the app and add it again. Signed
# with one certificate, every version is the same app to macOS: an update keeps
# both permissions.
#
# Run once, on your Mac (it never needs Apple's paid program):
#   packaging/mac/make-signing-certificate.sh [folder]   (default ~/ExternalDisplay-signing)
# It makes a self-signed code signing certificate, "External Display" (20
# years), and prints what to add on GitHub → the repository → Settings →
# Secrets and variables → Actions:
#   MAC_SIGNING_P12           the certificate and its key (base64)
#   MAC_SIGNING_P12_PASSWORD  its password
# The release workflow then signs every .dmg with it (make-app.sh). Keep the
# folder safe and private: a new certificate means one more "allow" for every
# user, and whoever has it can sign apps as this one.
# A Developer ID certificate (Apple's paid program) works the same way and
# also takes away Gatekeeper's warning: put that one in the secrets instead.
# =============================================================================
set -euo pipefail
OUT="${1:-$HOME/ExternalDisplay-signing}"
NAME="External Display"
if [ -e "$OUT/signing.p12" ]; then
    echo "$OUT/signing.p12 exists already: releases signed with it keep their permissions. Not replaced."
    exit 1
fi
mkdir -p "$OUT"
chmod 700 "$OUT"
cat > "$OUT/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = codesign
prompt = no
[ dn ]
CN = $NAME
[ codesign ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
# macOS's own openssl (LibreSSL): a Homebrew OpenSSL 3 or 4 first in PATH writes a .p12 that
# macOS's `security import` refuses ("MAC verification failed"); the 3DES/SHA-1 form it reads
OPENSSL=/usr/bin/openssl
[ -x "$OPENSSL" ] || OPENSSL=openssl
PASSWORD=$("$OPENSSL" rand -hex 24)
"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 7300 -nodes -config "$OUT/openssl.cnf" \
    -keyout "$OUT/key.pem" -out "$OUT/certificate.pem" 2> /dev/null
"$OPENSSL" pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
    -inkey "$OUT/key.pem" -in "$OUT/certificate.pem" -name "$NAME" \
    -out "$OUT/signing.p12" -passout "pass:$PASSWORD"
printf '%s' "$PASSWORD" > "$OUT/signing-password.txt"
base64 < "$OUT/signing.p12" | tr -d '\n' > "$OUT/signing.p12.base64.txt"
rm -f "$OUT/key.pem" "$OUT/openssl.cnf"
chmod 600 "$OUT"/*
echo "Made: $OUT/signing.p12 (\"$NAME\", valid 20 years)"
echo
echo "On GitHub: the repository → Settings → Secrets and variables → Actions → New repository secret:"
echo "  MAC_SIGNING_P12           the text in $OUT/signing.p12.base64.txt"
echo "  MAC_SIGNING_P12_PASSWORD  the text in $OUT/signing-password.txt"
echo
echo "To sign on this Mac too (packaging/mac/make-app.sh), import it once into the login keychain:"
echo "  security import \"$OUT/signing.p12\" -P \"\$(cat \"$OUT/signing-password.txt\")\" -T /usr/bin/codesign"
echo "then: EXDP_SIGN_IDENTITY=\"$NAME\" packaging/mac/make-app.sh"
