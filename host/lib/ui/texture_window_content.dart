import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/desktop_settings_service.dart';
import '../src/stream/scrcpy_stream_client.dart';

/// The printable text a key event should type into the Android app, or
/// null when the event is not a single printable Unicode scalar. Prefers
/// the event's composed [character] (modifier-aware: Shift+8 -> '*'); falls
/// back to the unshifted [keyLabel] only when no character was composed.
/// Multi-character compositions (dead keys/IME) return null, while non-BMP
/// surrogate pairs (emoji) are treated as a single Unicode rune.
String? printableTextForKey({required String? character, required String keyLabel}) {
  if (character != null && character.isNotEmpty) {
    return character.runes.length == 1 ? character : null;
  }
  return keyLabel.runes.length == 1 ? keyLabel : null;
}

/// Maps a Flutter [LogicalKeyboardKey] to an Android `KeyEvent` keycode for
/// non-printable navigation keys and modifier shortcuts (Ctrl+C/V/A/X/Z, etc.).
int? androidKeycodeForLogicalKey(LogicalKeyboardKey key) {
  return switch (key) {
    LogicalKeyboardKey.enter => 66, // KEYCODE_ENTER
    LogicalKeyboardKey.numpadEnter => 104, // KEYCODE_NUMPAD_ENTER
    LogicalKeyboardKey.backspace => 67, // KEYCODE_DEL
    LogicalKeyboardKey.tab => 61, // KEYCODE_TAB
    LogicalKeyboardKey.escape => 111, // KEYCODE_ESCAPE
    LogicalKeyboardKey.arrowLeft => 21,
    LogicalKeyboardKey.arrowRight => 22,
    LogicalKeyboardKey.arrowUp => 19,
    LogicalKeyboardKey.arrowDown => 20,
    LogicalKeyboardKey.home => 122, // KEYCODE_MOVE_HOME
    LogicalKeyboardKey.end => 123, // KEYCODE_MOVE_END
    LogicalKeyboardKey.delete => 112, // KEYCODE_FORWARD_DEL
    LogicalKeyboardKey.insert => 124, // KEYCODE_INSERT
    LogicalKeyboardKey.space => 62, // KEYCODE_SPACE
    LogicalKeyboardKey.pageUp => 92, // KEYCODE_PAGE_UP
    LogicalKeyboardKey.pageDown => 93, // KEYCODE_PAGE_DOWN
    LogicalKeyboardKey.digit0 => 7,
    LogicalKeyboardKey.digit1 => 8,
    LogicalKeyboardKey.digit2 => 9,
    LogicalKeyboardKey.digit3 => 10,
    LogicalKeyboardKey.digit4 => 11,
    LogicalKeyboardKey.digit5 => 12,
    LogicalKeyboardKey.digit6 => 13,
    LogicalKeyboardKey.digit7 => 14,
    LogicalKeyboardKey.digit8 => 15,
    LogicalKeyboardKey.digit9 => 16,
    LogicalKeyboardKey.keyA => 29,
    LogicalKeyboardKey.keyB => 30,
    LogicalKeyboardKey.keyC => 31,
    LogicalKeyboardKey.keyD => 32,
    LogicalKeyboardKey.keyE => 33,
    LogicalKeyboardKey.keyF => 34,
    LogicalKeyboardKey.keyG => 35,
    LogicalKeyboardKey.keyH => 36,
    LogicalKeyboardKey.keyI => 37,
    LogicalKeyboardKey.keyJ => 38,
    LogicalKeyboardKey.keyK => 39,
    LogicalKeyboardKey.keyL => 40,
    LogicalKeyboardKey.keyM => 41,
    LogicalKeyboardKey.keyN => 42,
    LogicalKeyboardKey.keyO => 43,
    LogicalKeyboardKey.keyP => 44,
    LogicalKeyboardKey.keyQ => 45,
    LogicalKeyboardKey.keyR => 46,
    LogicalKeyboardKey.keyS => 47,
    LogicalKeyboardKey.keyT => 48,
    LogicalKeyboardKey.keyU => 49,
    LogicalKeyboardKey.keyV => 50,
    LogicalKeyboardKey.keyW => 51,
    LogicalKeyboardKey.keyX => 52,
    LogicalKeyboardKey.keyY => 53,
    LogicalKeyboardKey.keyZ => 54,
    LogicalKeyboardKey.comma => 55,
    LogicalKeyboardKey.period => 56,
    LogicalKeyboardKey.backquote => 68,
    LogicalKeyboardKey.minus => 69,
    LogicalKeyboardKey.equal => 70,
    LogicalKeyboardKey.bracketLeft => 71,
    LogicalKeyboardKey.bracketRight => 72,
    LogicalKeyboardKey.backslash => 73,
    LogicalKeyboardKey.semicolon => 74,
    LogicalKeyboardKey.quote => 75,
    LogicalKeyboardKey.slash => 76,
    LogicalKeyboardKey.f1 => 131,
    LogicalKeyboardKey.f2 => 132,
    LogicalKeyboardKey.f3 => 133,
    LogicalKeyboardKey.f4 => 134,
    LogicalKeyboardKey.f5 => 135,
    LogicalKeyboardKey.f6 => 136,
    LogicalKeyboardKey.f7 => 137,
    LogicalKeyboardKey.f8 => 138,
    LogicalKeyboardKey.f9 => 139,
    LogicalKeyboardKey.f10 => 140,
    LogicalKeyboardKey.f11 => 141,
    LogicalKeyboardKey.f12 => 142,
    _ => null,
  };
}

