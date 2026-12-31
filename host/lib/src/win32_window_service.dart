import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' as ffi;
import 'package:ffi/ffi.dart';

/// One attached monitor's work area (physical pixels, virtual-screen coords).
typedef MonitorWorkArea = ({String device, int x, int y, int width, int height});

/// Validate/clamp a saved host-window rect against current monitors.
/// Prefers the monitor recorded at save time; falls back to the monitor
/// containing the rect center, then the first monitor. Returns null when
/// there are no monitors or the rect is implausibly small (caller then
/// keeps the legacy virtual-screen validation). Pure — unit-tested.
({int x, int y, int width, int height})? validatePlacementRect({
  required int x,
  required int y,
  required int width,
  required int height,
  required String savedDevice,
  required List<MonitorWorkArea> monitors,
}) {
  if (monitors.isEmpty || width < 320 || height < 200) return null;
  MonitorWorkArea? target;
  for (final m in monitors) {
    if (m.device == savedDevice && savedDevice.isNotEmpty) {
      target = m;
      break;
    }
  }
  if (target == null) {
    final cx = x + width ~/ 2;
    final cy = y + height ~/ 2;
    for (final m in monitors) {
      if (cx >= m.x && cx < m.x + m.width && cy >= m.y && cy < m.y + m.height) {
        target = m;
        break;
      }
    }
  }
  target ??= monitors.first;
  final w = width < target.width ? width : target.width;
  final h = height < target.height ? height : target.height;
  var nx = x < target.x ? target.x : x;
  final maxX = target.x + target.width - w;
  if (nx > maxX) nx = maxX;
  var ny = y < target.y ? target.y : y;
  final maxY = target.y + target.height - h;
  if (ny > maxY) ny = maxY;
  return (x: nx, y: ny, width: w, height: h);
}

/// Minimal Win32 helper used to embed SDL/scrcpy windows inside the Flutter desktop shell.
///
/// This file intentionally avoids importing private Flutter engine APIs. It locates
/// native top-level windows by process id and uses SetParent + child styles.
class Win32WindowService {
  const Win32WindowService._();

  static final _user32 = DynamicLibrary.open('user32.dll');
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _enumWindows = _user32.lookupFunction<_EnumWindowsNative, _EnumWindows>('EnumWindows');
  static final _getWindowThreadProcessId =
      _user32.lookupFunction<_GetWindowThreadProcessIdNative, _GetWindowThreadProcessId>('GetWindowThreadProcessId');
  static final _isWindowVisible = _user32.lookupFunction<_IsWindowVisibleNative, _IsWindowVisible>('IsWindowVisible');
  static final _getWindowTextLength = _user32.lookupFunction<_GetWindowTextLengthNative, _GetWindowTextLength>('GetWindowTextLengthW');
  static final _getWindowText = _user32.lookupFunction<_GetWindowTextNative, _GetWindowText>('GetWindowTextW');
  static final _setParent = _user32.lookupFunction<_SetParentNative, _SetParent>('SetParent');
  static final _getWindowLongPtr =
      _user32.lookupFunction<_GetWindowLongPtrNative, _GetWindowLongPtr>('GetWindowLongPtrW');
  static final _setWindowLongPtr =
      _user32.lookupFunction<_SetWindowLongPtrNative, _SetWindowLongPtr>('SetWindowLongPtrW');
  static final _setWindowPos = _user32.lookupFunction<_SetWindowPosNative, _SetWindowPos>('SetWindowPos');
  static final _clientToScreen = _user32.lookupFunction<_ClientToScreenNative, _ClientToScreen>('ClientToScreen');
  static final _getClientRect = _user32.lookupFunction<_GetClientRectNative, _GetClientRect>('GetClientRect');
  static final _getWindowRect = _user32.lookupFunction<_GetWindowRectNative, _GetWindowRect>('GetWindowRect');
  static final _showWindow = _user32.lookupFunction<_ShowWindowNative, _ShowWindow>('ShowWindow');
  static final _setForegroundWindow =
      _user32.lookupFunction<_SetForegroundWindowNative, _SetForegroundWindow>('SetForegroundWindow');
  static final _setFocus = _user32.lookupFunction<_SetFocusNative, _SetFocus>('SetFocus');
  static final _postMessage = _user32.lookupFunction<_PostMessageNative, _PostMessage>('PostMessageW');
  static final _createMutexW = _kernel32.lookupFunction<_CreateMutexWNative, _CreateMutexW>('CreateMutexW');
  static final _releaseMutex = _kernel32.lookupFunction<_ReleaseMutexNative, _ReleaseMutex>('ReleaseMutex');
  static final _closeHandle = _kernel32.lookupFunction<_CloseHandleNative, _CloseHandle>('CloseHandle');
  static final _attachThreadInput = _user32.lookupFunction<_AttachThreadInputNative, _AttachThreadInput>('AttachThreadInput');
  static final _getAncestor = _user32.lookupFunction<_GetAncestorNative, _GetAncestor>('GetAncestor');
  static final _setWindowsHookEx = _user32.lookupFunction<_SetWindowsHookExNative, _SetWindowsHookEx>('SetWindowsHookExW');
  static final _unhookWindowsHookEx = _user32.lookupFunction<_UnhookWindowsHookExNative, _UnhookWindowsHookEx>('UnhookWindowsHookEx');
  static final _callNextHookEx = _user32.lookupFunction<_CallNextHookExNative, _CallNextHookEx>('CallNextHookEx');
  static final _getCurrentThreadId = _kernel32.lookupFunction<_GetCurrentThreadIdNative, _GetCurrentThreadId>('GetCurrentThreadId');
  static final _getLastError = _kernel32.lookupFunction<_GetLastErrorNative, _GetLastError>('GetLastError');
  static final _isWindow = _user32.lookupFunction<_IsWindowNative, _IsWindow>('IsWindow');
  static final _enableWindow = _user32.lookupFunction<_EnableWindowNative, _EnableWindow>('EnableWindow');
  static final _windowFromPoint = _user32.lookupFunction<_WindowFromPointNative, _WindowFromPoint>('WindowFromPoint');
  static final _getCurrentProcessId = _kernel32.lookupFunction<_GetCurrentProcessIdNative, _GetCurrentProcessId>('GetCurrentProcessId');
  static final _getSystemMetrics = _user32.lookupFunction<_GetSystemMetricsNative, _GetSystemMetrics>('GetSystemMetrics');
  static final _isIconic = _user32.lookupFunction<_IsIconicNative, _IsIconic>('IsIconic');
  static final _monitorFromWindow = _user32.lookupFunction<_MonitorFromWindowNative, _MonitorFromWindow>('MonitorFromWindow');
  static final _getMonitorInfo = _user32.lookupFunction<_GetMonitorInfoNative, _GetMonitorInfo>('GetMonitorInfoW');
  static final _enumDisplayMonitors = _user32.lookupFunction<_EnumDisplayMonitorsNative, _EnumDisplayMonitors>('EnumDisplayMonitors');
  static final _enumDisplaySettings = _user32.lookupFunction<_EnumDisplaySettingsNative, _EnumDisplaySettings>('EnumDisplaySettingsW');

