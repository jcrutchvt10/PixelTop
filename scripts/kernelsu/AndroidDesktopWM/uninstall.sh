#!/system/bin/sh
# Restore stock behavior on module removal.
settings delete global force_desktop_mode_on_external_displays
settings delete global enable_freeform_support
settings delete global force_resizable_activities
settings delete global enable_non_resizable_multi_window
cmd window set-multi-window-config --supportsNonResizable 0 --respectsActivityMinWidthHeight -1 2>/dev/null || \
  wm set-multi-window-config --supportsNonResizable 0 --respectsActivityMinWidthHeight -1