/// Phase-3 texture-mode window content: a Flutter [Texture] fed by an
/// in-process scrcpy stream client, with touch/scroll/keyboard injection
/// over the scrcpy control socket (display-targeted).
class TextureWindowContent extends StatefulWidget {
  const TextureWindowContent({
    super.key,
    required this.client,
    required this.textureId,
    this.onPaste,
    this.onCopy,
    this.onCloseWindow,
  });

  final ScrcpyStreamClient client;
  final int textureId;
  final VoidCallback? onPaste;
  final VoidCallback? onCopy;
  final VoidCallback? onCloseWindow;

  @override
  State<TextureWindowContent> createState() => _TextureWindowContentState();
}

class _TextureWindowContentState extends State<TextureWindowContent> {
  final FocusNode _focusNode = FocusNode();
  final Map<int, int> _downPointerButtons = {};
  int _keyRepeat = 0;

  // Wheel smoothing: deltas accumulate here and drain as small scroll
  // events on a 16 ms timer (see onPointerSignal).
  final ScrollSmoother _scrollSmoother = ScrollSmoother();
  Timer? _scrollTimer;
  int _scrollX = 0;
  int _scrollY = 0;
  int _lastHoverMicros = 0;
  int _lastHoverX = -1;
  int _lastHoverY = -1;

  ScrcpyStreamClient get _client => widget.client;

