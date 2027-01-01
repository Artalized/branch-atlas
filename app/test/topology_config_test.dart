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

import 'package:branch_atlas/data/git_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('topology derivation (AC-005: mock read model)', () {
    final provider = MockGitProvider();
    final branches = {for (final b in provider.getGraph().branches) b.id: b};

    test('master is the root with no parent', () {
      expect(branches['master']!.parentId, isNull);
      expect(branches['master']!.type, 'master');
    });

    test('develop parents to master with merge strategy', () {
      expect(branches['develop']!.parentId, 'master');
      expect(branches['develop']!.type, 'develop');
      expect(branches['develop']!.strategy, 'merge');
    });

    test('a task derives its milestone parent and squash strategy', () {
      expect(branches['t-login']!.parentId, 'ms-auth');
      expect(branches['t-login']!.type, 'task');
      expect(branches['t-login']!.strategy, 'squash');
    });

    test('milestones parent to develop', () {
      expect(branches['ms-auth']!.parentId, 'develop');
      expect(branches['ms-billing']!.parentId, 'develop');
      expect(branches['ms-search']!.parentId, 'develop');
    });

    test('graph has at least three connected non-root nodes', () {
      final connected =
          provider.getGraph().branches.where((b) => b.parentId != null).length;
      expect(connected, greaterThanOrEqualTo(3));
    });

    test('getCommits returns the seeded commits for a branch', () {
      expect(provider.getCommits('t-login'), isNotEmpty);
    });
  });
}
