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

import 'dart:math' as math;
import 'dart:ui';

import '../data/git_provider.dart';

/// A top-to-bottom tree layout derived from the graph structure, with the
/// spacing of the run graph in the Artalized client. Each parent is centred
/// over its children.
///
/// A trunk often has dozens of branches without children of their own. In one
/// row they would make the graph too wide to read, so they wrap into a block of
/// several rows, with as many columns as show the whole graph the largest.
class GraphLayout {
  GraphLayout._(this._rects, this._lanes, this.canvasSize);

  final Map<String, Rect> _rects;
  final Map<String, double> _lanes;
  final Size canvasSize;

  static const double nodeWidth = 260;
  static const double nodeHeight = 108;

  /// A branch without a parent has no line with counts.
  static const double rootHeight = 88;
  static const double levelSpacing = 80;
  static const double nodeSpacing = 24;
  static const double padding = 32;

  /// The gap between two rows of a wrapped block.
  static const double wrappedRowSpacing = 48;

  static const Rect _nowhere = Rect.fromLTWH(0, 0, nodeWidth, nodeHeight);

  Iterable<Rect> get rects => _rects.values;

  Rect rectFor(String id) => _rects[id] ?? _nowhere;

  Offset positionFor(String id) => rectFor(id).topLeft;

  /// Where the edge to [id] runs down beside the rows above it, or null when
  /// nothing lies between the branch and its parent.
  double? laneFor(String id) => _lanes[id];

  /// The shape, width by height, that the graph should fill: that of a desktop
  /// pane or, when narrow, that of a phone held upright.
  static const double _wideAspect = 1.4;
  static const double _narrowAspect = 0.6;

  static GraphLayout build(List<Branch> branches, {bool narrow = false}) {
    final aspect = narrow ? _narrowAspect : _wideAspect;
    double scaleOf(GraphLayout layout) => math.min(
        aspect / layout.canvasSize.width, 1 / layout.canvasSize.height);
    // More columns than this make any graph wider than the pane.
    final mostColumns = math.max(2, math.sqrt(branches.length).ceil());
    return [
      for (var columns = mostColumns; columns > 0; columns--)
        _GraphLayoutBuilder(branches, columns).build(),
    ].reduce((a, b) => scaleOf(b) > scaleOf(a) ? b : a);
  }
}

class _GraphLayoutBuilder {
  _GraphLayoutBuilder(this.branches, this.columns) {
    for (final branch in branches) {
      final parentId = branch.parentId;
      if (parentId != null) {
        _children.putIfAbsent(parentId, () => []).add(branch.id);
      }
    }
  }

  final List<Branch> branches;

  /// The most branches that a block has beside each other.
  final int columns;
  final Map<String, List<String>> _children = {};
  final Map<String, Rect> _rects = {};
  final Map<String, double> _lanes = {};

  static const double _columnStep =
      GraphLayout.nodeWidth + GraphLayout.nodeSpacing;

  GraphLayout build() {
    var left = GraphLayout.padding;
    for (final branch in branches) {
      if (branch.parentId == null) {
        left = _placeTree(branch.id, left, GraphLayout.padding,
                GraphLayout.rootHeight) +
            GraphLayout.nodeSpacing;
      }
    }
    var right = 0.0;
    var bottom = 0.0;
    for (final rect in _rects.values) {
      right = math.max(right, rect.right);
      bottom = math.max(bottom, rect.bottom);
    }
    return GraphLayout._(
      _rects,
      _lanes,
      Size(right + GraphLayout.padding, bottom + GraphLayout.padding),
    );
  }

  /// Places [id] and everything below it from [left] on, and returns the right
  /// edge of what it placed.
  double _placeTree(String id, double left, double top, double height) {
    final children = _children[id] ?? const <String>[];
    final childTop = top + height + GraphLayout.levelSpacing;
    final leaves = [
      for (final child in children)
        if (!_children.containsKey(child)) child,
    ];
    final wraps = leaves.length > columns;
    var right = left;
    void advance(double edge) => right = edge + GraphLayout.nodeSpacing;

    for (final child in children) {
      if (!wraps || _children.containsKey(child)) {
        advance(_placeTree(child, right, childTop, GraphLayout.nodeHeight));
      }
    }
    if (wraps) {
      advance(_placeBlock(leaves, right, childTop));
    }
    right = children.isEmpty
        ? left + GraphLayout.nodeWidth
        : right - GraphLayout.nodeSpacing;

    _rects[id] = Rect.fromLTWH(
      _centreOver(children, left) - GraphLayout.nodeWidth / 2,
      top,
      GraphLayout.nodeWidth,
      height,
    );
    return right;
  }

  double _centreOver(List<String> children, double left) {
    if (children.isEmpty) {
      return left + GraphLayout.nodeWidth / 2;
    }
    final centres = [for (final child in children) _rects[child]!.center.dx];
    return (centres.reduce(math.min) + centres.reduce(math.max)) / 2;
  }

  double _placeBlock(List<String> leaves, double left, double top) {
    for (final (index, id) in leaves.indexed) {
      final row = index ~/ columns;
      final x = left + index % columns * _columnStep;
      _rects[id] = Rect.fromLTWH(
        x,
        top +
            row * (GraphLayout.nodeHeight + GraphLayout.wrappedRowSpacing),
        GraphLayout.nodeWidth,
        GraphLayout.nodeHeight,
      );
      if (row > 0) {
        _lanes[id] = x - GraphLayout.nodeSpacing / 2;
      }
    }
    return left + columns * _columnStep - GraphLayout.nodeSpacing;
  }
}