  @override
  void dispose() {
    _scrollTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  int _metaFromKeyboard() {
    final kb = HardwareKeyboard.instance;
    var meta = 0;
    if (kb.isShiftPressed) meta |= 0x1; // AMETA_SHIFT_ON
    if (kb.isAltPressed) meta |= 0x2; // AMETA_ALT_ON
    if (kb.isControlPressed) meta |= 0x1000; // AMETA_CTRL_ON
    if (kb.isMetaPressed) meta |= 0x10000; // AMETA_META_ON
    return meta;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final kb = HardwareKeyboard.instance;
    final isRepeat = event is KeyRepeatEvent;
    final ctrl = kb.isControlPressed;
    final shift = kb.isShiftPressed;
    final alt = kb.isAltPressed;
    final metaDown = kb.isMetaPressed;

    if (event is KeyDownEvent && ctrl && !alt && !metaDown) {
      // Native Ctrl+V (and Ctrl+Shift+V): sync PC clipboard to device & paste
      // atomically over the scrcpy control socket (Unicode/emoji/CJK-safe,
      // works even when Companion is offline).
      if (event.logicalKey == LogicalKeyboardKey.keyV) {
        unawaited(() async {
          final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
          if (text != null && text.isNotEmpty) {
            _client.setClipboard(text, paste: true);
          } else if (shift && widget.onPaste != null) {
            widget.onPaste!.call();
          }
        }());
        return KeyEventResult.handled;
      }
      // Native Ctrl+C (and Ctrl+Shift+C): copy Android selection & pull directly
      // onto the Windows clipboard.
      if (event.logicalKey == LogicalKeyboardKey.keyC) {
        unawaited(() async {
          final text = await _client.requestClipboard(copyKey: 1);
          if (text != null && text.isNotEmpty) {
            await Clipboard.setData(ClipboardData(text: text));
          } else if (shift && widget.onCopy != null) {
            widget.onCopy!.call();
          }
        }());
        return KeyEventResult.handled;
      }
      // Native Ctrl+X: cut Android selection & pull onto the Windows clipboard.
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyX) {
        unawaited(() async {
          final text = await _client.requestClipboard(copyKey: 2);
          if (text != null && text.isNotEmpty) {
            await Clipboard.setData(ClipboardData(text: text));
          }
        }());
        return KeyEventResult.handled;
      }
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyQ && widget.onCloseWindow != null) {
        widget.onCloseWindow!.call();
        return KeyEventResult.handled;
      }
      if (!shift && event.logicalKey == LogicalKeyboardKey.backspace) {
        _client.injectKeycode(action: kActionDown, keycode: 4); // KEYCODE_BACK
        _client.injectKeycode(action: kActionUp, keycode: 4);
        return KeyEventResult.handled;
      }
    }