  static int _enumTargetProcessId = 0;
  static final List<int> _matchedWindows = [];

  static bool get isSupported => Platform.isWindows;

  static int? _singleInstanceMutex;

  /// Returns false if another instance of the app is already running.
  /// Two hosts fight over companion port 18765 and window bounds.
  static bool acquireSingleInstanceMutex() {
    if (!isSupported) return true;
    final name = 'AndroidDesktop-Shell-SingleInstance'.toNativeUtf16();
    try {
      final handle = _createMutexW(0, 0, name.cast());
      final alreadyExists = _getLastError() == _errorAlreadyExists;
      if (handle == 0 || alreadyExists) {
        if (handle != 0) _closeHandle(handle);
        return false;
      }
      _singleInstanceMutex = handle;
      return true;
    } finally {
      calloc.free(name);
    }
  }

  static void releaseSingleInstanceMutex() {
    final handle = _singleInstanceMutex;
    if (handle != null && handle != 0) {
      _releaseMutex(handle);
      _closeHandle(handle);
    }
    _singleInstanceMutex = null;
  }

  static int currentProcessId() => _getCurrentProcessId();

  static bool setWindowEnabled(int hwnd, bool enabled) {
    if (!isSupported || hwnd == 0 || !isLiveChild(hwnd)) return false;
    return _enableWindow(hwnd, enabled ? 1 : 0) != 0;
  }

  static bool bringWindowToForeground(int hwnd) {
    if (!isSupported || hwnd == 0 || !isLiveChild(hwnd)) return false;
    return _setForegroundWindow(hwnd) != 0;
  }

  static int? _cachedHostHwnd;

  /// Host top-level window, memoized. Enumerating windows on every window
  /// move allocated and walked the whole top-level list per frame.
  static int? findHostWindow() {
    final cached = _cachedHostHwnd;
    if (cached != null && _isWindow(cached) != 0) return cached;
    _enumTargetProcessId = _getCurrentProcessId();
    _matchedWindows.clear();
    _enumWindows(Pointer.fromFunction<_EnumWindowsProc>(_enumCallback, 0), 0);
    _cachedHostHwnd = _matchedWindows.isEmpty ? null : _matchedWindows.first;
    return _cachedHostHwnd;
  }

  static int? findWindowForProcess(int processId) {
    _enumTargetProcessId = processId;
    _matchedWindows.clear();
    _enumWindows(Pointer.fromFunction<_EnumWindowsProc>(_enumCallback, 0), 0);
    if (_matchedWindows.isEmpty) return null;
    // Prefer windows that look like scrcpy/Android Desktop surfaces.
    for (final hwnd in _matchedWindows.reversed) {
      final title = windowTitle(hwnd).toLowerCase();
      if (title.contains('android desktop') || title.contains('scrcpy')) {
        return hwnd;
      }
    }
    return _matchedWindows.last;
  }

