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

import 'package:flutter/material.dart';

import '../theme/atlas_theme.dart';

/// How a branch type is told apart from the others: by an icon and by one hue
/// of the house style's kind palette, the way the Artalized client marks the
/// kinds of a pipeline node.
enum BranchTypeStyle {
  trunk(Icons.park_outlined),
  develop(Icons.hub_outlined),
  milestone(Icons.flag_outlined),
  task(Icons.assignment_outlined),
  release(Icons.sell_outlined),
  hotfix(Icons.build_outlined),

  /// A type that the served topology declares and this app does not know.
  other(Icons.commit_outlined);

  const BranchTypeStyle(this.icon);

  final IconData icon;

  /// The style for a branch-type id of the served topology.
  static BranchTypeStyle of(String typeId) => switch (typeId) {
        'master' => trunk,
        'develop' => develop,
        'milestone' => milestone,
        'task' => task,
        'release' => release,
        'hotfix' => hotfix,
        _ => other,
      };

  /// The hue of the card outline, the chip and the type label.
  Color hue(NodeKindPalette palette) => switch (this) {
        trunk => palette.start,
        develop => palette.agent,
        milestone => palette.pipeline,
        task => palette.script,
        release => palette.watch,
        hotfix => palette.hitl,
        other => palette.fanOut,
      };
}

/// The solid square with the icon of a branch type.
class BranchTypeChip extends StatelessWidget {
  const BranchTypeChip(this.style, {super.key});

  final BranchTypeStyle style;

  static const double _glyphSize = 11;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      width: AppIconSize.row,
      height: AppIconSize.row,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: style.hue(tokens.kind),
        borderRadius: BorderRadius.circular(AppRadius.badge),
      ),
      child: Icon(style.icon, size: _glyphSize, color: tokens.colors.card),
    );
  }
}
