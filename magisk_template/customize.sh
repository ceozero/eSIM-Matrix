REPLACE="
"

# Set permissions
set_perm_recursive $MODPATH 0 0 0755 0644
set_perm $MODPATH/service.sh 0 0 0755
set_perm_recursive $MODPATH/system/priv-app/io.github.hg552.esimmatrix.privileged 0 0 0755 0644
chcon -R u:object_r:system_file:s0 $MODPATH/system/priv-app/io.github.hg552.esimmatrix.privileged
set_perm $MODPATH/system/etc/permissions/privapp-permissions-io.github.hg552.esimmatrix.xml 0 0 0644
chcon u:object_r:system_file:s0 $MODPATH/system/etc/permissions/privapp-permissions-io.github.hg552.esimmatrix.xml
set_perm $MODPATH/system/etc/default-permissions/default-permissions-io.github.hg552.esimmatrix.xml 0 0 0644
chcon u:object_r:system_file:s0 $MODPATH/system/etc/default-permissions/default-permissions-io.github.hg552.esimmatrix.xml
if [ -f "$MODPATH/system/etc/esim_matrix_template_sha256" ]; then
  set_perm "$MODPATH/system/etc/esim_matrix_template_sha256" 0 0 0644
  chcon u:object_r:system_file:s0 "$MODPATH/system/etc/esim_matrix_template_sha256"
fi

# Invalidate stale Android PackageManager cache for this package so systemless
# /system/priv-app APK updates are always re-parsed instead of keeping an old cached versionCode.
rm -rf /data/system/package_cache/*/*io.github.hg552.esimmatrix* 2>/dev/null || true
