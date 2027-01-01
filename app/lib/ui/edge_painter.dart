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

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/git_provider.dart';
import '../theme/atlas_theme.dart';
import 'graph_layout.dart';

/// Draws the parent -> child edges beneath the node cards the way the Artalized
/// client draws a run graph: a curve from the bottom of the parent to the top
/// of the child, with an arrowhead and a port on both cards. The path from the
/// selected branch to its root is part of the selection, so it has the same
/// colour as the ring around that branch.
class EdgePainter extends CustomPainter {
  EdgePainter({
    required this.branches,
    required this.layout,
    required this.ancestryEdgeIds,
    required this.colors,
  });

  final List<Branch> branches;
  final GraphLayout layout;

  /// Set of `parentId>childId` keys forming the highlighted ancestry path.
  final Set<String> ancestryEdgeIds;

  final AppColorRamp colors;

  static const double _strokeWidth = 2;
  static const double _arrowSize = 8;
  static const double _portRadius = 4.5;
  static const double _cornerRadius = 8;

  static String edgeKey(String parentId, String childId) =>
      '$parentId>$childId';

  @override
  void paint(Canvas canvas, Size size) {
    final ids = {for (final branch in branches) branch.id};
    final highlighted = <Branch>[];
    for (final branch in branches) {
      final parentId = branch.parentId;
      if (parentId == null || !ids.contains(parentId)) {
        continue;
      }
      if (ancestryEdgeIds.contains(edgeKey(parentId, branch.id))) {
        highlighted.add(branch);
      } else {
        _drawEdge(canvas, branch, colors.lineStrong);
      }
    }
    // Last, so that the edges which share a port do not cover them.
    for (final branch in highlighted) {
      _drawEdge(canvas, branch, colors.focusRing);
    }
  }

  void _drawEdge(Canvas canvas, Branch branch, Color color) {
    final start = layout.rectFor(branch.parentId!).bottomCenter;
    final end = layout.rectFor(branch.id).topCenter;
    final lane = layout.laneFor(branch.id);
    final fill = Paint()..color = color;
    canvas.drawPath(
      lane == null ? _curve(start, end) : _routeThrough(lane, start, end),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _strokeWidth,
    );
    canvas.drawPath(
      Path()
        ..addPolygon([
          end,
          end + const Offset(_arrowSize / 2, -_arrowSize),
          end + const Offset(-_arrowSize / 2, -_arrowSize),
        ], true),
      fill,
    );
    canvas.drawCircle(start, _portRadius, fill);
    canvas.drawCircle(end, _portRadius, fill);
  }

  static Path _curve(Offset start, Offset end) {
    final reach = (end.dy - start.dy) / 2;
    return Path()
      ..moveTo(start.dx, start.dy)
      ..cubicTo(start.dx, start.dy + reach, end.dx, end.dy - reach, end.dx,
          end.dy);
  }

  /// Runs down in the gap at [lane], so that it never passes behind a card.
  static Path _routeThrough(double lane, Offset start, Offset end) {
    final above = start.dy + GraphLayout.levelSpacing / 2;
    final below = end.dy - GraphLayout.wrappedRowSpacing / 2;
    return _rounded([
      start,
      Offset(start.dx, above),
      Offset(lane, above),
      Offset(lane, below),
      Offset(end.dx, below),
      end,
    ]);
  }

  /// A polyline through [points] with its corners rounded.
  static Path _rounded(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length - 1; i++) {
      final corner = points[i];
      final before = points[i - 1] - corner;
      final after = points[i + 1] - corner;
      final radius = math.min(
          _cornerRadius, math.min(before.distance, after.distance) / 2);
      if (radius == 0) {
        continue;
      }
      final enter = corner + before / before.distance * radius;
      final leave = corner + after / after.distance * radius;
      path
        ..lineTo(enter.dx, enter.dy)
        ..quadraticBezierTo(corner.dx, corner.dy, leave.dx, leave.dy);
    }
    return path..lineTo(points.last.dx, points.last.dy);
  }

  @override
  bool shouldRepaint(covariant EdgePainter oldDelegate) {
    // The branches list and the ancestry set are built afresh for each frame,
    // so they are compared by value: a change of counts must not repaint every
    // edge. The layout is reused until the topology changes.
    return oldDelegate.layout != layout ||
        oldDelegate.colors != colors ||
        !setEquals(oldDelegate.ancestryEdgeIds, ancestryEdgeIds) ||
        !_sameTopology(oldDelegate.branches, branches);
  }

  static bool _sameTopology(List<Branch> a, List<Branch> b) =>
      identical(a, b) ||
      (a.length == b.length &&
          a.indexed.every((entry) =>
              entry.$2.id == b[entry.$1].id &&
              entry.$2.parentId == b[entry.$1].parentId));
}
