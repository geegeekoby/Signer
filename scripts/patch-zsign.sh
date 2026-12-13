#!/usr/bin/env bash
# Assign (GPL-3.0-or-later). Fixes an inverted flag in the vendored Zsign package.
# Zsign's Swift wrapper treats removeProvision=true as "embed the profile" (it writes
# embedded.mobileprovision), but upstream zsign later added a check in GenerateCodeResources
# that treats the same flag as "delete the profile". Together they wrote the profile and
# then deleted it, so every signed app shipped with no embedded.mobileprovision and iOS
# refused it (ApplicationVerificationFailed 0xe8008015). This flips the check so the
# profile is only deleted when embedding is off. Safe to run more than once.
set -euo pipefail
f="$(dirname "$0")/../Zsign/src/bundle.cpp"
bad='if (m_bRemoveProvision && strKey == "embedded.mobileprovision") {'
good='if (!m_bRemoveProvision \&\& strKey == "embedded.mobileprovision") {'
if grep -qF 'if (!m_bRemoveProvision && strKey == "embedded.mobileprovision") {' "$f"; then
  echo "zsign already patched"; exit 0
fi
grep -qF "$bad" "$f" || { echo "patch-zsign: expected line not found in $f" >&2; exit 1; }
sed -i.bak "s|if (m_bRemoveProvision && strKey == \"embedded.mobileprovision\") {|$good|" "$f"
rm -f "$f.bak"
grep -qF 'if (!m_bRemoveProvision && strKey == "embedded.mobileprovision") {' "$f" || { echo "patch-zsign: failed" >&2; exit 1; }
echo "zsign patched"
