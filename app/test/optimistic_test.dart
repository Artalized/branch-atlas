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
import 'package:branch_atlas/data/optimistic.dart';
import 'package:flutter_test/flutter_test.dart';

Branch _branch(String id, String? parentId, int ahead, int behind,
    {String? strategy}) {
  return Branch(
    id: id,
    name: id,
    type: 'task',
    parentId: parentId,
    ahead: ahead,
    behind: behind,
    strategy: strategy,
  );
}

void main() {
  group('optimistic prediction', () {
    test('update clears the behind count', () {
      final displayed = {
        'p': _branch('p', null, 0, 0),
        'c': _branch('c', 'p', 3, 5),
      };
      final patch = Optimistic.predict('update', 'c', displayed);
      expect(patch['c']!.behind, 0);
      expect(patch['c']!.ahead, isNull);
    });

    test('squash integrate lands exactly one commit on the parent', () {
      final displayed = {
        'p': _branch('p', null, 0, 0),
        'c': _branch('c', 'p', 7, 0, strategy: 'squash'),
        's': _branch('s', 'p', 1, 1),
      };
      final patch = Optimistic.predict('integrate', 'c', displayed);
      expect(patch['c']!.ahead, 0);
      expect(patch['p']!.ahead, 1); // squash collapses 7 -> 1
      expect(patch['s']!.behind, 2); // sibling falls behind by 1
    });

    test('merge integrate lands the full commit count on the parent', () {
      final displayed = {
        'p': _branch('p', null, 0, 0),
        'c': _branch('c', 'p', 4, 0, strategy: 'merge'),
        's': _branch('s', 'p', 0, 0),
      };
      final patch = Optimistic.predict('integrate', 'c', displayed);
      expect(patch['p']!.ahead, 4);
      expect(patch['s']!.behind, 4);
    });

    test('displayed merges an in-flight action patch over truth', () {
      final truth = [_branch('c', 'p', 3, 5)];
      final actions = [
        OptimisticAction(
          id: 'a1',
          kind: 'update',
          branchId: 'c',
          patch: {'c': const CountPatch(behind: 0)},
        ),
      ];
      final displayed = Optimistic.displayed(truth, actions);
      expect(displayed['c']!.behind, 0);
      expect(displayed['c']!.ahead, 3); // unchanged
    });
  });

  group('mock executor authoritative effects', () {
    test('applyIntegrate squash collapses commits and clears ahead', () {
      final provider = MockGitProvider();
      provider.applyIntegrate('t-login', 'squash');
      final graph = {for (final b in provider.getGraph().branches) b.id: b};
      expect(graph['t-login']!.ahead, 0);
      // parent ms-auth started at ahead 9, squash lands 1 -> 10
      expect(graph['ms-auth']!.ahead, 10);
    });

    test('applyUpdate clears behind', () {
      final provider = MockGitProvider();
      provider.applyUpdate('t-session'); // started behind 6
      final graph = {for (final b in provider.getGraph().branches) b.id: b};
      expect(graph['t-session']!.behind, 0);
    });
  });
}