  static String windowTitle(int hwnd) {
    final length = _getWindowTextLength(hwnd);
    if (length <= 0) return '';
    final buffer = ffi.calloc<Uint16>(length + 1);
    try {
      _getWindowText(hwnd, buffer.cast<Utf16>(), length + 1);
      return buffer.cast<Utf16>().toDartString();
    } finally {
      ffi.calloc.free(buffer);
    }
  }

  static int _enumCallback(int hwnd, int lparam) {
    final pidPointer = ffi.calloc<Uint32>();
    try {
      _getWindowThreadProcessId(hwnd, pidPointer);
      final pid = pidPointer.value;
      if (pid == _enumTargetProcessId && _isWindowVisible(hwnd) != 0) {
        _matchedWindows.add(hwnd);
      }
    } finally {
      ffi.calloc.free(pidPointer);
    }
    return 1;
  }

  static ({int x, int y}) clientOrigin(int hwnd) {
    final point = ffi.calloc<_Point>();
    try {
      point.ref
        ..x = 0
        ..y = 0;
      _clientToScreen(hwnd, point);
      return (x: point.ref.x, y: point.ref.y);
    } finally {
      ffi.calloc.free(point);
    }
  }

  static ({int width, int height}) clientSize(int hwnd) {
    final rect = ffi.calloc<_Rect>();
    try {
      _getClientRect(hwnd, rect);
      return (width: rect.ref.right - rect.ref.left, height: rect.ref.bottom - rect.ref.top);
    } finally {
      ffi.calloc.free(rect);
    }
  }

  static ({int x, int y, int width, int height}) windowRect(int hwnd) {
    final rect = ffi.calloc<_Rect>();
    try {
      _getWindowRect(hwnd, rect);
      return (
        x: rect.ref.left,
        y: rect.ref.top,
        width: rect.ref.right - rect.ref.left,
        height: rect.ref.bottom - rect.ref.top,
      );
    } finally {
      ffi.calloc.free(rect);
    }
  }

  static bool prepareHostWindow(int hostHwnd) {
    if (!isSupported) return false;
    final style = _getWindowLongPtr(hostHwnd, _gwlStyle);
    final desired = style | _wsClipChildren | _wsClipSiblings;
    if (desired == style) return true;
    if (_setWindowLongPtr(hostHwnd, _gwlStyle, desired) == 0) {
      _lastError = _getLastError();
      return false;
    }
    _setWindowPos(hostHwnd, 0, 0, 0, 0, 0, _swpNoMove | _swpNoSize | _swpNoZOrder | _swpNoActivate | _swpFrameChanged);
    return true;
  }

  static bool embedChild(int childHwnd, int parentHwnd, {required int x, required int y, required int width, required int height}) {
    if (!isSupported) return false;
    if (!isLiveChild(childHwnd)) return false;
    final previousStyle = _getWindowLongPtr(childHwnd, _gwlStyle);
    final newStyle = (previousStyle & ~_wsRemoveForChild) | _wsChildVisibleClip;
    _setWindowLongPtr(childHwnd, _gwlStyle, newStyle);

    _setParent(childHwnd, parentHwnd);
    _setWindowPos(
      childHwnd,
      0,
      x,
      y,
      width,
      height,
      _swpShowWindow | _swpNoActivate | _swpFrameChanged | _swpNoZOrder,
    );
    notifyResize(childHwnd, width: width, height: height);
    return true;
  }

  /// Move/resize the child.
  ///
  /// [postSizeEvent] must be false during interactive drags: each synthetic
  /// WM_SIZE makes SDL emit a resize event, which with `--flex-display`
  /// sends a virtual-display resize request — a per-frame capture
  /// reconfigure storm. Post it once, when the drag ends.
  static bool moveChild(int childHwnd, {required int x, required int y, required int width, required int height, bool postSizeEvent = false}) {
    if (!isLiveChild(childHwnd)) return false;
    final moved = _setWindowPos(
          childHwnd,
          0,
          x,
          y,
          width,
          height,
          _swpNoActivate | _swpNoZOrder | _swpShowWindow | _swpFrameChanged,
        ) !=
        0;
    if (moved && postSizeEvent) {
      notifyResize(childHwnd, width: width, height: height);
    }
    return moved;
  }

  /// Ask scrcpy to shut down through its own message loop (WM_CLOSE →
  /// SDL_QUIT) so the client and device server both run their cleanup path.
  static bool postClose(int childHwnd) {
    if (!isSupported || childHwnd == 0 || !isLiveChild(childHwnd)) return false;
    return _postMessage(childHwnd, _wmClose, 0, 0) != 0;
  }

