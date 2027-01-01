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

import 'git_provider.dart';

/// A predicted patch to a single branch's counts.
class CountPatch {
  const CountPatch({this.ahead, this.behind});
  final int? ahead;
  final int? behind;
}

/// An in-flight optimistic action carrying the predicted patch applied to the
/// displayed model until the backend confirms or rejects it.
class OptimisticAction {
  OptimisticAction({
    required this.id,
    required this.kind,
    required this.branchId,
    required this.patch,
  });

  final String id;
  final String kind; // a [PipelineKind]
  final String branchId;
  final Map<String, CountPatch> patch;
}

/// Pure optimistic-prediction helpers — the core "predict → reconcile" logic,
/// kept free of Flutter so it can be unit-tested directly.
class Optimistic {
  Optimistic._();

  /// The displayed model = authoritative truth merged with every in-flight
  /// action's predicted patch.
  static Map<String, Branch> displayed(
    List<Branch> truth,
    List<OptimisticAction> actions,
  ) {
    final map = <String, Branch>{
      for (final b in truth) b.id: b.copyWith(),
    };
    for (final action in actions) {
      action.patch.forEach((id, patch) {
        final branch = map[id];
        if (branch != null) {
          map[id] = branch.copyWith(
            ahead: patch.ahead ?? branch.ahead,
            behind: patch.behind ?? branch.behind,
          );
        }
      });
    }
    return map;
  }

  /// Predict the optimistic result of an action from the current display.
  ///
  /// - `update` → the branch is no longer behind.
  /// - `integrate` → the branch's ahead drops to 0; the parent gains `landed`
  ///   commits (squash collapses to 1, else the full count); every sibling
  ///   gains `landed` to its behind.
  static Map<String, CountPatch> predict(
    String kind,
    String id,
    Map<String, Branch> displayed,
  ) {
    final branch = displayed[id];
    if (branch == null) {
      return const {};
    }
    if (kind == 'update') {
      return {id: const CountPatch(behind: 0)};
    }
    final parentId = branch.parentId;
    final parent = parentId == null ? null : displayed[parentId];
    final amount = branch.ahead;
    final landed = branch.strategy == 'squash' ? (amount > 0 ? 1 : 0) : amount;
    final patch = <String, CountPatch>{id: const CountPatch(ahead: 0)};
    if (parent != null) {
      patch[parent.id] = CountPatch(ahead: parent.ahead + landed);
      for (final other in displayed.values) {
        if (other.parentId == parent.id && other.id != id) {
          patch[other.id] = CountPatch(behind: other.behind + landed);
        }
      }
    }
    return patch;
  }
}
