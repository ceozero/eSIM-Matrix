REPLACE="
"

APK_DIR="$MODPATH/system/priv-app/io.github.hg552.esimmatrix.privileged"
APK_FILE="$APK_DIR/NekokoLPA.apk"
PRIVAPP_XML="$MODPATH/system/etc/permissions/privapp-permissions-io.github.hg552.esimmatrix.xml"
DEFAULT_PERM_XML="$MODPATH/system/etc/default-permissions/default-permissions-io.github.hg552.esimmatrix.xml"
SYS_TPL_SHA="$MODPATH/system/etc/esim_matrix_template_sha256"
APK_SHA_FILE="$MODPATH/apk_sha256"
APK_SIZE_FILE="$MODPATH/apk_size"

fail_integrity() {
  ui_print "! $1"
  ui_print "! Aborting install to protect existing eSIM-Matrix app and data."
  ui_print "! Please re-download the module zip manually and flash again."
  if [ -n "$MODPATH" ] && [ "$MODPATH" != "/" ]; then
    rm -rf "$MODPATH" 2>/dev/null || true
  fi
  abort "! Module integrity check failed"
}

# Verify extracted module files before modifying package_cache or completing install.
# Magisk's install_module ignores busybox unzip exit codes; if the zip was corrupted
# (e.g. Magisk v31.1 concurrent download race #10355), a truncated priv-app APK would
# cause Android PackageManager to wipe the app and all its data on next reboot.
for required in \
  "$APK_FILE" \
  "$PRIVAPP_XML" \
  "$DEFAULT_PERM_XML" \
  "$MODPATH/service.sh" \
  "$MODPATH/sepolicy.rule" \
  "$MODPATH/template_sha256" \
  "$SYS_TPL_SHA" \
  "$APK_SHA_FILE" \
  "$APK_SIZE_FILE"; do
  [ -s "$required" ] || fail_integrity "Missing or empty extracted file: ${required#$MODPATH/}"
done

EXPECTED_SIZE="$(tr -d ' \t\r\n' < "$APK_SIZE_FILE" 2>/dev/null)"
case "$EXPECTED_SIZE" in
  ''|*[!0-9]*) fail_integrity "Invalid apk_size metadata: $EXPECTED_SIZE" ;;
esac
ACTUAL_SIZE="$(wc -c < "$APK_FILE" 2>/dev/null | tr -d ' \t\r\n')"
if [ "$ACTUAL_SIZE" != "$EXPECTED_SIZE" ]; then
  fail_integrity "NekokoLPA.apk size mismatch (expected $EXPECTED_SIZE bytes, got ${ACTUAL_SIZE:-0} bytes)"
fi

EXPECTED_SHA="$(tr -d ' \t\r\n' < "$APK_SHA_FILE" 2>/dev/null | tr 'A-F' 'a-f')"
if [ "${#EXPECTED_SHA}" -ne 64 ]; then
  fail_integrity "Invalid apk_sha256 metadata"
fi
case "$EXPECTED_SHA" in
  *[!0-9a-f]*) fail_integrity "Invalid apk_sha256 metadata" ;;
esac

if command -v sha256sum >/dev/null 2>&1; then
  ui_print "- Verifying NekokoLPA.apk SHA-256"
  SHA_LINE="$(sha256sum "$APK_FILE" 2>/dev/null)"
  ACTUAL_SHA="$(printf '%s' "${SHA_LINE%% *}" | tr 'A-F' 'a-f')"
  if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    fail_integrity "NekokoLPA.apk SHA-256 mismatch (expected $EXPECTED_SHA, got ${ACTUAL_SHA:-empty})"
  fi
elif command -v unzip >/dev/null 2>&1; then
  ui_print "- Verifying NekokoLPA.apk archive structure"
  unzip -tq "$APK_FILE" >/dev/null 2>&1 || fail_integrity "NekokoLPA.apk ZIP integrity check failed"
else
  fail_integrity "Neither sha256sum nor unzip is available to verify NekokoLPA.apk"
fi

# Set permissions
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm_recursive "$APK_DIR" 0 0 0755 0644
chcon -R u:object_r:system_file:s0 "$APK_DIR"
set_perm "$PRIVAPP_XML" 0 0 0644
chcon u:object_r:system_file:s0 "$PRIVAPP_XML"
set_perm "$DEFAULT_PERM_XML" 0 0 0644
chcon u:object_r:system_file:s0 "$DEFAULT_PERM_XML"
set_perm "$SYS_TPL_SHA" 0 0 0644
chcon u:object_r:system_file:s0 "$SYS_TPL_SHA"

# Invalidate stale Android PackageManager cache for this package so systemless
# /system/priv-app APK updates are always re-parsed instead of keeping an old cached versionCode.
rm -rf /data/system/package_cache/*/*io.github.hg552.esimmatrix* 2>/dev/null || true
