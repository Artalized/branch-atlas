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
import 'package:flutter/services.dart';

import '../data/artalized/protocol.dart';
import '../data/git_provider.dart';
import '../data/topology_config.dart';
import '../theme/atlas_theme.dart';
import '../theme/run_status.dart';
import 'branch_sidebar.dart';
import 'branch_type_style.dart';

/// The panel of the selected branch: its counts, the two actions that bring
/// them to zero, and the commits that it brings. [width] is 360 for the side
/// panel, or `double.infinity` in the bottom sheet of a phone.
class InspectorPanel extends StatelessWidget {
  const InspectorPanel({
    super.key,
    required this.branch,
    required this.parent,
    required this.config,
    required this.commits,
    required this.busy,
    required this.onIntegrate,
    required this.onUpdate,
    required this.onClose,
    this.width = 360,
  });

  final double width;
  final Branch? branch;
  final Branch? parent;
  final AtlasConfig config;
  final List<Commit> commits;
  final bool busy;
  final VoidCallback onIntegrate;
  final VoidCallback onUpdate;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(left: BorderSide(color: colors.line)),
      ),
      child: branch == null ? null : _details(context),
    );
  }

  Widget _details(BuildContext context) {
    final tokens = context.tokens;
    final colors = tokens.colors;
    final caption = AppTypeScale.caption.copyWith(color: colors.textMuted);
    final section = AppTypeScale.sectionLabel.copyWith(color: colors.textMuted);
    final b = branch!;
    final type = BranchTypeStyle.of(b.type);
    final isRoot = b.parentId == null;
    final parentName = parent == null ? null : shortBranchName(parent!.name);
    // The strategy is resolved server-side and arrives on the branch record;
    // the config supplies its label only, so the inspector never re-classifies
    // the branch name against a locally held type table.
    final strategyLabel = config.labelForStrategy(b.strategy);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              BranchTypeChip(type),
              const SizedBox(width: AppSpacing.xs + AppSpacing.xxs),
              Expanded(
                child: Text(config.labelForType(b.type),
                    style: AppTypeScale.identifier
                        .copyWith(color: type.hue(tokens.kind))),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Close',
                onPressed: onClose,
              ),
            ],
          ),
          Text(shortBranchName(b.name),
              style: AppTypeScale.narration.copyWith(color: colors.text)),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            isRoot ? 'no upstream' : 'from $parentName',
            style: AppTypeScale.identifier.copyWith(color: colors.textMuted),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (!isRoot) ...[
            if (b.merged)
              _MergedNotice(branchName: b.name, parentName: '$parentName')
            else ...[
              Row(
                children: [
                  Expanded(child: _Count('Ahead', '↑', b.ahead)),
                  Expanded(child: _Count('Behind', '↓', b.behind)),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                width: double.infinity,
                height: controlHeight,
                child: FilledButton(
                  onPressed: b.ahead > 0 && !busy ? onIntegrate : null,
                  child: _actionLabel('Integrate into $parentName'
                      '${strategyLabel == null ? '' : ' · $strategyLabel'}'),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                width: double.infinity,
                height: controlHeight,
                child: OutlinedButton(
                  onPressed: b.behind > 0 && !busy ? onUpdate : null,
                  child: _actionLabel('Update from $parentName'),
                ),
              ),
            ],
          ],
          if (busy) ...[
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                SizedBox.square(
                  dimension: AppSpacing.md,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: tokens.runStatus(RunState.running).fill,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Evaluating — optimistic, awaiting confirmation…',
                    style: caption,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
          Text('COMMITS IT BRINGS', style: section),
          const SizedBox(height: AppSpacing.xs),
          Text(
            commits.isEmpty && b.ahead > 0
                ? 'Loading…'
                : '${_commitCount(commits.where((c) => !c.onParent).length)} not yet on '
            '${parentName ?? 'parent'} · tagged ones already merged up',
            style: caption,
          ),
          const SizedBox(height: AppSpacing.sm),
          ...commits.map((c) => _CommitRow(commit: c, parentName: parentName)),
        ],
      ),
    );
  }

  static Widget _actionLabel(String text) =>
      Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
}

/// Stands in for the actions of a branch whose work is already in its parent.
class _MergedNotice extends StatelessWidget {
  const _MergedNotice({required this.branchName, required this.parentName});

  final String branchName;
  final String parentName;

  /// Quoted for a shell, because a branch name may hold characters such as `&`.
  String get _command =>
      "git branch -D '${branchName.replaceAll("'", r"'\''")}'";

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.sm,
      children: [
        Text('Already merged',
            style: AppTypeScale.body
                .copyWith(color: colors.text, fontWeight: FontWeight.w600)),
        Text(
          '$parentName already has the work of this branch. If you no longer '
          'need it, you can delete it in a terminal:',
          style: AppTypeScale.body.copyWith(color: colors.textMuted),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.only(left: AppSpacing.sm),
          decoration: BoxDecoration(
            color: colors.raised,
            borderRadius: BorderRadius.circular(AppRadius.control),
          ),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: SelectableText(_command,
                      style: AppTypeScale.identifier
                          .copyWith(color: colors.text)),
                ),
              ),
              IconButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: _command)),
                tooltip: 'Copy the command',
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.label, this.arrow, this.count);

  final String label;
  final String arrow;
  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.xxs,
      children: [
        Text(label.toUpperCase(),
            style:
                AppTypeScale.sectionLabel.copyWith(color: colors.textMuted)),
        Text('$arrow $count',
            style: AppTypeScale.identifier.copyWith(
                color: count == 0 ? colors.textFaint : colors.text)),
      ],
    );
  }
}

String _commitCount(int count) => count == 1 ? '1 commit' : '$count commits';

class _CommitRow extends StatelessWidget {
  const _CommitRow({required this.commit, required this.parentName});

  final Commit commit;
  final String? parentName;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final caption = AppTypeScale.caption.copyWith(color: colors.textFaint);
    // A commit that the parent already has recedes into muted text.
    final merged = commit.onParent;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.xxs,
        children: [
          Row(
            children: [
              Text(commit.hash,
                  style: AppTypeScale.identifier
                      .copyWith(color: colors.textMuted)),
              const SizedBox(width: AppSpacing.sm),
              if (merged && parentName != null)
                Expanded(
                  child: Text('on $parentName',
                      style: caption,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
            ],
          ),
          Text(commit.message,
              style: AppTypeScale.body.copyWith(
                  color: merged ? colors.textMuted : colors.text)),
          Text('${commit.author} · ${_relative(commit.mins)}', style: caption),
        ],
      ),
    );
  }

  static String _relative(int mins) {
    if (mins < 60) {
      return '${mins}m ago';
    }
    if (mins < 1440) {
      return '${(mins / 60).floor()}h ago';
    }
    return '${(mins / 1440).floor()}d ago';
  }
}
