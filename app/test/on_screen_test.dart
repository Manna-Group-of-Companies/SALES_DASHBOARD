// When a count kept fresh on a timer may be re-read (3 Dec 2026): only while
// its screen is seen. The dashboard re-reads its Item Requests count every
// minute; the phone does too, but not into a pocket or behind another screen.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manna_field_sales/widgets/on_screen.dart';

/// A one-screen app; returns that screen's context.
Future<BuildContext> _pumpScreen(WidgetTester tester) async {
  late BuildContext screen;
  await tester.pumpWidget(MaterialApp(
    home: Builder(builder: (context) {
      screen = context;
      return const Scaffold(body: Text('Home'));
    }),
  ));
  return screen;
}

/// Where the platform says the app is. Only a test's first report is taken,
/// which is all each of these needs.
void _appIs(WidgetTester tester, AppLifecycleState state) {
  tester.platformDispatcher.initialLifecycleStateTestValue = state.toString();
  addTearDown(tester.platformDispatcher.resetInitialLifecycleState);
  tester.binding.readTestInitialLifecycleStateFromNativeWindow();
  expect(tester.binding.lifecycleState, state);
}

void main() {
  testWidgets('a screen in front with nothing over it is seen', (tester) async {
    final screen = await _pumpScreen(tester);
    _appIs(tester, AppLifecycleState.resumed);
    expect(onScreen(screen), isTrue);
  });

  testWidgets('a screen counts as seen until the platform says where the app is',
      (tester) async {
    final screen = await _pumpScreen(tester);
    expect(tester.binding.lifecycleState, isNull);
    expect(onScreen(screen), isTrue);
  });

  testWidgets('a screen with another opened over it is not seen until that one closes',
      (tester) async {
    final screen = await _pumpScreen(tester);
    Navigator.of(screen).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Item Request Approvals'))));
    await tester.pumpAndSettle();
    expect(onScreen(screen), isFalse);
    Navigator.of(screen).pop();
    await tester.pumpAndSettle();
    expect(onScreen(screen), isTrue);
  });

  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    testWidgets('a screen is not seen while the app is ${state.name}',
        (tester) async {
      final screen = await _pumpScreen(tester);
      _appIs(tester, state);
      expect(onScreen(screen), isFalse);
    });
  }
}
