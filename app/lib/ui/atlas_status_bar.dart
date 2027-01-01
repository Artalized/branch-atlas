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
import '../data/run_activity.dart';
import '../theme/atlas_theme.dart';
import '../theme/run_status.dart';

/// The bar along the bottom of the window: what the app is connected to on the
/// left, and counts on the right.
class AtlasStatusBar extends StatelessWidget {
  const AtlasStatusBar({
    super.key,
    required this.serverUrl,
    required this.branchCount,
    this.runActivity,
  });

  /// Null for the offline demonstration.
  final String? serverUrl;
  final int branchCount;
  final RunActivityController? runActivity;

  static const double _iconSize = 14;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final colors = tokens.colors;
    final style = AppTypeScale.sectionLabel.copyWith(color: colors.text);
    final muted = style.copyWith(color: colors.textMuted);
    final connected = serverUrl != null;
    return ColoredBox(
      color: colors.chrome,
      child: SafeArea(
        top: false,
        child: Container(
          height: AppSpacing.statusBarHeight,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            children: [
              Icon(
                connected ? AppIcons.succeeded : Icons.cloud_off_outlined,
                size: _iconSize,
                color: connected
                    ? tokens.runStatus(RunState.completed).fill
                    : colors.textMuted,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(connected ? 'Connected' : 'Demo data', style: style),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Text(serverUrl ?? '',
                    style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              _count(AppIcons.pipeline, branchCount, 'Branches', style, muted),
              if (runActivity case final activity?)
                ListenableBuilder(
                  listenable: activity,
                  builder: (context, _) => Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.lg),
                    child: _count(Icons.play_circle_outline,
                        activity.activities.length, 'Runs', style, muted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _count(IconData icon, int count, String label, TextStyle style,
          TextStyle muted) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.xs,
        children: [
          Icon(icon, size: _iconSize, color: style.color),
          Text('$count', style: style),
          Text(label, style: muted),
        ],
      );
}