  /// True when [hwnd] is still a live top-level-ish window. Guards every
  /// mutation: if scrcpy dies while the embed loop is running, its HWND can
  /// be destroyed — and Windows recycles handles — so mutating a stale handle
  /// could land on an unrelated window and corrupt the shell.
  static bool isLiveChild(int hwnd) {
    if (!isSupported || hwnd == 0) return false;
    return _isWindow(hwnd) != 0;
  }

  /// Stronger check: the window must still belong to [pid] (the scrcpy
  /// process we launched). Handles can be reused after death; this catches
  /// that case too.
  static bool isLiveChildOf(int hwnd, int pid) {
    if (!isLiveChild(hwnd)) return false;
    final pidBuf = calloc<Uint32>();
    try {
      _getWindowThreadProcessId(hwnd, pidBuf);
      return pidBuf.value == pid;
    } finally {
      calloc.free(pidBuf);
    }
  }

  /// Force SDL to emit WINDOW_RESIZED so scrcpy `--flex-display` can match the host chrome.
  static void notifyResize(int hwnd, {required int width, required int height}) {
    if (!isSupported || width <= 0 || height <= 0) return;
    final client = clientSize(hwnd);
    final cx = client.width > 0 ? client.width : width;
    final cy = client.height > 0 ? client.height : height;
    _postMessage(hwnd, _wmSize, _sizeRestored, _makeLParam(cx, cy));
    _postMessage(hwnd, _wmExitSizeMove, 0, 0);
  }

  static int _makeLParam(int low, int high) => (low & 0xFFFF) | ((high & 0xFFFF) << 16);

  static bool setChildVisible(int childHwnd, bool visible) {
    if (!isLiveChild(childHwnd)) return false;
    return _showWindow(childHwnd, visible ? _swShow : _swHide) != 0;
  }

  static bool bringChildToFront(int childHwnd) {
    if (!isLiveChild(childHwnd)) return false;
    return _setWindowPos(childHwnd, _hwndTop, 0, 0, 0, 0, _swpNoMove | _swpNoSize | _swpShowWindow | _swpNoActivate) != 0;
  }

  static bool focusChild(int childHwnd) => applyForeignFocus(childHwnd);

  /// Cross-process keyboard focus.
  ///
  /// The scrcpy SDL window lives in another process/thread. Plain SetFocus
  /// from the Flutter thread is ignored across input queues, so Windows keeps
  /// keyboard input inside the Flutter host. AttachThreadInput bridges the
  /// two queues so the SDL window can actually own keyboard focus and forward
  /// keystrokes to the Android device.
  static bool applyForeignFocus(int childHwnd) {
    if (!isSupported || childHwnd == 0 || !isLiveChild(childHwnd)) return false;
    final childThread = _threadIdOf(childHwnd);
    final currentThread = _getCurrentThreadId();
    if (childThread == 0 || childThread == currentThread) {
      return _setFocus(childHwnd) != 0;
    }
    final attached = _attachThreadInput(currentThread, childThread, 1) != 0;
    final root = _getAncestor(childHwnd, _gaRoot);
    if (root != 0) {
      _setForegroundWindow(root);
    }
    final result = _setFocus(childHwnd) != 0;
    if (attached) {
      _attachThreadInput(currentThread, childThread, 0);
    }
    return result;
  }

  // --- Low-level mouse hook: route click focus to the embedded SDL child ---

  static int? _mouseHook;
  static int _pendingFocusHwnd = 0;
  static final _focusRects = <int, List<int>>{};

  static bool get isKeyboardFocusBridgeInstalled => _mouseHook != null;

  // Hook liveness/health for diagnostics + watchdog. _lastHookEventMicros is
  // stamped on every button event the hook sees; if Windows silently drops
  // the LL hook (LowLevelHooksTimeout), events stop and ensure* reinstalls.
  static int _hookEventCount = 0;
  static int _lastHookEventMicros = 0;
  static int _focusTransferCount = 0;
  static DateTime? _lastFocusTransferAt;

  static String get keyboardBridgeStatus {
    if (!isSupported) return 'keyboardBridge=unsupported platform';
    if (_mouseHook == null) return 'keyboardBridge=NOT INSTALLED (typing in app windows will not work)';
    final lastSecs = _lastHookEventMicros == 0 ? -1 : (DateTime.now().microsecondsSinceEpoch - _lastHookEventMicros) ~/ 1000000;
    return 'keyboardBridge=installed hook=$_mouseHook events=$_hookEventCount lastEventAge=${lastSecs}s rects=${_focusRects.length} transfers=$_focusTransferCount lastTransfer=${_lastFocusTransferAt?.toIso8601String() ?? 'never'}';
  }

  /// Install the bridge if needed; reinstall if Windows appears to have
  /// silently dropped the LL hook (no button event seen for >30s). Safe to
  /// call every timer tick: the common path is a couple of field reads.
  static void ensureKeyboardFocusBridge(int hostHwnd) {
    if (!isSupported) return;
    if (_mouseHook == null) {
      installKeyboardFocusBridge(hostHwnd);
      return;
    }
    final last = _lastHookEventMicros;
    if (last != 0 && DateTime.now().microsecondsSinceEpoch - last > 30 * 1000000) {
      final hook = _mouseHook;
      _mouseHook = null;
      if (hook != null) _unhookWindowsHookEx(hook);
      installKeyboardFocusBridge(hostHwnd);
    }
  }

