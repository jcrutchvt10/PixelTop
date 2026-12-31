import 'package:androidex_host/ui/embedded_window_layer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

WindowBounds bounds(double x, double y, double w, double h, {bool maximized = false}) =>
    WindowBounds(x: x, y: y, width: w, height: h, maximized: maximized);

void main() {
  group('physicalRectForBounds', () {
    test('insets by title + frame, scales by dpr', () {
      // bounds 100,50 800x500 at dpr 2: content x=(100+14)*2, y=(50+38)*2,
      // w=(800-28)*2, h=(500-38-14)*2 — all even already.
      final r = physicalRectForBounds(bounds(100, 50, 800, 500), 2.0);
      expect(r.x, 228);
      expect(r.y, 176);
      expect(r.width, 1544);
      expect(r.height, 896);
    });

    test('odd sizes are even-clamped (encoder alignment)', () {
      final r = physicalRectForBounds(bounds(0, 0, 801, 501), 1.0);
      expect(r.width % 2, 0);
      expect(r.height % 2, 0);
      expect(r.width, 772); // 801-28=773 -> 772
    });

    test('tiny bounds clamp to minimum 2px content', () {
      final r = physicalRectForBounds(bounds(0, 0, 20, 50), 1.0);
      expect(r.width, 2);
      expect(r.height, 2);
    });
  });

  group('texturePhysicalSizeForBounds', () {
    test('uses full width and height minus title bar (no frame inset), scaled by dpr', () {
      // bounds 800x500 at dpr 1.5 -> width=1200, height=(500-38)*1.5=693 -> 692 (even)
      final sz = texturePhysicalSizeForBounds(bounds(100, 50, 800, 500), 1.5);
      expect(sz.width, 1200);
      expect(sz.height, 692);
    });

    test('matches exact 1:1 physical pixels at 200% DPI', () {
      final sz = texturePhysicalSizeForBounds(bounds(0, 0, 960, 540), 2.0);
      expect(sz.width, 1920);
      expect(sz.height, (540 - 38) * 2);
    });
  });

  group('computeResizedBounds', () {
    final start = bounds(100, 100, 800, 500);
    const canvas = Size(1600, 900);

    test('right edge drag grows width, origin fixed', () {
      final r = computeResizedBounds(start: start, delta: const Offset(50, 0), edges: kWindowEdgeRight, canvas: canvas);
      expect(r.x, 100);
      expect(r.width, 850);
    });

    test('left edge drag keeps right edge fixed', () {
      final r = computeResizedBounds(start: start, delta: const Offset(60, 0), edges: kWindowEdgeLeft, canvas: canvas);
      expect(r.width, 740);
      expect(r.x + r.width, 900); // right edge unchanged
    });

    test('corner drag applies both axes', () {
      final r = computeResizedBounds(
          start: start, delta: const Offset(40, 30), edges: kWindowEdgeBottom | kWindowEdgeRight, canvas: canvas);
      expect(r.width, 840);
      expect(r.height, 530);
    });

    test('minimum size clamp holds opposite edge fixed', () {
      final r = computeResizedBounds(start: start, delta: const Offset(2000, 0), edges: kWindowEdgeLeft, canvas: canvas);
      expect(r.width, 480);
      expect(r.x + r.width, 900);
    });

    test('position clamped inside canvas', () {
      final r = computeResizedBounds(
          start: start, delta: const Offset(5000, 5000), edges: kWindowEdgeBottom | kWindowEdgeRight, canvas: canvas);
      expect(r.x + r.width, lessThanOrEqualTo(1600));
      expect(r.y + r.height, lessThanOrEqualTo(900));
    });
  });

  group('snap', () {
    const canvas = Size(1600, 900);

    test('top edge -> maximize', () {
      expect(snapKindFor(bounds(100, 0, 800, 500), canvas), WindowSnapKind.maximize);
      expect(snapKindFor(bounds(100, 1, 800, 500), canvas), WindowSnapKind.maximize);
    });

    test('left edge -> leftHalf with half width at x=0', () {
      final b = bounds(0, 100, 800, 500);
      expect(snapKindFor(b, canvas), WindowSnapKind.leftHalf);
      final s = snappedBounds(b, canvas, WindowSnapKind.leftHalf);
      expect(s.x, 0);
      expect(s.width, 800);
    });

    test('right edge -> rightHalf anchored to canvas right', () {
      final b = bounds(800, 100, 800, 500);
      expect(snapKindFor(b, canvas), WindowSnapKind.rightHalf);
      final s = snappedBounds(b, canvas, WindowSnapKind.rightHalf);
      expect(s.x, 800);
      expect(s.width, 800);
      expect(s.x + s.width, 1600);
    });

    test('middle of canvas -> none; maximized never snaps', () {
      expect(snapKindFor(bounds(300, 200, 800, 500), canvas), WindowSnapKind.none);
      expect(snapKindFor(bounds(0, 0, 1600, 900, maximized: true), canvas), WindowSnapKind.none);
    });
  });

  group('portraitTextureVdSize', () {
    test('supersamples 526x1168@240 to phone density 480 (same dp size)', () {
      final vd = portraitTextureVdSize(
        displayWidth: 526,
        displayHeight: 1168,
        phoneDensity: 480,
        currentDensity: 240,
      );
      expect(vd.width, 1052);
      expect(vd.height, 2336);
      expect(vd.density, 480);
      // dp width preserved: 1052/480 == 526/240 (in 160dpi units)
      expect(vd.width * 240, 526 * vd.density);
    });

    test('caps at the phone panel 1344x2992', () {
      final vd = portraitTextureVdSize(
        displayWidth: 1000,
        displayHeight: 2200,
        phoneDensity: 480,
        currentDensity: 160,
      );
      expect(vd.width <= 1344, isTrue);
      expect(vd.height <= 2992, isTrue);
      expect(vd.width % 2, 0);
      expect(vd.height % 2, 0);
    });

    test('no-op when already at phone density', () {
      final vd = portraitTextureVdSize(
        displayWidth: 526,
        displayHeight: 1168,
        phoneDensity: 480,
        currentDensity: 480,
      );
      expect(vd.width, 526);
      expect(vd.height, 1168);
      expect(vd.density, 480);
    });

    test('even-clamped output', () {
      final vd = portraitTextureVdSize(
        displayWidth: 527,
        displayHeight: 1169,
        phoneDensity: 480,
        currentDensity: 240,
      );
      expect(vd.width % 2, 0);
      expect(vd.height % 2, 0);
    });

    test('minLogicalWidthDp prevents small portrait cards from collapsing below 400dp', () {
      final vd = portraitTextureVdSize(
        displayWidth: 400,
        displayHeight: 890,
        phoneDensity: 480,
        currentDensity: 480,
        minLogicalWidthDp: 400.0,
      );
      // 400dp at 480dpi = 1200px wide (instead of collapsing to 400px = 133dp)
      expect(vd.width, 1200);
      expect(vd.height, 2670);
      expect(vd.density, 480);
    });
  });

  group('fitBoundsToCanvas', () {
    test('re-fits saved maximized bounds from a 100% monitor into a smaller HiDPI canvas', () {
      final saved = bounds(0, 0, 1920, 929, maximized: true);
      final fitted = fitBoundsToCanvas(saved, const Size(1152, 650));
      expect(fitted.x, 0);
      expect(fitted.y, 0);
      expect(fitted.width, 1152);
      expect(fitted.height, 570);
      expect(fitted.maximized, isTrue);
    });

    test('clamps non-maximized off-screen bounds inside canvas', () {
      final saved = bounds(1400, 700, 800, 600);
      final fitted = fitBoundsToCanvas(saved, const Size(1152, 650));
      expect(fitted.x + fitted.width, lessThanOrEqualTo(1152));
      expect(fitted.y + fitted.height, lessThanOrEqualTo(650));
    });
  });

  group('portrait1to1PhysicalSize', () {
    test('uses card height and 412dp width at 250% DPI (1:1 pixels, true portrait)', () {
      // 2848x1296 card on 250% laptop -> 1030x1296 (412dp x 518dp @ 400dpi)
      final sz = portrait1to1PhysicalSize(cardWidthPx: 2848, cardHeightPx: 1296, dpr: 2.5);
      expect(sz.width, 1030);
      expect(sz.height, 1296);
      expect(sz.width, lessThan(sz.height));
    });

    test('uses 412px width at 100% DPI', () {
      final sz = portrait1to1PhysicalSize(cardWidthPx: 1920, cardHeightPx: 890, dpr: 1.0);
      expect(sz.width, 412);
      expect(sz.height, 890);
    });
  });
}
