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

import 'package:flutter/widgets.dart';

import '../data/artalized/protocol.dart';
import 'atlas_theme.dart';

/// How one run or node-run state looks: [fill] for its glyph and tint, [text]
/// for its word, which needs more contrast than the fill has.
class RunStatusStyle {
  const RunStatusStyle(this.fill, this.text, this.icon);

  final Color fill;
  final Color text;
  final IconData icon;
}

/// The only way from a state to a status hue, with the same meaning as in the
/// Artalized client.
extension RunStatusLookup on AtlasTokens {
  /// The style of a run state or a node-run status as it is on the wire. An
  /// unknown state looks like a pending one: hollow, with no hue.
  RunStatusStyle runStatus(String state) => switch (state) {
        RunState.running || 'retrying' => RunStatusStyle(
            status.running, status.runningText, AppStatusIcons.running),
        RunState.completed => RunStatusStyle(
            status.succeeded, status.succeededText, AppIcons.succeeded),
        RunState.failed =>
          RunStatusStyle(status.failed, status.failedText, AppIcons.failed),
        NodeRunStatus.hitlNeeded => RunStatusStyle(status.waitingForHuman,
            status.waitingText, AppStatusIcons.waitingForHuman),
        // It ran clean but did not deliver, so a person has to look at it.
        'incomplete' => RunStatusStyle(status.waitingForHuman,
            status.waitingText, AppStatusIcons.incomplete),
        RunState.paused => RunStatusStyle(
            status.paused, status.waitingText, AppStatusIcons.paused),
        'recovering' => RunStatusStyle(status.recovering, status.recoveringText,
            AppStatusIcons.recovering),
        RunState.cancelled => RunStatusStyle(
            status.cancelled, colors.textMuted, AppStatusIcons.cancelled),
        NodeRunStatus.skipped => RunStatusStyle(
            status.skipped, colors.textMuted, AppStatusIcons.skipped),
        _ => RunStatusStyle(
            status.pendingBorder, colors.textMuted, AppIcons.pending),
      };
}