  /// Full virtual-screen rect (all monitors, negative origin allowed).
  static ({int x, int y, int width, int height}) virtualScreenRect() {
    return (
      x: _getSystemMetrics(76), // SM_XVIRTUALSCREEN
      y: _getSystemMetrics(77), // SM_YVIRTUALSCREEN
      width: _getSystemMetrics(78), // SM_CXVIRTUALSCREEN
      height: _getSystemMetrics(79), // SM_CYVIRTUALSCREEN
    );
  }

  /// True when the host window is minimized (iconic). Used to pause texture
  /// streams that would otherwise keep decoding off-screen frames.
  static bool hostIsIconic() {
    if (!isSupported) return false;
    final host = findHostWindow();
    return host != null && _isIconic(host);
  }

  static String _utf16Device(Pointer<_MonitorInfoEx> info) {
    final units = <int>[];
    for (var i = 0; i < 32; i++) {
      final u = info.ref.szDevice[i];
      if (u == 0) break;
      units.add(u);
    }
    return String.fromCharCodes(units);
  }

  static final _collectedMonitors = <MonitorWorkArea>[];

  static bool _monitorEnumProc(int hMonitor, int hdc, Pointer<_Rect> rect, int data) {
    final info = ffi.calloc<_MonitorInfoEx>();
    try {
      info.ref.cbSize = sizeOf<_MonitorInfoEx>();
      if (_getMonitorInfo(hMonitor, info)) {
        _collectedMonitors.add((
          device: _utf16Device(info),
          x: info.ref.rcWork.left,
          y: info.ref.rcWork.top,
          width: info.ref.rcWork.right - info.ref.rcWork.left,
          height: info.ref.rcWork.bottom - info.ref.rcWork.top,
        ));
      }
    } catch (_) {} finally {
      ffi.calloc.free(info);
    }
    return true;
  }

  /// All attached monitors with work areas (virtual-screen coords).
  static List<MonitorWorkArea> monitors() {
    if (!isSupported) return const [];
    _collectedMonitors.clear();
    try {
      _enumDisplayMonitors(0, Pointer<_Rect>.fromAddress(0), Pointer.fromFunction<_MonitorEnumProcNative>(_monitorEnumProc, true), 0);
    } catch (_) {
      return const [];
    }
    return List.unmodifiable(_collectedMonitors);
  }

  /// Device name (e.g. `\\.\DISPLAY2`) of the monitor a window sits on.
  static String monitorDeviceForWindow(int hwnd) {
    if (!isSupported || hwnd == 0) return '';
    try {
      final hMonitor = _monitorFromWindow(hwnd, 2); // MONITOR_DEFAULTTONEAREST
      if (hMonitor == 0) return '';
      final info = ffi.calloc<_MonitorInfoEx>();
      try {
        info.ref.cbSize = sizeOf<_MonitorInfoEx>();
        return _getMonitorInfo(hMonitor, info) ? _utf16Device(info) : '';
      } finally {
        ffi.calloc.free(info);
      }
    } catch (_) {
      return '';
    }
  }

  /// Current refresh rate (Hz) of the monitor with this device name
  /// (e.g. `\\.\DISPLAY2`), or 0 when unavailable. Reads dmDisplayFrequency
  /// (byte offset 184 in DEVMODEW) from a raw 220-byte buffer — only the
  /// fields up to dmDisplayFrequency must be laid out correctly.
  static int refreshRateForDevice(String device) {
    if (!isSupported || device.isEmpty) return 0;
    final name = ffi.calloc<Uint16>(device.length + 1);
    final devMode = ffi.calloc<Uint8>(220);
    try {
      for (var i = 0; i < device.length; i++) {
        name[i] = device.codeUnitAt(i);
      }
      name[device.length] = 0;
      (devMode.cast<Uint16>() + 34).value = 220; // dmSize
      // ENUM_CURRENT_SETTINGS (-1) as DWORD.
      if (!_enumDisplaySettings(name, 0xFFFFFFFF, devMode)) return 0;
      return (devMode.cast<Uint32>() + 46).value; // dmDisplayFrequency
    } catch (_) {
      return 0;
    } finally {
      ffi.calloc.free(name);
      ffi.calloc.free(devMode);
    }
  }

  /// Refresh rate of the monitor hosting [hwnd], or 0 when unavailable.
  static int refreshRateForWindow(int hwnd) {
    if (!isSupported || hwnd == 0) return 0;
    return refreshRateForDevice(monitorDeviceForWindow(hwnd));
  }

