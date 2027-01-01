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

import 'package:flutter_test/flutter_test.dart';

/// Libraries that bind a source file to exactly one platform. `dart:io` is
/// native-only and the `dart:js*` / `package:web` family is browser-only, so
/// either one appearing above the transport seam is what breaks the other
/// target's build.
const List<String> _platformBoundLibraries = [
  'dart:io',
  'dart:html',
  'dart:js',
  'dart:js_interop',
  'dart:js_interop_unsafe',
  'dart:js_util',
  'package:web/',
];

/// The files allowed to name a platform-bound library, each with the reason
/// the seam still holds. Paths are package-root relative with `/` separators.
///
/// `websocket_channel_transport.dart` is the transport seam itself: it names
/// only the platform-agnostic `package:web_socket_channel/web_socket_channel.dart`
/// entrypoint, which selects the browser or `dart:io` socket internally, so the
/// file is listed here for the `web_socket_channel` rule rather than for a
/// direct `dart:io` import.
///
/// `hooks_web.dart` is the web half of a conditional import (`main.dart` selects
/// it only on a JS target), so its `dart:js_interop` never reaches a native
/// build.
const Map<String, String> _allowedPlatformBoundFiles = {
  'lib/profiling/hooks_web.dart': 'web half of a conditional import',
  'lib/data/connection_file_native.dart': 'native half of a conditional import',
  _pinnedClientNative: 'native half of a conditional import',
};

/// The two halves of the one connection that has to pick its socket: only the
/// `dart:io` one can check a certificate, and a browser has no counterpart.
const String _pinnedClientNative =
    'lib/data/artalized/pinned_client_native.dart';
const String _pinnedClientWeb = 'lib/data/artalized/pinned_client.dart';

/// Direct imports of a `web_socket_channel` platform entrypoint pick one socket
/// implementation by hand and so re-introduce the split the seam removes. Only
/// the platform-agnostic entrypoint may be named, and only by the transport.
const List<String> _platformBoundChannelEntrypoints = [
  'package:web_socket_channel/io.dart',
  'package:web_socket_channel/html.dart',
];

const String _transportSeamFile =
    'lib/data/artalized/websocket_channel_transport.dart';

final RegExp _directive = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// Every URI imported or exported by [file], conditional-import URIs included.
Iterable<String> _directiveUris(File file) {
  final source = file.readAsStringSync();
  return _directive.allMatches(source).map((match) => match.group(1)!).followedBy(
        // `if (dart.library.js_interop) 'hooks_web.dart'` names its URI outside
        // the leading directive quote, so it needs its own sweep.
        RegExp(r'''\bif\s*\([^)]*\)\s*['"]([^'"]+)['"]''')
            .allMatches(source)
            .map((match) => match.group(1)!),
      );
}

void main() {
  group('TC-001: the platform split stays confined to the transport', () {
    final libraryRoot = Directory('lib');
    final sources = libraryRoot
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    test('the guard actually sees the library it is guarding', () {
      // Without this the whole group would pass vacuously if the test ever ran
      // from a different working directory.
      expect(libraryRoot.existsSync(), isTrue,
          reason: 'expected to run from the package root');
      expect(sources, isNotEmpty);
      expect(
        sources.map((file) => file.path.replaceAll(r'\', '/')),
        contains(_transportSeamFile),
      );
    });

    test('no source imports a platform-bound library outside the allowlist',
        () {
      final offenders = <String>[];
      for (final file in sources) {
        final path = file.path.replaceAll(r'\', '/');
        if (_allowedPlatformBoundFiles.containsKey(path)) {
          continue;
        }
        for (final uri in _directiveUris(file)) {
          final match = _platformBoundLibraries.firstWhere(
            (library) => library.endsWith('/')
                ? uri.startsWith(library)
                : uri == library,
            orElse: () => '',
          );
          if (match.isNotEmpty) {
            offenders.add('$path imports $uri');
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason: 'A platform-bound import above the ArtalizedTransport seam '
            'breaks the other target\'s build. Move the dependency behind '
            '$_transportSeamFile, or add a conditional import and record the '
            'web half in the guard allowlist.',
      );
    });

    test('only the transport names web_socket_channel, and only its neutral '
        'entrypoint', () {
      final channelImporters = <String>[];
      final handPickedImplementations = <String>[];
      for (final file in sources) {
        final path = file.path.replaceAll(r'\', '/');
        for (final uri in _directiveUris(file)) {
          if (!uri.startsWith('package:web_socket_channel/')) {
            continue;
          }
          channelImporters.add(path);
          if (_platformBoundChannelEntrypoints.contains(uri) &&
              path != _pinnedClientNative) {
            handPickedImplementations.add('$path imports $uri');
          }
        }
      }

      expect(
        channelImporters.toSet(),
        {_transportSeamFile, _pinnedClientWeb, _pinnedClientNative},
        reason: 'web_socket_channel is the transport implementation detail; '
            'everything else depends on ArtalizedTransport instead.',
      );
      expect(
        handPickedImplementations,
        isEmpty,
        reason: 'Importing io.dart or html.dart picks one platform socket by '
            'hand; the package entrypoint already selects the right one.',
      );
    });

    test('the allowlist has no stale entries', () {
      for (final path in _allowedPlatformBoundFiles.keys) {
        expect(File(path).existsSync(), isTrue,
            reason: '$path is allowlisted but no longer exists');
      }
    });
  });
}
