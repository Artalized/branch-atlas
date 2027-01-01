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
import 'run_status_badge.dart';

/// Live pipeline-run activity view. Renders every run the
/// [RunActivityController] is surfacing: for each run, its flat list of node
/// runs with a live status, the streamed output tail beneath each node run, any
/// inline human turn, and the run's overall result. The delivered run model has
/// no phase level (Section 7.5), so neither does this view.
///
/// The rebuild scope is deliberately narrow so streamed output updates
/// incrementally without re-rendering the whole view (AC-002): the controller's
/// listener rebuilds only the set of run cards; each run card listens to its own
/// [RunActivity]; and each node's output tail listens to its own [RunNodeView],
/// so an appended line repaints only that one node's list.
class RunActivityView extends StatelessWidget {
  const RunActivityView({
    super.key,
    required this.controller,
    required this.branchLabel,
  });

  final RunActivityController controller;

  /// Resolves a branch id to its short display name for the run title.
  final String Function(String branchId) branchLabel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final activities = controller.activities;
        if (activities.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final activity in activities)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _RunCard(
                  key: ValueKey('run-${activity.runId}'),
                  activity: activity,
                  label: branchLabel(activity.branchId),
                  onDismiss: () => controller.dismiss(activity),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One run. It folds to its header once it succeeds, because the graph lies
/// under it; a failed run stays open to show where it stopped, and a clean-up
/// to show how to bring a branch back.
class _RunCard extends StatefulWidget {
  const _RunCard({
    super.key,
    required this.activity,
    required this.label,
    required this.onDismiss,
  });

  final RunActivity activity;
  final String label;
  final VoidCallback onDismiss;

  @override
  State<_RunCard> createState() => _RunCardState();
}

class _RunCardState extends State<_RunCard> {
  RunActivity get activity => widget.activity;

  /// What the person chose, or null while the card decides for itself.
  bool? _chosenOpen;

  bool get _isOpen =>
      _chosenOpen ??
      (activity.overallState != RunState.completed ||
          activity.kind == PipelineKind.cleanUp);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: activity,
      builder: (context, _) {
        final colors = context.tokens.colors;
        return Container(
          width: 300,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: colors.card,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: colors.lineStrong),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(colors),
              if (activity.hitlRequest != null) ...[
                const SizedBox(height: AppSpacing.sm),
                _HitlPromptCard(activity: activity),
              ],
              if (_isOpen) const SizedBox(height: AppSpacing.sm),
              // Key each card by its stable node_run_id so a re-ordered rebuild
              // moves the existing _NodeCardState — its scroll offset and
              // auto-follow flag — with its node run rather than rebinding it to
              // a different one by slot index.
              if (_isOpen)
                for (final nodeRun in activity.nodeRuns)
                  _NodeCard(
                      key: ValueKey('node-${nodeRun.nodeRunId}'), node: nodeRun),
            ],
          ),
        );
      },
    );
  }

  Widget _header(AppColorRamp colors) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${activity.kindLabel} ${widget.label}',
                style: AppTypeScale.narration.copyWith(color: colors.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'run ${activity.runId}',
                style: AppTypeScale.identifier
                    .copyWith(color: colors.textFaint),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        RunStatusBadge(activity.overallState),
        if (activity.isTerminal) ...[
          IconButton(
            onPressed: () => setState(() => _chosenOpen = !_isOpen),
            tooltip: _isOpen ? 'Hide steps' : 'Show steps',
            icon: Icon(_isOpen ? Icons.expand_less : Icons.expand_more),
          ),
          IconButton(
            onPressed: widget.onDismiss,
            tooltip: 'Dismiss run',
            icon: const Icon(Icons.close),
          ),
        ],
      ],
    );
  }
}

/// A single node run: its label, status, and its streamed output tail. Listens
/// to its own [RunNodeView] so an appended output chunk rebuilds only this card,
/// and auto-follows the tail while the node run is running (D1).
class _NodeCard extends StatefulWidget {
  const _NodeCard({super.key, required this.node});

  final RunNodeView node;

  @override
  State<_NodeCard> createState() => _NodeCardState();
}

class _NodeCardState extends State<_NodeCard> {
  final ScrollController _scroll = ScrollController();