  /// Move/resize any window (used to restore the host window itself).
  static bool moveTopLevelWindow(int hwnd, int x, int y, int width, int height) {
    if (!isSupported || hwnd == 0) return false;
    return _setWindowPos(hwnd, 0, x, y, width, height, _swpShowWindow | _swpNoZOrder) != 0;
  }

  static void installKeyboardFocusBridge(int hostHwnd) {
    if (!isSupported || _mouseHook != null) return;
    _mouseHook = _setWindowsHookEx(_whMouseLl, Pointer.fromFunction<_MouseHookProcNative>(_mouseHookProc, 0), 0, 0);
    _lastHookEventMicros = DateTime.now().microsecondsSinceEpoch;
  }

  /// A focus target requested from inside the mouse hook, if any.
  ///
  /// The hook itself must return fast: calling AttachThreadInput/
  /// SetForegroundWindow inside a low-level hook risks exceeding
  /// LowLevelHooksTimeout, after which Windows silently drops the hook and
  /// keyboard input dies. So the hook only records the target and wakes the
  /// host message loop; the actual focus transfer happens here, on the
  /// UI-isolate timer that calls [takePendingFocus].
  static int takePendingFocus() {
    final hwnd = _pendingFocusHwnd;
    _pendingFocusHwnd = 0;
    return hwnd;
  }

  /// Drain and apply a pending focus request. Returns true when a target was
  /// focused.
  static bool drainPendingFocus() {
    final hwnd = takePendingFocus();
    if (hwnd == 0) return false;
    final ok = applyForeignFocus(hwnd);
    if (ok) {
      _focusTransferCount++;
      _lastFocusTransferAt = DateTime.now();
    }
    return ok;
  }

  static void disposeKeyboardFocusBridge() {
    final hook = _mouseHook;
    if (hook != null) {
      _unhookWindowsHookEx(hook);
      _mouseHook = null;
    }
    _focusRects.clear();
    _pendingFocusHwnd = 0;
  }

  static void setFocusTarget(int hwnd, {required int left, required int top, required int right, required int bottom}) {
    _focusRects[hwnd] = [left, top, right, bottom];
  }

  static void removeFocusTarget(int hwnd) => _focusRects.remove(hwnd);

  static int _mouseHookProc(int nCode, int wParam, int lParam) {
    if (nCode >= 0 &&
        (wParam == _wmLButtonDown || wParam == _wmLButtonUp || wParam == _wmRButtonDown || wParam == _wmRButtonUp)) {
      _hookEventCount++;
      _lastHookEventMicros = DateTime.now().microsecondsSinceEpoch;
    }
    if (nCode >= 0 && (wParam == _wmLButtonDown || wParam == _wmRButtonDown) && _focusRects.isNotEmpty) {
      final info = Pointer<_MsllHookStruct>.fromAddress(lParam).ref;
      int? hitRoot;
      int hitHwnd = 0;
      final pt = ffi.calloc<_Point>();
      try {
        pt.ref
          ..x = info.x
          ..y = info.y;
        hitHwnd = _windowFromPoint(pt.ref);
        if (hitHwnd != 0) {
          hitRoot = _getAncestor(hitHwnd, _gaRoot);
          if (hitRoot == 0) hitRoot = hitHwnd;
        }
      } finally {
        ffi.calloc.free(pt);
      }
      for (final entry in _focusRects.entries) {
        final r = entry.value;
        if (info.x >= r[0] && info.x < r[2] && info.y >= r[1] && info.y < r[3]) {
          // Only steal focus if the visible window at the cursor actually
          // belongs to this embedded child / host window (avoid stealing focus
          // when clicking an overlapping window above Android Desktop).
          if (hitHwnd != 0 && hitHwnd != entry.key) {
            final targetRoot = _getAncestor(entry.key, _gaRoot);
            final expectedRoot = targetRoot != 0 ? targetRoot : entry.key;
            if (hitRoot != null && hitRoot != expectedRoot) {
              continue;
            }
          }
          // Record only; the focus transfer itself happens outside the hook
          // (see takePendingFocus). A one-shot timer runs it right after the
          // hook returns, so no perpetual polling timer is needed.
          _pendingFocusHwnd = entry.key;
          Timer(const Duration(milliseconds: 5), drainPendingFocus);
          break;
        }
      }
    }
    return _callNextHookEx(0, nCode, wParam, lParam);
  }

  static int _threadIdOf(int hwnd) {
    final pid = ffi.calloc<Uint32>();
    try {
      return _getWindowThreadProcessId(hwnd, pid);
    } finally {
      ffi.calloc.free(pid);
    }
  }

  static int _lastError = 0;
  static int get lastError => _lastError;

