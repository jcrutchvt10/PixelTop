# The vendored scrcpy engine

`scrcpy/` is a fork of [Genymobile scrcpy](https://github.com/genymobile/scrcpy)
and it is **not tracked by this repository**. It is a separate git clone with its
own history, listed in the root `.gitignore`.

That is deliberate. The fork carries 10 commits and roughly 740 MB of build
output; committing it would either bloat this repository or force a submodule,
and a submodule would break the one thing this layout must guarantee — that a
clone of *this* repo can rebuild the engine with no network access to a private
remote.

So the fork is stored as a **patch series** instead:

```
patches/scrcpy-fork/0001-*.patch … 0010-*.patch
```

Those ten patches are the complete delta from upstream. Applying them to a
pristine upstream checkout reproduces the exact tree the shipped engine was
built from. The series is the source of truth; `scrcpy/` is a convenience
working copy.

## Base commit

| | |
|---|---|
| Upstream | `https://github.com/genymobile/scrcpy.git` |
| Base | `d838d9d07d7dbd2a6a3f20c82b4eec463346f6ab` (`origin/dev`, post-v5.0.1) |
| Delta | 17 files, +623 / −59 |
| Wire protocol | compatible with scrcpy 5.0.1 |

Upstream `dev` at that commit already contains the D3D11VA shutdown fix, HiDPI
physical-pixel window sizing, the `NewDisplayCapture` flex-display init-race
guards, the `SO_SNDTIMEO` half-open stall protection, the `AudioPolicy`
unregister-on-stop leak fix, and the keyboard/IME/shortcut fixes. Those are
**not** ours and are not in the patch series.

## Rebuilding the engine

```powershell
git clone https://github.com/genymobile/scrcpy.git scrcpy
cd scrcpy
git checkout d838d9d07d7dbd2a6a3f20c82b4eec463346f6ab
git am ..\patches\scrcpy-fork\*.patch
```

`git am` is preferred over `git apply`: it preserves the authorship and the
commit messages, and it fails loudly on a conflict instead of leaving a
half-applied tree. Then build the Windows client and the server jar as described
in `scrcpy/BUILD.md` and cross-compile for Windows (the shipped binaries in
`dist/scrcpy-win64/` were produced with a Kali/Debian-style MinGW toolchain).

`scrcpy/ANDROIDDEX-FORK.md` documents the same thing from the fork's own point of
view, including why the fork exists.

## What the patches do

| # | Area | Change |
|---|---|---|
| 0001 | app | Rebrand window/app strings to "Android Dex", add the fork notes |
| 0002 | repo | Drop the local build log from tracking |
| 0003 | `screen.c` | `--flex-display`: stop snapping the SDL window back to the video frame; drive the virtual display from the window size in physical pixels so an embedder can resize it |
| 0004 | `screen.c`, server | Resize-echo guard; `--start-app=&pkg` prefix (`MULTIPLE_TASK \| NEW_DOCUMENT`) so a desktop window and the phone can run the same app independently |
| 0005 | docs | Record the rebase onto `d838d9d` |
| 0006 | server | Upstream PR #7055 — launch apps on decorated (virtual) displays |
| 0007 | `input_manager.c` | Fix shortcut action key-up when the modifier is released first |
| 0008 | `input_manager.c` | Match the key-up to its key-down for forwarded and swallowed keys (`pending_key.c`) |
| 0009 | docs | Record upstream PR #7055 and #7151 |
| 0010 | `DisplayManager.java` | Build API 34+ virtual displays from a `VirtualDisplayConfig`, and on API 36+ set `ignoreActivitySizeRestrictions` reflectively, so an app that declares `resizeableActivity=false` is not letterboxed inside its window |

Patch 0004 is what the host depends on for the phone-parallel constraint: the
host never passes a bare `--start-app=pkg` for a new window, only the `&`
form, so opening an app on the desktop does not move or force-stop the phone's
instance. Patch 0003 and 0010 are what `--flex-display` needs to actually fill
the window.

## Regenerating the series

After committing changes in `scrcpy/`, re-export the whole series rather than
adding a patch by hand — filenames are derived from the subjects, so a
regenerated series stays consistent:

```powershell
Remove-Item patches\scrcpy-fork\*.patch
git -C scrcpy format-patch --no-signature -o ..\patches\scrcpy-fork `
  d838d9d07d7dbd2a6a3f20c82b4eec463346f6ab..HEAD
```

Then commit `patches/scrcpy-fork/` here. Anything uncommitted in `scrcpy/` is
**not** captured by `format-patch` and will be lost on a fresh clone, so commit
before exporting.

## Where the engine binary lives

The built client and server ship in `dist/scrcpy-win64/`, which is also ignored
by git (140 MB of binaries). `scripts/package.ps1` assembles the shipped layout;
`docs/ARCHITECTURE.md` covers how the host locates the engine at runtime.
