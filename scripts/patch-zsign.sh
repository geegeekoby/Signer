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
  echo "zsign provision flag already patched"
else
  grep -qF "$bad" "$f" || { echo "patch-zsign: expected line not found in $f" >&2; exit 1; }
  sed -i.bak "s|if (m_bRemoveProvision && strKey == \"embedded.mobileprovision\") {|$good|" "$f"
  rm -f "$f.bak"
  grep -qF 'if (!m_bRemoveProvision && strKey == "embedded.mobileprovision") {' "$f" || { echo "patch-zsign: failed" >&2; exit 1; }
fi

# Guests that run inside Assign are MH_DYLIB. Upstream zsign only embeds entitlements on
# MH_EXECUTE, so a guest was sealed with an empty entitlement blob and iOS 26/27 rejected
# it at dlopen ("code signature invalid") even when the certificate matched. When
# ASSIGN_SIGN_DYLIB_ENTITLEMENTS=1, dylibs get the real entitlements too. Ordinary
# installs leave the variable unset, so their frameworks are unchanged.
python3 - "$f" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1]).resolve().parent
arch = root / "archo.cpp"
text = arch.read_text()
old_ent = "ZSign::SlotBuildEntitlements(IsExecute() ? pSignAsset->m_strEntitleData : strEmptyEntitlements, strEntitlementsSlot);\n\tZSign::SlotBuildDerEntitlements(IsExecute() ? pSignAsset->m_strEntitleData : \"\", strDerEntitlementsSlot);"
new_ent = """const bool assignEmbedEntitlements = IsExecute() || (getenv("ASSIGN_SIGN_DYLIB_ENTITLEMENTS") != NULL && getenv("ASSIGN_SIGN_DYLIB_ENTITLEMENTS")[0] == '1');
\tZSign::SlotBuildEntitlements(assignEmbedEntitlements ? pSignAsset->m_strEntitleData : strEmptyEntitlements, strEntitlementsSlot);
\tZSign::SlotBuildDerEntitlements(assignEmbedEntitlements ? pSignAsset->m_strEntitleData : "", strDerEntitlementsSlot);"""
old_flag = """\tif (NULL != strstr(strEntitlementsSlot.data() + 8, "<key>get-task-allow</key>")) {
\t\t// TODO: Check if get-task-allow is actually set to true
\t\tuExecSegFlags |= CS_EXECSEG_MAIN_BINARY | CS_EXECSEG_ALLOW_UNSIGNED;
\t}"""
new_flag = old_flag + """
\tif (assignEmbedEntitlements && MH_EXECUTE != m_uFileType && strEntitlementsSlot.find("get-task-allow") != string::npos) {
\t\tuExecSegFlags |= CS_EXECSEG_MAIN_BINARY | CS_EXECSEG_ALLOW_UNSIGNED;
\t}"""
marker = "assignEmbedEntitlements"
if marker in text:
    print("zsign dylib entitlements already patched")
else:
    if old_ent not in text or old_flag not in text:
        sys.exit("patch-zsign: archo.cpp entitlement block not found")
    text = text.replace(old_ent, new_ent, 1).replace(old_flag, new_flag, 1)
    text = text.replace("strDerEntitlementsSlotSHA1,\n\t\t\tIsExecute(),", "strDerEntitlementsSlotSHA1,\n\t\t\tassignEmbedEntitlements,", 1)
    text = text.replace("strDerEntitlementsSlotSHA256,\n\t\tIsExecute(),", "strDerEntitlementsSlotSHA256,\n\t\tassignEmbedEntitlements,", 1)
    if text.count("assignEmbedEntitlements,") != 2:
        sys.exit("patch-zsign: failed to point both code directories at assignEmbedEntitlements")
    arch.write_text(text)
    print("zsign dylib entitlements patched")
PY

# zsign writes 4 KiB code pages. Apple's codesign uses 16 KiB pages for arm64, and iOS 27 on TXM
# iPhones refuses a library signed with 4 KiB pages at dlopen (errno 1). When
# ASSIGN_SIGN_PAGE16=1 (Assign sets it while signing apps that run inside it), use 16 KiB.
sig="$(dirname "$0")/../Zsign/src/signing.cpp"
python3 - "$sig" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
if "ASSIGN_SIGN_PAGE16" in text:
    print("zsign page size already patched")
else:
    old = "\tcdHeader.pageSize = 12;"
    if text.count(old) != 1:
        sys.exit("patch-zsign: pageSize line not found in signing.cpp")
    new = '\tcdHeader.pageSize = (getenv("ASSIGN_SIGN_PAGE16") != NULL && getenv("ASSIGN_SIGN_PAGE16")[0] == \'1\') ? 14 : 12;'
    text = "#include <cstdlib>\n" + text.replace(old, new, 1)
    p.write_text(text)
    print("zsign page size patched")
PY
echo "zsign patched"
