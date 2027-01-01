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

import 'dart:convert';
import 'dart:io';

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// The published grant vocabulary — exactly what the server's grant store
/// enforces; the manifest can express nothing finer and nothing else.
const _grantVocabulary = {'read', 'trigger', 'write'};

void main() {
  group('TC-004: addon/manifest.json is schema-valid under the published shape',
      () {
    late Map<String, dynamic> manifest;

    setUpAll(() {
      // flutter test runs with the package root (app/) as working directory;
      // the manifest is a repository-level registration artifact, not an app
      // asset, so it lives one level up.
      final raw = File('../addon/manifest.json').readAsStringSync();
      manifest = (jsonDecode(raw) as Map).cast<String, dynamic>();
    });

    test('all required fields are present and correctly typed', () {
      expect(manifest['manifest_version'], 1);
      expect(manifest['addon'], 'branch-atlas');
      expect(manifest['name'], isA<String>());
      expect(manifest['version'], isA<String>());
      expect(manifest['api_major'], isA<int>());
      expect(manifest['capabilities'], isA<List<dynamic>>());
    });

    test('capabilities use exactly the grant vocabulary, flat entries only',
        () {
      final capabilities = manifest['capabilities'] as List<dynamic>;
      expect(capabilities, isNotEmpty);
      for (final entry in capabilities) {
        final capability = (entry as Map).cast<String, dynamic>();
        // Flat {capability, scope} pairs — no domain-keyed shape, nothing
        // finer than the grant store's vocabulary.
        expect(capability.keys.toSet(), {'capability', 'scope'});
        expect(_grantVocabulary, contains(capability['capability']));
        final scope = capability['scope'] as String;
        expect(scope, isNotEmpty);
      }
    });

    test('no provisional field survives (domain keys, apiBaseline)', () {
      expect(manifest.containsKey('apiBaseline'), isFalse);
      final capabilities = manifest['capabilities'];
      // The provisional shape declared capabilities as a domain-keyed object;
      // the published shape is a flat list.
      expect(capabilities, isNot(isA<Map<dynamic, dynamic>>()));
    });

    test('api_major equals the pinned kArtalizedApiMajor (no drift)', () {
      expect(manifest['api_major'], kArtalizedApiMajor);
    });

    test('pack_dependencies names every capability the read path calls', () {
      final dependencies = manifest['pack_dependencies'] as List<dynamic>;
      final declared = {
        for (final entry in dependencies)
          (entry as Map)['capability'] as String: entry['kind'] as String,
      };
      expect(declared, {
        PackCapability.graph: 'query',
        PackCapability.commits: 'query',
        PackCapability.config: 'query',
        PackCapability.graphLive: 'subscribe',
      });
      for (final entry in dependencies) {
        // The second vocabulary is kept separate from the grant one: a
        // dependency entry carries no scope and can never read as a request.
        expect((entry as Map).keys.toSet(), {'capability', 'kind'});
      }
    });
  });
}
