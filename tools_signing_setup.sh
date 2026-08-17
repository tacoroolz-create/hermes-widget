#!/usr/bin/env bash
#
# Create a stable local code-signing identity, so macOS stops revoking the
# microphone and speech permissions on every rebuild.
#
# Why this exists: TCC (the permissions database) remembers a grant against the
# app's *code signature*, not its path or bundle id. An ad-hoc signature
# (`codesign -s -`) has no identity — its designated requirement is the cdhash,
# which changes every time a single byte of the binary changes. So every
# `./build.sh` produced, as far as macOS was concerned, a different app, and the
# microphone prompt came back. Signing with a real certificate — even a
# self-signed one that only exists on this Mac — gives the app a stable identity
# and the grant survives.
#
#   ./tools_signing_setup.sh          create it (idempotent, no sudo)
#   ./tools_signing_setup.sh --remove delete it again
#
# This is for local development. For distribution to other people you need a
# paid Developer ID certificate from Apple, which this script does not and
# cannot create — set CODESIGN_IDENTITY to it and build.sh will use it instead.
set -euo pipefail

NAME="Hermes Widget Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if [ "${1:-}" = "--remove" ]; then
	# Delete by name. There is normally one; the loop handles a keychain that
	# accumulated several from repeated runs of an older version of this script.
	while security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; do
		security delete-identity -c "$NAME" "$KEYCHAIN" >/dev/null
	done
	echo "removed \"$NAME\""
	exit 0
fi

# Stop the login-password dialog on every codesign. -T at import time sets the
# key's ACL, but macOS gates on the *partition list*, which import does not
# touch — without this, every build prompts.
#
# No -k: that flag is the keychain password, and there is no honest value to put
# there (an earlier `-k ""` silently failed on every keychain that has one, which
# is all of them, and `|| true` hid it). Omitting it makes `security` ask once,
# in its own dialog, which is where a password belongs.
allow_codesign() {
	echo "==> allowing codesign to use the key without prompting"
	if ! security set-key-partition-list -S apple-tool:,apple:,codesign: \
			-s -l "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
		echo "!! could not set the partition list — every build will ask for your" >&2
		echo "   login password. Run this by hand:" >&2
		echo "   security set-key-partition-list -S apple-tool:,apple:,codesign: \\" >&2
		echo "       -s -l \"$NAME\" \"$KEYCHAIN\"" >&2
		return 1
	fi
}

# An identity from before this fix has the wrong partition list, so the repair
# runs here too — that is the whole reason to re-run the script.
if security find-identity -v -p codesigning "$KEYCHAIN" | grep -qF "$NAME"; then
	echo "\"$NAME\" already exists."
	allow_codesign
	exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# extendedKeyUsage=codeSigning is not optional: codesign will not touch a
# certificate that does not claim it, and basicConstraints=CA makes it
# self-issued so nothing else has to vouch for it.
echo "==> generating certificate"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
	-keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
	-subj "/CN=$NAME" \
	-addext "basicConstraints=critical,CA:true" \
	-addext "keyUsage=critical,digitalSignature" \
	-addext "extendedKeyUsage=critical,codeSigning" \
	2>/dev/null

# -macalg sha1 and the SHA1-3DES PBEs are not paranoia in reverse — they are
# what Apple's Security framework can read. OpenSSL 3 defaults to a SHA-256 MAC
# and AES-256 encryption, and `security import` rejects the file outright with a
# misleading "wrong password?". The password is non-empty for the same reason:
# an empty-password container from OpenSSL 3 fails the same MAC check. Nothing
# sensitive rides in here — it lives for the three lines between this command
# and the import, inside a mktemp dir this script deletes on exit.
PASS="hermes-widget-transient"
openssl pkcs12 -export -out "$TMP/id.p12" \
	-inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
	-name "$NAME" -passout "pass:$PASS" \
	-macalg sha1 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES 2>/dev/null

# -T /usr/bin/codesign puts codesign on the private key's access list, so
# signing does not pop a keychain password prompt on every build.
echo "==> importing into the login keychain"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" \
	-T /usr/bin/codesign -T /usr/bin/security >/dev/null

# Trust it for code signing in the *user* trust domain. The admin domain (-d)
# would need sudo and is not worth it — codesign honours the user domain, and
# this certificate has no business being trusted for anything system-wide.
echo "==> trusting it for code signing"
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" >/dev/null 2>&1 || true

allow_codesign || true

if security find-identity -v -p codesigning "$KEYCHAIN" | grep -qF "$NAME"; then
	echo
	echo "==> \"$NAME\" is ready. ./build.sh will pick it up automatically."
	echo "    Permissions granted from now on will survive rebuilds."
	echo
	echo "    The first build after this is still a new identity to macOS, so"
	echo "    you will be asked for the microphone once more. That is the last time."
else
	echo "!! the identity did not land in the keychain — build.sh will fall back to ad-hoc" >&2
	exit 1
fi