  // Auto-follow the tail while running; detach when the user scrolls up and
  // re-attach once they scroll back to the bottom (the log-view behavior D1
  // specifies).
  bool _follow = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) {
      return;
    }
    final position = _scroll.position;
    if (!position.hasContentDimensions) {
      return;
    }
    _follow = position.pixels >= position.maxScrollExtent - 4;
  }

  void _followTail() {
    if (!_follow || widget.node.status != NodeRunStatus.running) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) {
        return;
      }
      final max = _scroll.position.maxScrollExtent;
      if (_scroll.position.pixels < max) {
        _scroll.jumpTo(max);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.node,
      builder: (context, _) {
        _followTail();
        final node = widget.node;
        final tokens = context.tokens;
        final status = tokens.runStatus(node.status);
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(status.icon, size: AppIconSize.row, color: status.fill),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      node.label,
                      style: AppTypeScale.body
                          .copyWith(color: tokens.colors.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  RunStatusBadge(node.status),
                ],
              ),
              if (node.tail.length > 0 || node.tail.isTruncated)
                _OutputTail(node: node, scroll: _scroll),
            ],
          ),
        );
      },
    );
  }
}

/// The bounded, scrollable output tail rendered in a fixed max-height region via
/// a [ListView.builder]. An explicit marker shows when chunks have dropped off
/// the front of the ring buffer (D1).
class _OutputTail extends StatelessWidget {
  const _OutputTail({required this.node, required this.scroll});

  static const double _runningHeight = 92;

  /// Room for a result to read whole, such as how to bring a branch back.
  static const double _finishedHeight = 200;

  final RunNodeView node;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final running = node.status == NodeRunStatus.running;
    final chunks = node.tail.chunks;
    final showMarker = node.tail.isTruncated;
    final itemCount = chunks.length + (showMarker ? 1 : 0);
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.xs),
      constraints:
          BoxConstraints(maxHeight: running ? _runningHeight : _finishedHeight),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: colors.line),
      ),
      child: SelectionArea(
        child: ListView.builder(
          controller: scroll,
          primary: false,
          shrinkWrap: true,
          itemCount: itemCount,
          itemBuilder: (context, index) {
            if (showMarker && index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                child: Text(
                  '… ${node.tail.truncatedCount} earlier chunks',
                  style: AppTypeScale.caption.copyWith(color: colors.textFaint),
                ),
              );
            }
            final chunk = chunks[index - (showMarker ? 1 : 0)];
            return Text(
              chunk.content,
              // An error stream is not a failed run, so it stands out by strength
              // and not by the failed hue.
              style: AppTypeScale.code.copyWith(
                color:
                    chunk.stream == 'stderr' ? colors.text : colors.textMuted,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The open human turn. The decision options are carried in the prompt text the
/// interactive node wrote — there is no options array on the wire — so the card
/// shows the prompt verbatim and sends the human's answer as free text. The
/// engine validates it against the options and re-prompts on a non-member value
/// rather than letting the client decide unilaterally (Section 7.3).
class _HitlPromptCard extends StatefulWidget {
  const _HitlPromptCard({required this.activity});

  final RunActivity activity;

  @override
  State<_HitlPromptCard> createState() => _HitlPromptCardState();
}

class _HitlPromptCardState extends State<_HitlPromptCard> {
  final TextEditingController _answer = TextEditingController();

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  void _send() {
    final response = _answer.text.trim();
    if (response.isEmpty) {
      return;
    }
    _answer.clear();
    widget.activity.respondHitl(response);
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.activity.hitlRequest!;
    final tokens = context.tokens;
    final waiting = tokens.runStatus(NodeRunStatus.hitlNeeded);
    final body = AppTypeScale.body.copyWith(color: tokens.colors.text);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: waiting.fill),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(waiting.icon, size: AppIconSize.row, color: waiting.fill),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(request.nodeLabel ?? 'Needs your input',
                    style: AppTypeScale.label.copyWith(color: waiting.text)),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(request.prompt, style: body),
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: TextField(
                  controller: _answer,
                  onSubmitted: (_) => _send(),
                  style: body,
                  decoration: const InputDecoration(hintText: 'Your answer'),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton(onPressed: _send, child: const Text('Send')),
            ],
          ),
        ],
      ),
    );
  }
}