  // Win32 constants.
  static const _gwlStyle = -16;
  static const _wsChild = 0x40000000;
  static const _wsPopup = 0x80000000;
  static const _wsVisible = 0x10000000;
  static const _wsClipSiblings = 0x04000000;
  static const _wsClipChildren = 0x02000000;
  static const _wsCaption = 0x00C00000;
  static const _wsBorder = 0x00800000;
  static const _wsSysMenu = 0x00080000;
  static const _wsThickFrame = 0x00040000;
  static const _wsMinMax = 0x00030000;
  static const _wsRemoveForChild = _wsPopup | _wsCaption | _wsBorder | _wsSysMenu | _wsThickFrame | _wsMinMax;
  static const _wsChildVisibleClip = _wsChild | _wsVisible | _wsClipSiblings | _wsClipChildren;
  static const _hwndTop = 0;
  static const _swpNoSize = 0x0001;
  static const _swpNoMove = 0x0002;
  static const _swpNoZOrder = 0x0004;
  static const _swpNoActivate = 0x0010;
  static const _swpFrameChanged = 0x0020;
  static const _swpShowWindow = 0x0040;
  static const _swShow = 5;
  static const _swHide = 0;
  static const _wmSize = 0x0005;
  static const _wmClose = 0x0010;
  static const _wmExitSizeMove = 0x0232;
  static const _errorAlreadyExists = 183;
  static const _sizeRestored = 0;
  static const _whMouseLl = 14;
  static const _wmLButtonDown = 0x0201;
  static const _wmLButtonUp = 0x0202;
  static const _wmRButtonDown = 0x0204;
  static const _wmRButtonUp = 0x0205;
  static const _gaRoot = 2;
}

typedef _EnumWindowsProc = Int32 Function(IntPtr hwnd, IntPtr lParam);
typedef _EnumWindowsNative = Int32 Function(Pointer<NativeFunction<_EnumWindowsProc>> lpEnumFunc, IntPtr lParam);
typedef _EnumWindows = int Function(Pointer<NativeFunction<_EnumWindowsProc>> lpEnumFunc, int lParam);

typedef _GetWindowThreadProcessIdNative = Uint32 Function(IntPtr hWnd, Pointer<Uint32> lpdwProcessId);
typedef _GetWindowThreadProcessId = int Function(int hWnd, Pointer<Uint32> lpdwProcessId);

typedef _IsWindowVisibleNative = Int32 Function(IntPtr hWnd);
typedef _IsWindowVisible = int Function(int hWnd);

typedef _GetWindowTextLengthNative = Int32 Function(IntPtr hWnd);
typedef _GetWindowTextLength = int Function(int hWnd);

typedef _GetWindowTextNative = Int32 Function(IntPtr hWnd, Pointer<Utf16> lpString, Int32 nMaxCount);
typedef _GetWindowText = int Function(int hWnd, Pointer<Utf16> lpString, int nMaxCount);

typedef _SetParentNative = IntPtr Function(IntPtr hWndChild, IntPtr hWndNewParent);
typedef _SetParent = int Function(int hWndChild, int hWndNewParent);

typedef _GetWindowLongPtrNative = Int64 Function(IntPtr hWnd, Int32 nIndex);
typedef _GetWindowLongPtr = int Function(int hWnd, int nIndex);

typedef _SetWindowLongPtrNative = Int64 Function(IntPtr hWnd, Int32 nIndex, Int64 dwNewLong);
typedef _SetWindowLongPtr = int Function(int hWnd, int nIndex, int dwNewLong);

typedef _SetWindowPosNative = Int32 Function(IntPtr hWnd, IntPtr hWndInsertAfter, Int32 x, Int32 y, Int32 cx, Int32 cy, Uint32 uFlags);
typedef _SetWindowPos = int Function(int hWnd, int hWndInsertAfter, int x, int y, int cx, int cy, int flags);

typedef _ClientToScreenNative = Int32 Function(IntPtr hWnd, Pointer<_Point> lpPoint);
typedef _ClientToScreen = int Function(int hWnd, Pointer<_Point> point);

typedef _GetClientRectNative = Int32 Function(IntPtr hWnd, Pointer<_Rect> lpRect);
typedef _GetClientRect = int Function(int hWnd, Pointer<_Rect> rect);

typedef _GetWindowRectNative = Int32 Function(IntPtr hWnd, Pointer<_Rect> lpRect);
typedef _GetWindowRect = int Function(int hWnd, Pointer<_Rect> rect);
typedef _IsIconicNative = Bool Function(IntPtr hWnd);
typedef _IsIconic = bool Function(int hWnd);
typedef _MonitorFromWindowNative = IntPtr Function(IntPtr hWnd, Uint32 dwFlags);
typedef _MonitorFromWindow = int Function(int hWnd, int dwFlags);
typedef _GetMonitorInfoNative = Bool Function(IntPtr hMonitor, Pointer<_MonitorInfoEx> lpmi);
typedef _GetMonitorInfo = bool Function(int hMonitor, Pointer<_MonitorInfoEx> lpmi);
typedef _MonitorEnumProcNative = Bool Function(IntPtr hMonitor, IntPtr hdcMonitor, Pointer<_Rect> lprcMonitor, IntPtr dwData);
typedef _EnumDisplayMonitorsNative = Bool Function(IntPtr hdc, Pointer<_Rect> lprcClip, Pointer<NativeFunction<_MonitorEnumProcNative>> lpfnEnum, IntPtr dwData);
typedef _EnumDisplayMonitors = bool Function(int hdc, Pointer<_Rect> lprcClip, Pointer<NativeFunction<_MonitorEnumProcNative>> lpfnEnum, int dwData);
typedef _EnumDisplaySettingsNative = Bool Function(Pointer<Uint16> lpszDeviceName, Uint32 iModeNum, Pointer<Uint8> lpDevMode);
typedef _EnumDisplaySettings = bool Function(Pointer<Uint16> lpszDeviceName, int iModeNum, Pointer<Uint8> lpDevMode);

