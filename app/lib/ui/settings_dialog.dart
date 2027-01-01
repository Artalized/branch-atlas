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

import '../data/approval_choice.dart';
import '../data/artalized/protocol.dart';
import '../theme/atlas_theme.dart';
import '../theme/theme_choice.dart';

/// The settings of this device. Each choice applies at once.
class SettingsDialog extends StatelessWidget {
  const SettingsDialog({super.key});

  static const double _width = 420;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(AppSpacing.lg),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: colors.line),
      ),
      title: const Text('Settings'),
      content: SizedBox(
        width: _width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Choice(
              label: 'Ask me before an update is written',
              notifier: approvalChoices[PipelineKind.update]!,
              options: _approvalOptions,
              onChosen: (mode) => chooseApproval(PipelineKind.update, mode),
            ),
            const SizedBox(height: AppSpacing.lg),
            _Choice(
              label: 'Ask me before an integration is written',
              notifier: approvalChoices[PipelineKind.integrate]!,
              options: _approvalOptions,
              onChosen: (mode) => chooseApproval(PipelineKind.integrate, mode),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'If unsure: only when the AI review is not confident enough. '
              'Failing tests and merge conflicts always stop a run.',
              style: AppTypeScale.label.copyWith(color: colors.textMuted),
            ),
            const SizedBox(height: AppSpacing.lg),
            _Choice(
              label: 'Theme',
              notifier: themeChoice,
              options: const {
                ThemeMode.system: 'Auto',
                ThemeMode.dark: 'Dark',
                ThemeMode.light: 'Light',
              },
              onChosen: chooseTheme,
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

const Map<ApprovalMode, String> _approvalOptions = {
  ApprovalMode.whenUnsure: 'If unsure',
  ApprovalMode.always: 'Always',
  ApprovalMode.never: 'Never',
};

/// One setting: its label above the options, of which one is selected.
class _Choice<T extends Object> extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.notifier,
    required this.options,
    required this.onChosen,
  });

  final String label;
  final ValueNotifier<T> notifier;
  final Map<T, String> options;
  final void Function(T value) onChosen;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        label: label,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeSemantics(
              child: Text(label,
                  style: AppTypeScale.body
                      .copyWith(color: context.tokens.colors.text)),
            ),
            const SizedBox(height: AppSpacing.sm),
            ValueListenableBuilder(
              valueListenable: notifier,
              builder: (context, value, _) => SegmentedButton<T>(
                showSelectedIcon: false,
                segments: [
                  for (final MapEntry(key: option, value: name)
                      in options.entries)
                    ButtonSegment(value: option, label: Text(name)),
                ],
                selected: {value},
                onSelectionChanged: (selection) => onChosen(selection.single),
              ),
            ),
          ],
        ),
      );
}
