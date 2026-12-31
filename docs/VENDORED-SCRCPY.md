# The vendored scrcpy engine

`scrcpy/` is a fork of [Genymobile scrcpy](https://github.com/genymobile/scrcpy)
and it is **not tracked by this repository**. It is a separate git clone with its
own history, listed in the root `.gitignore`.

That is deliberate. The fork carries 11 commits and roughly 740 MB of build
output; committing it would either bloat this repository or force a submodule,
and a submodule would break the one thing this layout must guarantee - that a
clone of *this* repo can rebuild the engine with no network access to a private
remote.

So the fork is stored as a **patch series** instead:

```
patches/scrcpy-fork/0001-*.patch … 0011-*.patch
```

Those eleven patches are the complete delta from upstream. Applying them to a
pristine upstream checkout reproduces the exact tree the shipped engine was
built from. The series is the source of truth; `scrcpy/` is a convenience
working copy.

## Base commit

| | |
|---|---|
| Upstream | `https://github.com/genymobile/scrcpy.git` |
| Base | `v5.2` (`ac19d5fc2045f05cbeb3b4ba0a8579a28fb242d7`) |
| Delta | 22 files, +690 / -60 |
| Wire protocol | compatible with scrcpy 5.2 |

Upstream v5.0.1..v5.2 already contains the D3D11VA shutdown fix, HiDPI
physical-pixel window sizing, the `NewDisplayCapture` flex-display init-race
guards, the `SO_SNDTIMEO` half-open stall protection, the `AudioPolicy`
unregister-on-stop leak fix, the keyboard/IME/shortcut fixes, the Android 17
launch fix (upstream PR #7055, which the fork previously carried as a local
backport), and the new opt-in **`--vd-desktop-mode`** desktop-display mode
(requires system decorations; Android renders the desktop taskbar/windows on
the virtual display). Those are **not** ours and are not in the patch series.

## Rebuilding the engine

```powershell
git clone https://github.com/genymobile/scrcpy.git scrcpy
cd scrcpy
git checkout v5.2
git am ..\patches\scrcpy-fork\*.patch
```

`git am` is preferred over `git apply`: it preserves the authorship and the
commit messages, and it fails loudly on a conflict instead of leaving a
half-applied tree. Then build the Windows client (cross from Linux/WSL:
`./release/build_windows.sh 64`) and the server jar
(`./gradlew :server:assembleRelease`, JDK 17+ and the Android SDK).
`scrcpy/ANDROIDDEX-FORK.md` documents the same thing from the fork's own point
of view, including why the fork exists.

The rebasing of 2026-12-29 (v5.0.1-dev → v5.2) dropped the fork's local
PR #7055 backport (upstreamed as `dfac7773`) and re-resolved two trivial
conflicts (`app/scrcpy-windows.rc` version bump, `AndroidVersions.java`
constants now `API_36_ANDROID_16`/`API_37_ANDROID_17` from upstream).

## What the patches do

| # | Area | Change |
|---|---|---|
| 0001 | app | Rebrand window/app strings to "Android Dex", add the fork notes |
| 0002 | repo | Drop the local build log from tracking |
| 0003 | `screen.c` | `--flex-display`: stop snapping the SDL window back to the video frame; drive the virtual display from the window size in physical pixels so an embedder can resize it |
| 0004 | `screen.c`, server | Resize-echo guard; `--start-app=&pkg` prefix (`MULTIPLE_TASK \| NEW_DOCUMENT`) so a desktop window and the phone can run the same app independently; emits the machine-readable `ANRDDX display=<id>` line |
| 0005 | docs | Record the (historic) rebase onto `d838d9d` |
| 0006 | `input_manager.c` | Fix shortcut action key-up when the modifier is released first (upstream PR #7151) |
| 0007 | `input_manager.c` | Match the key-up to its key-down for forwarded and swallowed keys (`pending_key.c`, PR #7151, test included) |
| 0008 | docs | Record upstream PR #7055 and #7151 status |
| 0009 | `DisplayManager.java` | On API 34+ virtual displays, build a `VirtualDisplayConfig` and set `ignoreActivitySizeRestrictions` reflectively so an app declaring `resizeableActivity=false` is not letterboxed inside its window |
| 0010 | `cli.c`, `options.c` | `--scroll-step` wheel scaling for the texture path |

Patch 0004 is what the host depends on for the phone-parallel constraint: the
host never passes a bare `--start-app=pkg` for a new window, only the `&`
form, so opening an app on the desktop does not move or force-stop the phone's
instance. Patch 0003 is what `--flex-display` needs to actually fill the
window.

## Regenerating the series

After committing changes in `scrcpy/`, re-export the whole series rather than
adding a patch by hand - filenames are derived from the subjects, so a
regenerated series stays consistent:

```powershell
Remove-Item patches\scrcpy-fork\*.patch
git -C scrcpy format-patch --no-signature -o ..\patches\scrcpy-fork `
  v5.2..HEAD
```

Then commit `patches/scrcpy-fork/` here. Anything uncommitted in `scrcpy/` is
**not** captured by `format-patch` and will be lost on a fresh clone, so commit
before exporting.

A base marker for CI freshness checks lives in `patches/BASE` (one line:
`v5.2 ac19d5fc`). `scripts/check_engine_freshness.ps1` compares it with the
newest upstream tag and reports drift.

## Where the engine binary lives

The built client and server ship in `dist/scrcpy-win64/`, which is also ignored
by git (140 MB of binaries). `scripts/package.ps1` assembles the shipped layout;
`docs/ARCHITECTURE.md` covers how the host locates the engine at runtime.

