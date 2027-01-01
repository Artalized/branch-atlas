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

import '../data/git_provider.dart';
import '../data/topology_config.dart';
import '../theme/atlas_theme.dart';
import 'brand_wordmark.dart';
import 'branch_type_style.dart';
import 'pressable.dart';

/// Every branch by name, grouped by type and filtered by the search box. It is
/// a column beside the graph on a desktop and a drawer on a phone.
class BranchSidebar extends StatelessWidget {
  const BranchSidebar({
    super.key,
    required this.branches,
    required this.config,
    required this.query,
    required this.selectedId,
    required this.onQuery,
    required this.onSelect,
    required this.onCleanUp,
  });

  final List<Branch> branches;
  final AtlasConfig config;
  final String query;
  final String? selectedId;
  final ValueChanged<String> onQuery;
  final ValueChanged<String> onSelect;
  final VoidCallback onCleanUp;

  /// The branches that match, by type, in the order of the type table.
  Map<String, List<Branch>> get _groups {
    final groups = {for (final type in config.types) type.id: <Branch>[]};
    for (final branch in branches) {
      if (branch.name.toLowerCase().contains(query.toLowerCase())) {
        groups.putIfAbsent(branch.type, () => []).add(branch);
      }
    }
    groups.removeWhere((_, members) => members.isEmpty);
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final groups = _groups;
    final rows = <Object>[
      for (final MapEntry(key: type, value: members) in groups.entries) ...[
        (config.labelForType(type), members.length),
        ...members,
      ],
    ];
    return ColoredBox(
      color: colors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Row(
              children: [
                const BrandWordmark(),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text('Branch Atlas',
                      style: AppTypeScale.narration
                          .copyWith(color: colors.textMuted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: _SearchField(query: query, onQuery: onQuery),
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: AppStroke.divider, color: colors.line),
          if (branches.any((branch) => branch.canBeCleanedUp))
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 0),
              child: OutlinedButton.icon(
                onPressed: onCleanUp,
                icon: const Icon(Icons.cleaning_services_outlined,
                    size: AppIconSize.row),
                label: const Text('Clean up merged branches'),
              ),
            ),
          Expanded(
            child: rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: Text('No matching branches',
                        style: AppTypeScale.label
                            .copyWith(color: colors.textMuted)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    itemCount: rows.length,
                    itemBuilder: (context, index) => switch (rows[index]) {
                      (final String title, final int count) =>
                        _SectionHeader(title, count),
                      final Branch branch => _BranchRow(
                          key: ValueKey('row-${branch.id}'),
                          branch: branch,
                          selected: branch.id == selectedId,
                          onTap: () => onSelect(branch.id),
                        ),
                      _ => const SizedBox.shrink(),
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({required this.query, required this.onQuery});

  final String query;
  final ValueChanged<String> onQuery;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  late final _text = TextEditingController(text: widget.query);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return TextField(
      controller: _text,
      onChanged: widget.onQuery,
      style: AppTypeScale.body.copyWith(color: colors.text),
      decoration: InputDecoration(
        hintText: 'Search branches',
        prefixIcon: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Icon(Icons.search,
              size: AppIconSize.row, color: colors.textMuted),
        ),
        prefixIconConstraints: const BoxConstraints(),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, this.count);

  final String title;
  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final style = AppTypeScale.sectionLabel.copyWith(color: colors.textMuted);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.xs),
      child: Row(
        children: [
          Flexible(
            child: Text(title.toUpperCase(),
                style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: AppSpacing.sm),
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm, vertical: AppSpacing.xxs),
            decoration: BoxDecoration(
              color: colors.raised,
              borderRadius: BorderRadius.circular(AppRadius.card),
            ),
            child: Text('$count', style: style),
          ),
        ],
      ),
    );
  }
}

class _BranchRow extends StatelessWidget {
  const _BranchRow({
    super.key,
    required this.branch,
    required this.selected,
    required this.onTap,
  });

  final Branch branch;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final radius = BorderRadius.circular(AppRadius.control);
    final counts = branch.merged
        ? 'merged'
        : [
            if (branch.ahead > 0) '↑${branch.ahead}',
            if (branch.behind > 0) '↓${branch.behind}',
          ].join(' ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: Semantics(
        selected: selected,
        child: Pressable(
          onTap: onTap,
          borderRadius: radius,
          child: Container(
            constraints: BoxConstraints(minHeight: controlHeight),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            decoration: BoxDecoration(
              color: selected
                  ? colors.accent.withValues(alpha: AppOpacity.interactiveTint)
                  : null,
              borderRadius: radius,
            ),
            child: Row(
              children: [
                BranchTypeChip(BranchTypeStyle.of(branch.type)),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(shortBranchName(branch.name),
                      style: AppTypeScale.body.copyWith(
                          color: selected ? colors.accentText : colors.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(counts,
                    style: AppTypeScale.identifier
                        .copyWith(color: colors.textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The name without the prefix that repeats its type, such as `task/`.
String shortBranchName(String name) => name.substring(name.indexOf('/') + 1);
