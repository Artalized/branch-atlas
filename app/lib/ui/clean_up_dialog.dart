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
import '../theme/atlas_theme.dart';

/// Asks which of the merged [branches] to delete, and pops with their ids. The
/// branches that have to stay are listed with the reason.
class CleanUpDialog extends StatefulWidget {
  const CleanUpDialog({super.key, required this.branches});

  final List<Branch> branches;

  @override
  State<CleanUpDialog> createState() => _CleanUpDialogState();
}

class _CleanUpDialogState extends State<CleanUpDialog> {
  static const double _width = 480;

  final Set<String> _unticked = {};

  List<Branch> get _deletable =>
      widget.branches.where((branch) => branch.canBeCleanedUp).toList();

  List<Branch> get _kept =>
      widget.branches.where((branch) => !branch.canBeCleanedUp).toList();

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final note = AppTypeScale.label.copyWith(color: colors.textMuted);
    final chosen = [
      for (final branch in _deletable)
        if (!_unticked.contains(branch.id)) branch.id,
    ];
    final rows = <Widget>[
      for (final branch in _deletable) _row(branch, colors),
      if (_kept.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(
              top: AppSpacing.lg, bottom: AppSpacing.xs),
          child: Text('These stay', style: note),
        ),
      for (final branch in _kept)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Text('${branch.name}: ${branch.keptBecause}', style: note),
        ),
    ];
    return AlertDialog(
      insetPadding: const EdgeInsets.all(AppSpacing.lg),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: colors.line),
      ),
      title: const Text('Clean up merged branches'),
      content: SizedBox(
        width: _width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'The work of these branches is already in the branch they came '
              'from. Untick what you want to keep. Only your local branches '
              'are deleted, and the result shows how to bring each one back.',
              style: note,
            ),
            const SizedBox(height: AppSpacing.md),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (_, index) => rows[index],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed:
              chosen.isEmpty ? null : () => Navigator.pop(context, chosen),
          child: Text(chosen.length == 1
              ? 'Delete 1 branch'
              : 'Delete ${chosen.length} branches'),
        ),
      ],
    );
  }

  Widget _row(Branch branch, AppColorRamp colors) => CheckboxListTile(
        value: !_unticked.contains(branch.id),
        onChanged: (ticked) => setState(() {
          if (ticked ?? false) {
            _unticked.remove(branch.id);
          } else {
            _unticked.add(branch.id);
          }
        }),
        title: Text(branch.name,
            style: AppTypeScale.identifier.copyWith(color: colors.text)),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        dense: true,
        visualDensity: VisualDensity.compact,
      );
}
