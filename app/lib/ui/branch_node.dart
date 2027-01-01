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
import '../data/git_provider.dart';
import '../theme/atlas_theme.dart';
import '../theme/run_status.dart';
import 'branch_sidebar.dart';
import 'branch_type_style.dart';
import 'graph_layout.dart';
import 'pressable.dart';
import 'run_status_badge.dart';

/// Post-settle pulse target kind.
enum PulseKind { none, ok, fail, live }

/// The card of one branch, built like a node card in the Artalized client: an
/// outline, a chip and a label in the hue of the branch type, the name, where
/// it branches from, and how far it is ahead and behind. While an action is in
/// flight the card has an "Evaluating" badge and a breathing ring, both in the
/// colour of a running run. The selected card has an accent ring around it.
///
/// The card geometry is fixed because the graph layout positions nodes and
/// routes edges against those exact dimensions, so its chrome renders at an
/// unscaled text size: an elevated system font scale would otherwise push the
/// contents past the card height and hide the ahead/behind counts behind an
/// overflow banner. Text outside the graph canvas still honours the user's
/// accessibility setting.
class BranchNodeCard extends StatefulWidget {
  const BranchNodeCard({
    super.key,
    required this.branch,
    required this.typeLabel,
    this.parentName,
    required this.selected,
    required this.evaluating,
    required this.pulse,
    required this.dimmed,
    required this.onTap,
  });

  final Branch branch;

  /// Display label for the branch's type, resolved from the served type table
  /// by the caller; never the raw type id unless the table declares none.
  final String typeLabel;

  /// The short name of the branch it comes from; null for a trunk.
  final String? parentName;

  final bool selected;
  final bool evaluating;
  final PulseKind pulse;
  final bool dimmed;
  final VoidCallback onTap;

  @override
  State<BranchNodeCard> createState() => _BranchNodeCardState();
}

class _BranchNodeCardState extends State<BranchNodeCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breatheController;

  @override
  void initState() {
    super.initState();
    _breatheController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    _syncBreathing();
  }

  @override
  void didUpdateWidget(covariant BranchNodeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncBreathing();
  }

  void _syncBreathing() {
    if (widget.evaluating) {
      if (!_breatheController.isAnimating) {
        _breatheController.repeat(reverse: true);
      }
    } else {
      if (_breatheController.isAnimating) {
        _breatheController
          ..stop()
          ..value = 0;
      }
    }
  }

  @override
  void dispose() {
    _breatheController.dispose();
    super.dispose();
  }

  /// The ring around the card: what just happened to the branch, or that a run
  /// is working on it.
  List<BoxShadow> _ring(AtlasTokens tokens, double breathe) {
    BoxShadow ring(Color color, double spread) => BoxShadow(
          color: color.withValues(alpha: AppOpacity.interactiveTint),
          spreadRadius: spread,
        );
    if (widget.evaluating) {
      final running = tokens.runStatus(RunState.running).fill;
      return [ring(running, AppSpacing.sm * breathe)];
    }
    return switch (widget.pulse) {
      PulseKind.ok => [
          ring(tokens.runStatus(RunState.completed).fill, AppSpacing.sm),
        ],
      PulseKind.fail => [
          ring(tokens.runStatus(RunState.failed).fill, AppSpacing.sm),
        ],
      // New counts are information and not a run state, so they have no hue.
      PulseKind.live => [ring(tokens.colors.textFaint, AppSpacing.sm)],
      PulseKind.none => const [],
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final colors = tokens.colors;
    final hue = BranchTypeStyle.of(widget.branch.type).hue(tokens.kind);
    final card = AnimatedBuilder(
      animation: _breatheController,
      builder: (context, child) {
        final breathe = widget.evaluating ? _breatheController.value : 0.0;
        return AnimatedOpacity(
          duration: AppMotion.panel,
          opacity: widget.dimmed ? 0.24 : 1,
          child: Pressable(
            onTap: widget.evaluating ? null : widget.onTap,
            borderRadius: _radius,
            showsHover: false,
            child: Container(
              width: GraphLayout.nodeWidth,
              height: widget.branch.parentId == null
                  ? GraphLayout.rootHeight
                  : GraphLayout.nodeHeight,
              decoration: BoxDecoration(
                color: colors.card,
                borderRadius: _radius,
                boxShadow: _ring(tokens, breathe),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: _radius,
                border: Border.all(color: hue, width: AppStroke.nodeOutline),
              ),
              child: child,
            ),
          ),
        );
      },
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1,
        child: _NodeContents(
          branch: widget.branch,
          typeLabel: widget.typeLabel,
          parentName: widget.parentName,
          hue: hue,
          evaluating: widget.evaluating,
          pulse: widget.pulse,
        ),
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        card,
        if (widget.selected)
          Positioned.fill(
            left: -_selectionGap,
            top: -_selectionGap,
            right: -_selectionGap,
            bottom: -_selectionGap,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(AppRadius.card + _selectionGap),
                  border: Border.all(
                      color: colors.focusRing, width: AppStroke.focusRing),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// How far outside the card the ring of a selected branch is.
const double _selectionGap = 4;

const BorderRadius _radius = BorderRadius.all(Radius.circular(AppRadius.card));

class _NodeContents extends StatelessWidget {
  const _NodeContents({
    required this.branch,
    required this.typeLabel,
    required this.parentName,
    required this.hue,
    required this.evaluating,
    required this.pulse,
  });

  final Branch branch;
  final String typeLabel;
  final String? parentName;
  final Color hue;
  final bool evaluating;
  final PulseKind pulse;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final detail = AppTypeScale.identifier
        .copyWith(color: colors.textMuted, height: 1.4);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm + AppStroke.nodeOutline,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: RunStatusBadge.height, child: _header()),
          const SizedBox(height: AppSpacing.sm),
          Text(
            shortBranchName(branch.name),
            style: AppTypeScale.body.copyWith(
                color: colors.text, fontWeight: FontWeight.w600, height: 1.3),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            branch.parentId == null
                ? 'no upstream'
                : 'from ${parentName ?? branch.parentId}',
            style: detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (branch.parentId != null) ...[
            const SizedBox(height: AppSpacing.xs),
            if (branch.merged)
              Text('already merged', style: detail)
            else
              Row(
                spacing: AppSpacing.md,
                children: [
                  _count(colors, detail, '↑', branch.ahead),
                  _count(colors, detail, '↓', branch.behind),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _header() {
    final badge = pulse == PulseKind.fail
        ? RunStatusBadge(RunState.failed)
        : evaluating
            ? RunStatusBadge(RunState.running, label: 'Evaluating')
            : null;
    return Row(
      children: [
        BranchTypeChip(BranchTypeStyle.of(branch.type)),
        const SizedBox(width: AppSpacing.xs + AppSpacing.xxs),
        Expanded(
          child: Text(
            typeLabel,
            style: AppTypeScale.identifier.copyWith(color: hue, height: 1.2),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ?badge,
      ],
    );
  }

  /// A zero recedes, so that the branches with work to do stand out.
  Widget _count(
          AppColorRamp colors, TextStyle style, String arrow, int count) =>
      Text('$arrow $count',
          style: count == 0
              ? style.copyWith(color: colors.textFaint)
              : style.copyWith(color: colors.text));
}
