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

import '../data/artalized/protocol.dart';
import '../theme/atlas_theme.dart';
import '../theme/run_status.dart';

/// A run state as a pill: its glyph and its word on a tint of its hue.
class RunStatusBadge extends StatelessWidget {
  RunStatusBadge(this.state, {super.key, String? label})
      : label = label ?? runStatusLabel(state);

  final String state;
  final String label;

  static const double height = 20;
  static const double _glyphSize = 14;

  @override
  Widget build(BuildContext context) {
    final style = context.tokens.runStatus(state);
    return Container(
      height: height,
      padding: const EdgeInsets.only(left: AppSpacing.xs, right: AppSpacing.sm),
      decoration: BoxDecoration(
        color: style.fill.withValues(alpha: AppOpacity.statusTint),
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.xs,
        children: [
          Icon(style.icon, size: _glyphSize, color: style.fill),
          Flexible(
            child: Text(
              label,
              style: AppTypeScale.caption.copyWith(
                  color: style.text, fontWeight: FontWeight.w600, height: 1.2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// The word for a run state or a node-run status, as in the Artalized client.
String runStatusLabel(String state) => switch (state) {
      RunState.running => 'Running',
      RunState.completed => 'Succeeded',
      RunState.failed => 'Failed',
      NodeRunStatus.hitlNeeded => 'Waiting for you',
      RunState.paused => 'Paused',
      RunState.cancelled => 'Cancelled',
      NodeRunStatus.skipped => 'Skipped',
      RunState.pending => 'Pending',
      '' => 'Pending',
      _ => state[0].toUpperCase() + state.substring(1).replaceAll('_', ' '),
    };
