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
import 'package:branch_atlas/ui/graph_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('tidy tree layout', () {
    final provider = MockGitProvider();
    final branches = provider.getGraph().branches;
    final layout = GraphLayout.build(branches);

    test('each level lies below the one before', () {
      final master = layout.rectFor('master');
      final develop = layout.rectFor('develop');
      final task = layout.rectFor('t-login');
      expect(develop.top - master.bottom, GraphLayout.levelSpacing);
      expect(task.top, greaterThan(develop.bottom));
    });

    test('a parent is centred over its children', () {
      final children = branches.where((b) => b.parentId == 'ms-auth').toList();
      expect(children.length, greaterThanOrEqualTo(2));
      final centres = children
          .map((child) => layout.rectFor(child.id).center.dx)
          .toList()
        ..sort();
      expect(layout.rectFor('ms-auth').center.dx,
          closeTo((centres.first + centres.last) / 2, 0.001));
    });

    for (final narrow in [false, true]) {
      test('no card covers another, ${narrow ? 'narrow' : 'wide'}', () {
        final many = [
          ...branches,
          for (var index = 0; index < 40; index++)
            _branch('extra-$index', 'develop'),
        ];
        final rects = GraphLayout.build(many, narrow: narrow).rects.toList();
        expect(rects, hasLength(many.length));
        for (final (index, rect) in rects.indexed) {
          for (final other in rects.skip(index + 1)) {
            expect(rect.overlaps(other), isFalse);
          }
        }
      });
    }

    test('many branches wrap, with a lane beside the cards for their edges',
        () {
      final many = [
        _branch('main', null),
        for (var index = 0; index < 100; index++) _branch('$index', 'main'),
      ];
      final wrapped = GraphLayout.build(many);
      expect(wrapped.canvasSize.width, lessThan(3000));
      expect(wrapped.laneFor('0'), isNull);
      final lane = wrapped.laneFor('99')!;
      expect(
          wrapped.rects
              .where((rect) => rect.top > wrapped.rectFor('main').bottom)
              .where((rect) => rect.left <= lane && lane <= rect.right),
          isEmpty);
      expect(GraphLayout.build(many, narrow: true).canvasSize.aspectRatio,
          lessThan(1));
    });

    test('branches without a parent do not lie on top of each other', () {
      final roots = <Branch>[
        for (final branch in branches.take(3))
          _branch(branch.id, null),
      ];
      final positions = GraphLayout.build(roots);
      expect({for (final root in roots) positions.positionFor(root.id)},
          hasLength(3));
    });

    test('canvas is large enough to contain every node', () {
      for (final b in branches) {
        final rect = layout.rectFor(b.id);
        expect(rect.right, lessThanOrEqualTo(layout.canvasSize.width));
        expect(rect.bottom, lessThanOrEqualTo(layout.canvasSize.height));
      }
    });
  });
}

Branch _branch(String id, String? parentId) => Branch(
    id: id,
    name: id,
    type: 'task',
    parentId: parentId,
    ahead: 0,
    behind: 0,
    strategy: null);
