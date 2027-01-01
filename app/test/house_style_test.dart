// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:branch_atlas/main.dart';
import 'package:branch_atlas/theme/atlas_theme.dart';
import 'package:branch_atlas/theme/font_licences.dart';
import 'package:branch_atlas/theme/run_status.dart';
import 'package:branch_atlas/theme/theme_choice.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:branch_atlas/ui/branch_node.dart';
import 'package:branch_atlas/ui/branch_type_style.dart';
import 'package:branch_atlas/ui/inspector_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_fonts.dart';

/// The generated token file, the only source that may hold a style value.
const String _generated = 'lib/theme/house_style.g.dart';

/// Ways to write a colour in Dart instead of reading a token.
final RegExp _colourLiteral = RegExp(
  r'\bColors\s*\.|\bCupertinoColors\s*\.'
  r'|\bColor\s*\(|\bColor\s*\.\s*(from\w*)\s*\('
  r'|\b(HSLColor|HSVColor|MaterialColor|MaterialAccentColor)\b'
  r'|\bColorScheme\s*\.\s*from\w*'
  r'|\bcolorSchemeSeed\b',
);

/// A type face or a font size that does not come from the type scale.
final RegExp _typeLiteral =
    RegExp(r'''\bfontFamily\s*:\s*['"]|\bfontSize\s*:\s*[\d.]''');

/// A read of the status palette, which only `run_status.dart` maps to states.
final RegExp _statusRead = RegExp(r'\bStatusPalette\b|\.status\.\w+');

/// The matches of [pattern] in [source] as `line: text`, comments left out.
List<String> _matches(String source, RegExp pattern) {
  final code = source.replaceAll(RegExp(r'//.*'), '');
  final lines = source.split('\n');
  return [
    for (final match in pattern.allMatches(code))
      () {
        final line = '\n'.allMatches(code.substring(0, match.start)).length;
        return '${line + 1}: ${lines[line].trim()}';
      }(),
  ];
}

