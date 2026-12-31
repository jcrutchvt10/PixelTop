# KernelSU module: Android Desktop WM defaults

Optional. The host app already applies the windowing globals it needs per
session and restores them on clean exit (snapshot/restore in
`host/lib/src/virtual_display_policy.dart`). If the host dies abnormally, its
dirty-flag logic restores on next launch.

On a KernelSU-rooted Pixel this module moves the four globals to boot time so
the host never needs to write device-wide settings at all (the most
invasive tool the app holds):

| Setting | Value | Why |
|---|---|---|
| `force_desktop_mode_on_external_displays` | `0` | Desktop mode stays opt-in per window |
| `enable_freeform_support` | `1` | Freeform windows on virtual displays |
| `force_resizable_activities` | `1` | Letterboxed apps fill the window |
| `enable_non_resizable_multi_window` | `1` | Non-resizable apps cooperate with VD sizing |

Install:

```sh
# from the repo root, with the phone attached
adb push scripts/kernelsu/AndroidDesktopWM /data/local/tmp/androiddesktop_wm
adb shell su -c "cp -r /data/local/tmp/androiddesktop_wm /data/adb/modules/androiddesktop_wm"
adb shell su -c "chmod 755 /data/adb/modules/androiddesktop_wm/service.sh /data/adb/modules/androiddesktop_wm/uninstall.sh"
adb reboot
```

Remove: disable/remove in the KernelSU manager (runs `uninstall.sh`), or:

```sh
adb shell su -c "rm -rf /data/adb/modules/androiddesktop_wm"
adb shell su -c "settings delete global enable_freeform_support; settings delete global force_resizable_activities"
```

This is a convenience, not a requirement: with or without the module the app
falls back to the unprivileged `adb shell` path and, failing that, root
fallback (`useRootFallback` in Settings). Keeping both paths means the app
still works on non-rooted devices.
