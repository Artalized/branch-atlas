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

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/atlas_theme.dart';
import 'graph_layout.dart';

/// The whole graph in a small box, with a frame around the part in view. A
/// press or a drag moves the view there.
class GraphMinimap extends StatelessWidget {
  const GraphMinimap({
    super.key,
    required this.layout,
    required this.visible,
    required this.onNavigate,
    this.size = const Size(160, 120),
  });

  final GraphLayout layout;

  /// The part of the graph in view, in the coordinates of the graph.
  final Rect visible;

  /// Called with the point of the graph to centre the view on.
  final ValueChanged<Offset> onNavigate;

  final Size size;

  static const double _frameWidth = 1.5;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final canvas = layout.canvasSize;
    final scale =
        math.min(size.width / canvas.width, size.height / canvas.height);
    final offset = Offset(
      (size.width - canvas.width * scale) / 2,
      (size.height - canvas.height * scale) / 2,
    );

    void navigate(PointerEvent event) {
      final point = (event.localPosition - offset) / scale;
      onNavigate(Offset(
        point.dx.clamp(0, canvas.width),
        point.dy.clamp(0, canvas.height),
      ));
    }

    return Semantics(
      label: 'Map of all branches',
      // The eager recognizer claims the pointer, so that the graph behind the
      // map does not pan along.
      child: RawGestureDetector(
        gestures: {
          EagerGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                  EagerGestureRecognizer.new, (_) {}),
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: navigate,
          onPointerMove: navigate,
          child: Material(
            color: colors.surface,
            elevation: AppElevation.raised,
            borderRadius: BorderRadius.circular(AppRadius.control),
            clipBehavior: Clip.antiAlias,
            child: CustomPaint(
              size: size,
              painter: _MinimapPainter(
                layout: layout,
                visible: visible,
                scale: scale,
                offset: offset,
                nodeColor: colors.lineStrong,
                frameColor: colors.accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MinimapPainter extends CustomPainter {
  const _MinimapPainter({
    required this.layout,
    required this.visible,
    required this.scale,
    required this.offset,
    required this.nodeColor,
    required this.frameColor,
  });

  final GraphLayout layout;
  final Rect visible;
  final double scale;
  final Offset offset;
  final Color nodeColor;
  final Color frameColor;

  Rect _scaled(Rect rect) =>
      offset + rect.topLeft * scale & rect.size * scale;

  @override
  void paint(Canvas canvas, Size size) {
    final node = Paint()..color = nodeColor;
    for (final rect in layout.rects) {
      canvas.drawRect(_scaled(rect), node);
    }
    canvas.drawRect(
      _scaled(visible).intersect(Offset.zero & size),
      Paint()
        ..color = frameColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = GraphMinimap._frameWidth,
    );
  }

  @override
  bool shouldRepaint(_MinimapPainter old) =>
      old.layout != layout ||
      old.visible != visible ||
      old.scale != scale ||
      old.nodeColor != nodeColor ||
      old.frameColor != frameColor;
}