    // Printable characters go as text so shifted punctuation and unicode
    // are correct on the device (device-side injectChar handles '*').
    // Use event.character, NOT keyLabel: keyLabel is the unshifted legend
    // ('8' for digit8 even with Shift held), while character reflects the
    // modifier/layout state ('*', uppercase letters, non-US glyphs).
    final String? character = switch (event) {
      KeyDownEvent e => e.character,
      KeyRepeatEvent e => e.character,
      _ => null,
    };
    final text = printableTextForKey(character: character, keyLabel: event.logicalKey.keyLabel);
    if (text != null && !ctrl && !alt && !metaDown) {
      if (event is KeyDownEvent || isRepeat) {
        _client.injectText(text);
      }
      return KeyEventResult.handled;
    }
    final code = androidKeycodeForLogicalKey(event.logicalKey);
    if (code == null) return KeyEventResult.ignored;
    final meta = _metaFromKeyboard();
    if (isRepeat) {
      _client.injectKeycode(action: kActionDown, keycode: code, metastate: meta, repeat: ++_keyRepeat);
    } else if (event is KeyDownEvent) {
      _keyRepeat = 0;
      _client.injectKeycode(action: kActionDown, keycode: code, metastate: meta);
    } else if (event is KeyUpEvent) {
      _keyRepeat = 0;
      _client.injectKeycode(action: kActionUp, keycode: code, metastate: meta);
    }
    return KeyEventResult.handled;
  }

  ({int x, int y}) _toVideo(Offset local, Size size) {
    final w = _client.frameWidth;
    final h = _client.frameHeight;
    if (w <= 0 || h <= 0 || size.width <= 0 || size.height <= 0) {
      return (x: 0, y: 0);
    }
    final x = (local.dx / size.width * w).round().clamp(0, w - 1);
    final y = (local.dy / size.height * h).round().clamp(0, h - 1);
    return (x: x, y: y);
  }

  void _drainScroll() {
    final step = _scrollSmoother.drainStep();
    if (step == null) {
      _scrollTimer?.cancel();
      _scrollTimer = null;
      return;
    }
    _client.injectScroll(x: _scrollX, y: _scrollY, hscroll: step.h, vscroll: step.v);
  }

  @override
  Widget build(BuildContext context) {
    // The Listener+LayoutBuilder live INSIDE the AspectRatio so pointer
    // localPositions are relative to the texture box itself. (Wrapping
    // the AspectRatio instead normalized touches by the letterboxed
    // outer area, shifting every touch vertically.)
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _onKey,
      child: ValueListenableBuilder<Size>(
        valueListenable: _client.frameSize,
        builder: (context, frameSize, _) {
          final aspect = frameSize.width > 0 && frameSize.height > 0 ? frameSize.width / frameSize.height : 16 / 9;
          return AspectRatio(
            aspectRatio: aspect,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = constraints.biggest;
                return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            _focusNode.requestFocus();
            // Mouse side Back button (XBUTTON1) -> Android Back.
            if ((e.buttons & kBackMouseButton) != 0) {
              _client.injectKeycode(action: kActionDown, keycode: 4); // KEYCODE_BACK
              _client.injectKeycode(action: kActionUp, keycode: 4);
              return;
            }
            if ((e.buttons & kMiddleMouseButton) != 0) {
              _client.injectKeycode(action: kActionDown, keycode: 3); // KEYCODE_HOME
              _client.injectKeycode(action: kActionUp, keycode: 3);
              return;
            }
            // Right-click forwards as Android secondary mouse button
            // (AMOTION_EVENT_BUTTON_SECONDARY = 2) for native context menus.
            final isSecondary = (e.buttons & kSecondaryMouseButton) != 0;
            final androidBtn = isSecondary ? 2 : 1;
            _downPointerButtons[e.pointer] = androidBtn;
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(
              action: kActionDown,
              pointerId: isSecondary ? -1 : (1000 + e.pointer),
              x: p.x,
              y: p.y,
              pressure: 1.0,
              actionButton: androidBtn,
              buttons: androidBtn,
            );
          },
          onPointerMove: (e) {
            final androidBtn = _downPointerButtons[e.pointer];
            if (androidBtn == null) return;
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(
              action: kActionMove,
              pointerId: androidBtn == 2 ? -1 : (1000 + e.pointer),
              x: p.x,
              y: p.y,
              pressure: 1.0,
              buttons: androidBtn,
            );
          },
          onPointerUp: (e) {
            final androidBtn = _downPointerButtons.remove(e.pointer);
            if (androidBtn == null) return;
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(
              action: kActionUp,
              pointerId: androidBtn == 2 ? -1 : (1000 + e.pointer),
              x: p.x,
              y: p.y,
              pressure: 0.0,
              actionButton: androidBtn,
              buttons: 0,
            );
          },
          onPointerCancel: (e) {
            final androidBtn = _downPointerButtons.remove(e.pointer);
            if (androidBtn == null) return;
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(
              action: kActionUp,
              pointerId: androidBtn == 2 ? -1 : (1000 + e.pointer),
              x: p.x,
              y: p.y,
              pressure: 0.0,
              actionButton: androidBtn,
              buttons: 0,
            );
          },
          onPointerHover: (e) {
            if (_downPointerButtons.isNotEmpty) return;
            final now = DateTime.now().microsecondsSinceEpoch;
            if (now - _lastHoverMicros < 16000) return; // cap at ~60 Hz
            final p = _toVideo(e.localPosition, size);
            if (p.x == _lastHoverX && p.y == _lastHoverY) return;
            _lastHoverMicros = now;
            _lastHoverX = p.x;
            _lastHoverY = p.y;
            _client.injectHover(x: p.x, y: p.y);
          },
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) {
              final p = _toVideo(e.localPosition, size);
              _scrollX = p.x;
              _scrollY = p.y;
              // Flutter reports wheel delta in logical px (120 per notch
              // on Windows). Convert to Android axis units (1.0/notch),
              // scale by the scroll-speed setting, and glide: the
              // smoother emits <=0.25-unit events every 16 ms instead of
              // one full-scale jump per notch.
              final speed = DesktopSettingsService.instance.scrollSpeed;
              _scrollSmoother.add(
                -e.scrollDelta.dx / 120.0 * speed,
                -e.scrollDelta.dy / 120.0 * speed,
              );
              _scrollTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _drainScroll());
            }
          },
                  child: Texture(textureId: widget.textureId, filterQuality: FilterQuality.medium),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
