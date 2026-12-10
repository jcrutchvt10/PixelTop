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
}
