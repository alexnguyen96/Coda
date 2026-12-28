import 'package:flutter/rendering.dart' show ColorFilterLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/services/paper_device.dart';
import 'package:mornye/theme/paper_scroll.dart';
import 'package:mornye/widgets/paper_gray.dart';

Future<ScrollController> _pumpList(
  WidgetTester tester, {
  bool turnsPages = true,
  ScrollPhysics? physics,
  Axis axis = Axis.vertical,
  EdgeInsets padding = EdgeInsets.zero,
  RefreshCallback? onRefresh,
}) async {
  tester.view.physicalSize = const Size(320, 533);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = ScrollController();
  addTearDown(controller.dispose);
  final list = ListView.builder(
    controller: controller,
    physics: physics,
    scrollDirection: axis,
    itemCount: 100,
    itemExtent: 50,
    itemBuilder: (_, index) => Text('$index'),
  );
  await tester.pumpWidget(
    MaterialApp(
      scrollBehavior: PaperScrollBehavior(turnsPages: turnsPages),
      home: MediaQuery(
        data: MediaQueryData(size: const Size(320, 533), padding: padding),
        child: onRefresh == null
            ? list
            : RefreshIndicator(onRefresh: onRefresh, child: list),
      ),
    ),
  );
  return controller;
}

void main() {
  group('PaperScrollBehavior', () {
    testWidgets('keeps the list still until the finger lifts', (tester) async {
      final controller = await _pumpList(tester);
      final drag = await tester.startGesture(const Offset(160, 400));
      await drag.moveBy(const Offset(0, -60));
      await drag.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(controller.offset, 0);

      await drag.up();
      await tester.pump();
      await tester.pump();
      // A screen, less the bar over it and the row that stays in view.
      expect(controller.offset, 533 - 44 - PaperScrollPhysics.overlap);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('leaves room for the bars that cover a list', (tester) async {
      final controller = await _pumpList(
        tester,
        padding: const EdgeInsets.only(top: 24, bottom: 97),
      );
      await tester.fling(find.byType(ListView), const Offset(0, -80), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, 533 - 44 - 24 - 97 - 48);
    });

    testWidgets('turns back, and stops at both ends', (tester) async {
      final controller = await _pumpList(tester);
      controller.jumpTo(600);
      await tester.pump();
      await tester.fling(find.byType(ListView), const Offset(0, 80), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, 600 - 441);
      await tester.fling(find.byType(ListView), const Offset(0, 80), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);

      controller.jumpTo(controller.position.maxScrollExtent - 20);
      await tester.pump();
      await tester.fling(find.byType(ListView), const Offset(0, -80), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, controller.position.maxScrollExtent);
    });

    testWidgets('a small slip turns nothing', (tester) async {
      final controller = await _pumpList(tester);
      controller.jumpTo(600);
      await tester.pump();
      final drag = await tester.startGesture(const Offset(160, 300));
      await drag.moveBy(const Offset(0, -25));
      await drag.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 400));
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.offset, 600);
    });

    testWidgets('turns shelves sideways', (tester) async {
      final controller = await _pumpList(tester, axis: Axis.horizontal);
      await tester.fling(find.byType(ListView), const Offset(-80, 0), 900);
      await tester.pumpAndSettle();
      expect(controller.offset, 320 - PaperScrollPhysics.overlap);
    });

    testWidgets('a list that always scrolls turns as well', (tester) async {
      final controller = await _pumpList(
        tester,
        physics: const AlwaysScrollableScrollPhysics(),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(controller.offset, 441);
    });

    testWidgets('physics that snap by themselves follow the finger', (
      tester,
    ) async {
      final controller = await _pumpList(
        tester,
        physics: const ClampingScrollPhysics(),
      );
      final drag = await tester.startGesture(const Offset(160, 400));
      await drag.moveBy(const Offset(0, -60));
      await drag.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(controller.offset, greaterThan(50));
      await drag.up();
      await tester.pumpAndSettle();
    });

    testWidgets('pulling past the first line still refreshes', (tester) async {
      var refreshed = 0;
      await _pumpList(tester, onRefresh: () async => refreshed++);
      await tester.fling(find.byType(ListView), const Offset(0, 300), 800);
      await tester.pumpAndSettle();
      expect(refreshed, 1);
    });

    testWidgets('scrolls with the finger, without a glide, when asked', (
      tester,
    ) async {
      final controller = await _pumpList(tester, turnsPages: false);
      await tester.fling(find.byType(ListView), const Offset(0, -150), 2000);
      await tester.pump();
      final at = controller.offset;
      expect(at, greaterThan(100));
      expect(at, lessThanOrEqualTo(150));
      await tester.pumpAndSettle();
      expect(controller.offset, at);
    });

    testWidgets('marks how far down a list is, sideways ones not', (
      tester,
    ) async {
      await _pumpList(tester);
      expect(find.byType(PaperPositionMark), findsOneWidget);
      await _pumpList(tester, axis: Axis.horizontal);
      expect(find.byType(PaperPositionMark), findsNothing);
    });
  });

  testWidgets('PaperGray keeps what is under it when it turns on', (
    tester,
  ) async {
    Widget app({required bool on}) => PaperGray(
      on: on,
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: _Counter(),
      ),
    );
    await tester.pumpWidget(app(on: false));
    final state = tester.state(find.byType(_Counter));
    expect(tester.layers.whereType<ColorFilterLayer>(), isEmpty);
    await tester.pumpWidget(app(on: true));
    expect(tester.state(find.byType(_Counter)), same(state));
    expect(tester.layers.whereType<ColorFilterLayer>(), hasLength(1));
    await tester.pumpWidget(app(on: false));
    expect(tester.layers.whereType<ColorFilterLayer>(), isEmpty);
  });

  test('knows e-ink phones by their maker', () {
    expect(isPaperDevice(manufacturer: 'Mudita', brand: 'Kompakt'), isTrue);
    expect(isPaperDevice(manufacturer: 'ONYX', brand: 'BOOX'), isTrue);
    expect(isPaperDevice(manufacturer: 'Google', brand: 'google'), isFalse);
  });

  test('page turns are on until turned off, and are remembered', () {
    expect(ThemeSettings.fromJson(const {}).paperPages, isTrue);
    final off = const ThemeSettings(
      paperMode: true,
    ).copyWith(paperPages: false);
    expect(ThemeSettings.fromJson(off.toJson()), off);
    expect(off, isNot(const ThemeSettings(paperMode: true)));
  });
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  Widget build(BuildContext context) => const Text('x');
}
