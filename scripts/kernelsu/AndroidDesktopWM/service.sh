#!/system/bin/sh
# Late-start service. Applies the desktop virtual-display windowing defaults
# once per boot. Values mirror host/lib/src/virtual_display_policy.dart.
# Uninstalling the module (or running the host's restore) reverts them.
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done
settings put global force_desktop_mode_on_external_displays 0
settings put global enable_freeform_support 1
settings put global force_resizable_activities 1
settings put global enable_non_resizable_multi_window 1
cmd window set-multi-window-config --supportsNonResizable 1 --respectsActivityMinWidthHeight 0 2>/dev/null || \
  wm set-multi-window-config --supportsNonResizable 1 --respectsActivityMinWidthHeight 0
