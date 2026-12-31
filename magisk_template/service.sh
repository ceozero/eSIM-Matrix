#!/system/bin/sh
# Auto-allowlist hard-restricted SMS/call-log permissions and initialize
# runtime permissions for the systemless privileged eSIM-Matrix build.

MODDIR="${0%/*}"
PKG="io.github.hg552.esimmatrix.privileged"
MARKER="$MODDIR/.perms_initialized"
LOGFILE="$MODDIR/service.log"
RESTRICTED_PERMS="android.permission.RECEIVE_SMS android.permission.READ_SMS android.permission.SEND_SMS android.permission.READ_CALL_LOG"
ALL_RUNTIME_PERMS="$RESTRICTED_PERMS android.permission.READ_PHONE_STATE android.permission.POST_NOTIFICATIONS android.permission.ACCESS_FINE_LOCATION android.permission.ACCESS_COARSE_LOCATION android.permission.CAMERA android.permission.BLUETOOTH_CONNECT android.permission.BLUETOOTH_SCAN"

log_msg() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOGFILE"
}

(
  # Truncate previous boot log to keep module dir clean.
  : > "$LOGFILE" 2>/dev/null

  # Wait up to 120s for Android boot completion and PackageManager readiness.
  i=0
  while [ "$i" -lt 120 ]; do
    if [ "$(getprop sys.boot_completed)" = "1" ]; then
      APK_PATH="$(pm path "$PKG" 2>/dev/null | sed -n 's/^package://p' | head -n 1)"
      if [ -n "$APK_PATH" ]; then
        break
      fi
    fi
    sleep 1
    i=$((i + 1))
  done

  if [ -z "$APK_PATH" ]; then
    log_msg "Package $PKG not found after boot wait; skipping permission setup."
    exit 0
  fi

  # Brief settle delay so PermissionManagerService finishes post-boot initialization.
  sleep 2

  PKG_DUMP="$(dumpsys package "$PKG" 2>/dev/null)"
  NEEDS_UNRESTRICT=0
  for p in $RESTRICTED_PERMS; do
    if printf '%s\n' "$PKG_DUMP" | grep -E "$p:.*(APPLY_RESTRICTION|granted=false)" >/dev/null 2>&1; then
      NEEDS_UNRESTRICT=1
      break
    fi
  done

  FIRST_INIT=0
  if [ ! -f "$MARKER" ]; then
    FIRST_INIT=1
  fi

  if [ "$NEEDS_UNRESTRICT" = "1" ] || [ "$FIRST_INIT" = "1" ]; then
    log_msg "Allowlisting hard-restricted permissions via PrivilegedPermissionHelper (apk=$APK_PATH)"
    HELPER_OUT="$(CLASSPATH="$APK_PATH" app_process /system/bin io.github.hg552.esimmatrix.PrivilegedPermissionHelper "$PKG" 0 $RESTRICTED_PERMS 2>&1)"
    HELPER_RC=$?
    log_msg "Helper rc=$HELPER_RC output: $HELPER_OUT"

    # Grant the restricted SMS/call-log permissions once allowlisted.
    for p in $RESTRICTED_PERMS; do
      pm grant --user 0 "$PKG" "$p" >/dev/null 2>&1
    done
    for op in RECEIVE_SMS READ_SMS SEND_SMS READ_CALL_LOG ACCESS_RESTRICTED_SETTINGS; do
      cmd appops set --user 0 "$PKG" "$op" allow >/dev/null 2>&1
    done
  fi

  if [ "$FIRST_INIT" = "1" ]; then
    log_msg "Performing first-boot runtime permission and power whitelist initialization"
    for p in $ALL_RUNTIME_PERMS; do
      pm grant --user 0 "$PKG" "$p" >/dev/null 2>&1
    done
    for op in \
      RECEIVE_SMS \
      READ_SMS \
      SEND_SMS \
      READ_CALL_LOG \
      ACCESS_RESTRICTED_SETTINGS \
      RUN_IN_BACKGROUND \
      RUN_ANY_IN_BACKGROUND \
      SCHEDULE_EXACT_ALARM \
      REQUEST_INSTALL_PACKAGES; do
      cmd appops set --user 0 "$PKG" "$op" allow >/dev/null 2>&1
    done
    # MIUI/HyperOS-specific ops: service/notification SMS (10005), autostart (10008), background popup (10021)
    if [ -n "$(getprop ro.miui.ui.version.name 2>/dev/null)" ]; then
      for op in 10005 10008 10021; do
        cmd appops set --user 0 "$PKG" "$op" allow >/dev/null 2>&1
      done
    fi
    dumpsys deviceidle whitelist "+$PKG" >/dev/null 2>&1
    touch "$MARKER" 2>/dev/null
    log_msg "First-boot initialization complete."
  else
    log_msg "Already initialized (needs_unrestrict=$NEEDS_UNRESTRICT)."
  fi
) &