List<String> _scan(RegExp pattern, {Set<String> except = const {}}) {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.dart'))
      .toList();
  expect(files.map((file) => file.path.replaceAll(r'\', '/')),
      contains(_generated),
      reason: 'the scan has to run from the package root');
  return [
    for (final file in files)
      if (!{_generated, ...except}.contains(file.path.replaceAll(r'\', '/')))
        for (final match in _matches(file.readAsStringSync(), pattern))
          '${file.path}:$match',
  ];
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05;
  final y = b.computeLuminance() + 0.05;
  return math.max(x, y) / math.min(x, y);
}

void main() {
  setUpAll(loadAppFonts);

  group('values come from the pinned house style', () {
    test('no colour literal outside the generated token file', () {
      expect(_scan(_colourLiteral), isEmpty,
          reason: 'read the colour from context.tokens instead');
    });

    test('the colour scan catches every way to write a literal', () {
      for (final literal in [
        'const Color(0xFFC67139)',
        'Color.fromARGB(255, 1, 2, 3)',
        'Color.fromRGBO(1, 2, 3, 1)',
        'Color.from(alpha: 1, red: 0, green: 0, blue: 0)',
        'color: Colors.white',
        'CupertinoColors.activeBlue',
        'const HSLColor.fromAHSL(1, 1, 1, 1)',
        'ColorScheme.fromSeed(seedColor: seed)',
        'Color(\n  0xFFC67139,\n)',
      ]) {
        expect(_matches('final x = $literal;', _colourLiteral), isNotEmpty,
            reason: literal);
      }
      for (final allowed in [
        '// Colors.white in a comment',
        'final Color color;',
        'Color.lerp(a, b, t)',
        'colors.accent',
        'AppColorRamp.transparent',
      ]) {
        expect(_matches(allowed, _colourLiteral), isEmpty, reason: allowed);
      }
    });

    test('no type face or font size outside the type scale', () {
      expect(_scan(_typeLiteral), isEmpty);
    });

    test('the artifact matches its pin and the generated file is current', () {
      final result = Process.runSync(
          'python3', ['tool/house_style.py', 'check'],
          workingDirectory: '..');
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });
  });

  group('type faces', () {
    test('are bundled with their licences', () async {
      final manifest = await rootBundle.loadString('FontManifest.json');
      for (final family in [
        ...fontLicenceAssets.keys,
        // Keeps Flutter web from downloading it.
        'Roboto',
      ]) {
        expect(manifest, contains('"family":"$family"'));
      }
      for (final asset in fontLicenceAssets.values) {
        expect(await rootBundle.loadString(asset),
            contains('SIL OPEN FONT LICENSE'));
      }
    });
  });

  group('run state', () {
    test('only the state lookup and the theme read the status palette', () {
      expect(
        _scan(_statusRead, except: {
          'lib/theme/run_status.dart',
          'lib/theme/atlas_theme.dart',
        }),
        isEmpty,
        reason: 'use tokens.runStatus(state)',
      );
    });

    test('each state has the palette colour of the same name', () {
      for (final tokens in [AtlasTokens.dark, AtlasTokens.light]) {
        final palette = tokens.status;
        expect({
          for (final state in [
            RunState.running,
            RunState.completed,
            RunState.failed,
            NodeRunStatus.hitlNeeded,
            RunState.paused,
            NodeRunStatus.skipped,
            RunState.cancelled,
            'recovering',
            RunState.pending,
            'a state from a newer server',
          ])
            state: tokens.runStatus(state).fill,
        }, {
          RunState.running: palette.running,
          RunState.completed: palette.succeeded,
          RunState.failed: palette.failed,
          NodeRunStatus.hitlNeeded: palette.waitingForHuman,
          RunState.paused: palette.paused,
          NodeRunStatus.skipped: palette.skipped,
          RunState.cancelled: palette.cancelled,
          'recovering': palette.recovering,
          RunState.pending: palette.pendingBorder,
          'a state from a newer server': palette.pendingBorder,
        });
      }
    });
  });

  group('branch types', () {
    test('each has its own icon and its own hue', () {
      const ids = [
        'master',
        'develop',
        'milestone',
        'task',
        'release',
        'hotfix',
        'a type this app does not know',
      ];
      final styles = ids.map(BranchTypeStyle.of).toSet();
      expect(styles, BranchTypeStyle.values.toSet());
      expect(styles.map((style) => style.icon).toSet(), hasLength(ids.length));
      for (final kind in [NodeKindPalette.dark, NodeKindPalette.light]) {
        expect(styles.map((style) => style.hue(kind)).toSet(),
            hasLength(ids.length));
      }
    });

    test('stay readable on the card and the canvas in both themes', () {
      for (final tokens in [AtlasTokens.dark, AtlasTokens.light]) {
        for (final style in BranchTypeStyle.values) {
          expect(_contrast(style.hue(tokens.kind), tokens.colors.card),
              greaterThan(4.5));
        }
      }
    });

    test('a branch type never has the hue of a run state or the accent', () {
      for (final tokens in [AtlasTokens.dark, AtlasTokens.light]) {
        final taken = {
          tokens.colors.accent,
          for (final state in [
            RunState.running,
            RunState.completed,
            RunState.failed,
            NodeRunStatus.hitlNeeded,
          ])
            tokens.runStatus(state).fill,
        };
        for (final style in BranchTypeStyle.values) {
          expect(taken, isNot(contains(style.hue(tokens.kind))));
        }
      }
    });
  });

  testWidgets('the theme follows the system until the person chooses one',
      (tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final provider = MockGitProvider();
    await tester.pumpWidget(BranchAtlasApp(
      bundle: ProviderBundle(
          provider: provider, executor: MockGitExecutor(provider)),
    ));
    for (final brightness in Brightness.values) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.element(find.byType(AtlasScreen)).tokens.colors,
          AtlasTokens.of(brightness).colors);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the settings switch the theme and remember it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => themeChoice.value = ThemeMode.system);
    final provider = MockGitProvider();
    await tester.pumpWidget(BranchAtlasApp(
      bundle: ProviderBundle(
          provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Light'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.element(find.byType(AtlasScreen)).tokens.colors,
        AppColorRamp.light);
    themeChoice.value = ThemeMode.dark;
    await loadThemeChoice();
    expect(themeChoice.value, ThemeMode.light);
    await tester.pumpWidget(const SizedBox());
  });

  for (final brightness in Brightness.values) {
    final ramp = AtlasTokens.of(brightness).colors;

    group('on the ${brightness.name} screen', () {
      Future<dynamic> pumpApp(WidgetTester tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1;
        themeChoice.value = ThemeMode.values.byName(brightness.name);
        addTearDown(tester.view.reset);
        addTearDown(() => themeChoice.value = ThemeMode.system);
        final provider = MockGitProvider();
        await tester.pumpWidget(BranchAtlasApp(
          bundle: ProviderBundle(
              provider: provider, executor: MockGitExecutor(provider)),
        ));
        await tester.pump();
        return tester.state(find.byType(AtlasScreen));
      }

      testWidgets('the theme is the chosen one', (tester) async {
        await pumpApp(tester);
        final context = tester.element(find.byType(AtlasScreen));
        expect(context.tokens.colors, ramp);
        expect(Theme.of(context).scaffoldBackgroundColor, ramp.canvas);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('only the selected branch has a ring around it',
          (tester) async {
        final state = await pumpApp(tester);
        Finder ring() => find.descendant(
              of: find.byType(BranchNodeCard),
              matching: find.byWidgetPredicate((widget) =>
                  widget is DecoratedBox &&
                  widget.decoration is BoxDecoration &&
                  (widget.decoration as BoxDecoration).border?.top.color ==
                      ramp.focusRing),
            );
        expect(ring(), findsNothing);
        state.selectForTest('ms-auth');
        await tester.pump();
        expect(ring(), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('keyboard focus shows, and Enter selects the branch',
          (tester) async {
        await pumpApp(tester);
        // The two buttons of the toolbar, the search box, then the first branch
        // of the list.
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        final focused = tester
            .widgetList<Container>(find.descendant(
                of: find.byKey(const ValueKey('row-master')),
                matching: find.byType(Container)))
            .map((container) => container.foregroundDecoration)
            .whereType<BoxDecoration>();
        expect(focused.single.border!.top.color, ramp.focusRing);
        expect(find.byType(InspectorPanel), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(find.byType(InspectorPanel), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }
}