typedef _ShowWindowNative = Int32 Function(IntPtr hWnd, Int32 nCmdShow);
typedef _ShowWindow = int Function(int hWnd, int nCmdShow);

typedef _SetForegroundWindowNative = Int32 Function(IntPtr hWnd);
typedef _SetForegroundWindow = int Function(int hWnd);

typedef _SetFocusNative = IntPtr Function(IntPtr hWnd);
typedef _SetFocus = int Function(int hWnd);

typedef _PostMessageNative = Int32 Function(IntPtr hWnd, Uint32 msg, IntPtr wParam, IntPtr lParam);
typedef _PostMessage = int Function(int hWnd, int msg, int wParam, int lParam);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastError = int Function();

typedef _IsWindowNative = Int32 Function(IntPtr hWnd);
typedef _IsWindow = int Function(int hWnd);

typedef _EnableWindowNative = Int32 Function(IntPtr hWnd, Int32 bEnable);
typedef _EnableWindow = int Function(int hWnd, int bEnable);

typedef _WindowFromPointNative = IntPtr Function(_Point point);
typedef _WindowFromPoint = int Function(_Point point);

typedef _GetCurrentProcessIdNative = Uint32 Function();
typedef _GetCurrentProcessId = int Function();

typedef _GetSystemMetricsNative = Int32 Function(Int32 nIndex);
typedef _GetSystemMetrics = int Function(int nIndex);

typedef _GetCurrentThreadIdNative = Uint32 Function();
typedef _GetCurrentThreadId = int Function();

typedef _AttachThreadInputNative = Int32 Function(Uint32 idAttach, Uint32 idAttachTo, Int32 fAttach);
typedef _AttachThreadInput = int Function(int idAttach, int idAttachTo, int fAttach);

typedef _GetAncestorNative = IntPtr Function(IntPtr hWnd, Uint32 gaFlags);
typedef _GetAncestor = int Function(int hWnd, int gaFlags);

typedef _MouseHookProcNative = IntPtr Function(Int32 nCode, IntPtr wParam, IntPtr lParam);

typedef _SetWindowsHookExNative = IntPtr Function(Int32 idHook, Pointer<NativeFunction<_MouseHookProcNative>> lpfn, IntPtr hMod, Uint32 dwThreadId);
typedef _SetWindowsHookEx = int Function(int idHook, Pointer<NativeFunction<_MouseHookProcNative>> lpfn, int hMod, int dwThreadId);

typedef _UnhookWindowsHookExNative = Int32 Function(IntPtr hhk);
typedef _UnhookWindowsHookEx = int Function(int hhk);

typedef _CreateMutexWNative = IntPtr Function(IntPtr lpMutexAttributes, Int32 bInitialOwner, Pointer<Utf16> lpName);
typedef _CreateMutexW = int Function(int lpMutexAttributes, int bInitialOwner, Pointer<Utf16> lpName);

typedef _ReleaseMutexNative = Int32 Function(IntPtr hMutex);
typedef _ReleaseMutex = int Function(int hMutex);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandle = int Function(int hObject);

typedef _CallNextHookExNative = IntPtr Function(IntPtr hhk, Int32 nCode, IntPtr wParam, IntPtr lParam);
typedef _CallNextHookEx = int Function(int hhk, int nCode, int wParam, int lParam);

final class _Point extends Struct {
  @Int32()
  external int x;

  @Int32()
  external int y;
}

final class _MonitorInfoEx extends Struct {
  @Uint32()
  external int cbSize;

  external _Rect rcMonitor;

  external _Rect rcWork;

  @Uint32()
  external int dwFlags;

  @Array(32)
  external Array<Uint16> szDevice;
}

final class _Rect extends Struct {
  @Int32()
  external int left;

  @Int32()
  external int top;

  @Int32()
  external int right;

  @Int32()
  external int bottom;
}

/// MSLLHOOKSTRUCT (low-level mouse hook payload).
final class _MsllHookStruct extends Struct {
  @Int32()
  external int x;

  @Int32()
  external int y;

  @Uint32()
  external int mouseData;

  @Uint32()
  external int flags;

  @Uint32()
  external int time;

  @IntPtr()
  external int dwExtraInfo;
}
