import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/desktop_settings_service.dart';
import '../src/stream/scrcpy_stream_client.dart';

/// The printable text a key event should type into the Android app, or
/// null when the event is not a single printable character. Prefers the
/// event's composed [character] (modifier-aware: Shift+8 -> '*'); falls
/// back to the unshifted [keyLabel] only when no character was composed.
/// Multi-character compositions (dead keys/IME) return null.
String? printableTextForKey({required String? character, required String keyLabel}) {
  if (character != null && character.isNotEmpty) {
    return character.length == 1 ? character : null;
  }
  return keyLabel.length == 1 ? keyLabel : null;
}

/// Phase-3 texture-mode window content: a Flutter [Texture] fed by an
/// in-process scrcpy stream client, with touch/scroll/keyboard injection
/// over the scrcpy control socket (display-targeted).
class TextureWindowContent extends StatefulWidget {
  const TextureWindowContent({super.key, required this.client, required this.textureId});

  final ScrcpyStreamClient client;
  final int textureId;

  @override
  State<TextureWindowContent> createState() => _TextureWindowContentState();
}

class _TextureWindowContentState extends State<TextureWindowContent> {
  final FocusNode _focusNode = FocusNode();
  final Set<int> _downPointers = {};
  int _keyRepeat = 0;

  // Wheel smoothing: deltas accumulate here and drain as small scroll
  // events on a 16 ms timer (see onPointerSignal).
  final ScrollSmoother _scrollSmoother = ScrollSmoother();
  Timer? _scrollTimer;
  int _scrollX = 0;
  int _scrollY = 0;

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

  /// Android keycode for non-printable keys; null = let Flutter handle it.
  int? _androidKeycode(LogicalKeyboardKey key) {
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
      _ => null,
    };
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final kb = HardwareKeyboard.instance;
    final isRepeat = event is KeyRepeatEvent;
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
    if (text != null && !kb.isControlPressed && !kb.isAltPressed && !kb.isMetaPressed) {
      if (event is KeyDownEvent || isRepeat) {
        _client.injectText(text);
      }
      return KeyEventResult.handled;
    }
    final code = _androidKeycode(event.logicalKey);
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
            _downPointers.add(e.pointer);
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(action: kActionDown, pointerId: 1000 + e.pointer, x: p.x, y: p.y, pressure: 1.0);
          },
          onPointerMove: (e) {
            if (!_downPointers.contains(e.pointer)) return;
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(action: kActionMove, pointerId: 1000 + e.pointer, x: p.x, y: p.y, pressure: 1.0);
          },
          onPointerUp: (e) {
            _downPointers.remove(e.pointer);
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(action: kActionUp, pointerId: 1000 + e.pointer, x: p.x, y: p.y, pressure: 0.0);
          },
          onPointerCancel: (e) {
            _downPointers.remove(e.pointer);
            final p = _toVideo(e.localPosition, size);
            _client.injectTouch(action: kActionUp, pointerId: 1000 + e.pointer, x: p.x, y: p.y, pressure: 0.0);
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
