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

import 'dart:async';
import 'dart:math';

import 'topology_config.dart';

/// A normalized branch node in the read model. `type`, `parentId`, and
/// `strategy` are derived from the [AtlasConfig] applied to the branch names —
/// git itself stores none of them.
class Branch {
  Branch({
    required this.id,
    required this.name,
    required this.type,
    required this.parentId,
    required this.ahead,
    required this.behind,
    required this.strategy,
    this.merged = false,
    this.keptBecause,
  });

  final String id;
  final String name;
  String type;
  String? parentId;
  int ahead;
  int behind;
  String? strategy;

  /// Whether the parent already holds the work of this branch, so that it can
  /// be deleted.
  final bool merged;

  /// Why a clean-up leaves this branch alone, such as an open worktree, or null.
  final String? keptBecause;

  bool get canBeCleanedUp => merged && keptBecause == null;

  Branch copyWith({int? ahead, int? behind}) => Branch(
        id: id,
        name: name,
        type: type,
        parentId: parentId,
        ahead: ahead ?? this.ahead,
        behind: behind ?? this.behind,
        strategy: strategy,
        merged: merged,
        keptBecause: keptBecause,
      );
}

/// A commit a branch would bring on merge. `onParent` flags commits already
/// present on the parent (shown dimmed in the inspector).
class Commit {
  Commit({
    required this.hash,
    required this.message,
    required this.author,
    required this.mins,
    required this.onParent,
  });

  final String hash;
  final String message;
  final String author;
  int mins;
  bool onParent;
}

class Graph {
  Graph(this.branches);
  final List<Branch> branches;
}

/// READ MODEL — owns branch state + commits and pushes updates. The UI is a
/// pure function of [getGraph] + in-flight command status; it never touches git.
abstract class GitProvider {
  Graph getGraph();
  List<Commit> getCommits(String id);
  AtlasConfig getConfig();

  /// Subscribe to graph changes; the returned callback unsubscribes.
  void Function() subscribe(void Function(Graph graph) listener);
}

/// COMMANDS — every action is async and may reject. A rejection means the
/// operation was refused (merge conflict, permission, …) and the UI rolls its
/// optimistic prediction back.
abstract class GitExecutor {
  Future<void> integrate(String id);
  Future<void> update(String id);

  /// Delete the local branches [ids], as far as they are still merged.
  Future<void> cleanUp(List<String> ids);
}

/// Optional capability: synthesize local "live" activity for demo mode. Only
/// the in-memory [MockGitProvider] implements this; a real WebSocket-backed
/// provider receives live deltas over its subscription instead of being driven
/// by the UI. Keeping `drift()` here rather than on [GitProvider] is the narrow
/// abstraction the read-binding design fixes — the mock-only method is never
/// promoted into the provider contract (Design Decision D1).
abstract class LiveSimulator {
  /// Fire one live-mode drift and return the changed branch id, if any.
  String? drift();
}

/// In-memory reference implementation. Backs the entire UI with no server and
/// no local git — this is the AC-005 contract the spike proves.
class MockGitProvider implements GitProvider, LiveSimulator {
  MockGitProvider({AtlasConfig? config, Random? random})
      : _config = config ?? AtlasConfig.demo(),
        _random = random ?? Random() {
    _branches = _seed();
    _deriveTopology();
  }

  final AtlasConfig _config;
  final Random _random;
  late List<Branch> _branches;
  final Map<String, List<Commit>> _commits = {};
  final List<void Function(Graph)> _subscribers = [];
  int _hashCounter = 0x4f2a1;

  static const List<String> _authors = [
    'Mara K.',
    'Devin O.',
    'Priya S.',
    'Luca R.',
    'Sam T.',
  ];
  static const List<String> _driftMessages = [
    'Fix edge case in validation',
    'Extract shared helper',
    'Add regression test',
    'Handle null response',
    'Tighten error copy',
    'Guard against retry storm',
    'Cache lookup result',
    'Polish loading state',
  ];

  List<Branch> _seed() {
    Commit c(String h, String m, String a, int mins, [bool onParent = false]) =>
        Commit(hash: h, message: m, author: a, mins: mins, onParent: onParent);

    void register(String id, List<Commit> commits) => _commits[id] = commits;

    register('master', [
      c('a1f9c02', 'Release 1.4.1', 'Sam T.', 2880),
      c('7d3e118', 'Bump dependencies', 'Devin O.', 4320),
    ]);
    register('develop', [
      c('b62a0f5', 'Merge search-revamp groundwork', 'Priya S.', 120),
      c('9c418ad', 'Wire feature flags service', 'Mara K.', 300),
      c('4ee2b71', 'Shared toast component', 'Luca R.', 640),
      c('a1f9c02', 'Release 1.4.1', 'Sam T.', 2880, true),
    ]);
    register('ms-auth', [
      c('f19d7c2', 'Session store abstraction', 'Mara K.', 45),
      c('3ab0e94', 'Auth error taxonomy', 'Devin O.', 180),
      c('c7712fd', 'Login rate limiting', 'Mara K.', 410),
      c('9c418ad', 'Wire feature flags service', 'Mara K.', 300, true),
    ]);
    register('ms-billing', [
      c('82be013', 'Proration calculator', 'Luca R.', 90),
      c('55c9a2e', 'Dunning email hooks', 'Priya S.', 520),
      c('4ee2b71', 'Shared toast component', 'Luca R.', 640, true),
    ]);
    register('ms-search', [
      c('d0a4f88', 'Ranking v2 experiment', 'Priya S.', 30),
      c('1b7e6c0', 'Query parser rewrite', 'Devin O.', 240),
      c('b62a0f5', 'Merge search-revamp groundwork', 'Priya S.', 120, true),
    ]);
    register('t-login', [
      c('e91c045', 'Inline validation states', 'Mara K.', 20),
      c('7742a1b', 'Password reveal toggle', 'Mara K.', 70),
      c('2c50fd9', 'Accessibility labels', 'Devin O.', 130),
    ]);
    register('t-oauth', [
      c('aa3f7e1', 'Handle consent revocation', 'Devin O.', 15),
      c('66b1d40', 'Token refresh backoff', 'Devin O.', 95),
      c('f19d7c2', 'Session store abstraction', 'Mara K.', 45, true),
    ]);
    register('t-session', [
      c('90ce2b7', 'Silent refresh on focus', 'Mara K.', 300),
      c('3ab0e94', 'Auth error taxonomy', 'Devin O.', 180, true),
    ]);
    register('t-stripe', [
      c('4f8a2c1', 'Idempotency keys', 'Luca R.', 40),
      c('7bd3900', 'Signature verification', 'Luca R.', 110),
    ]);
    register('t-invoice', [
      c('82be013', 'Proration calculator', 'Luca R.', 90, true),
      c('55c9a2e', 'Dunning email hooks', 'Priya S.', 520, true),
    ]);
    register('t-index', [
      c('cf1902a', 'Batch reindex queue', 'Priya S.', 25),
      c('11d7e63', 'Backpressure metrics', 'Devin O.', 150),
    ]);
    register('t-typeahead', [
      c('d0a4f88', 'Ranking v2 experiment', 'Priya S.', 30, true),
      c('a5590be', 'Debounced suggest fetch', 'Sam T.', 200),
    ]);
    register('release', [
      c('c0ffee9', 'Cut 1.5 RC', 'Sam T.', 700),
    ]);
    register('hotfix', [
      c('badf00d', 'Patch CSRF cookie flag', 'Devin O.', 55),
      c('deadb1f', 'Fix crash on empty cart', 'Luca R.', 210),
    ]);

    Branch b(String id, String name, int ahead, int behind) => Branch(
          id: id,
          name: name,
          type: 'task',
          parentId: null,
          ahead: ahead,
          behind: behind,
          strategy: null,
        );

    return [
      b('master', 'master', 0, 0),
      b('develop', 'develop', 24, 2),
      b('ms-auth', 'milestone/v2-auth', 9, 3),
      b('ms-billing', 'milestone/v2-billing', 6, 5),
      b('ms-search', 'milestone/search-revamp', 11, 1),
      b('t-login', 'task/login-form', 4, 0),
      b('t-oauth', 'task/oauth-google', 7, 2),
      b('t-session', 'task/session-refresh', 2, 6),
      b('t-stripe', 'task/stripe-webhook', 5, 1),
      b('t-invoice', 'task/invoice-pdf', 0, 4),
      b('t-index', 'task/index-worker', 8, 0),
      b('t-typeahead', 'task/typeahead', 3, 3),
      b('release', 'release/1.5', 1, 0),
      b('hotfix', 'hotfix/1.4.2', 2, 0),
    ];
  }

  /// Git has no hierarchy; derive type + parent + strategy from the config's
  /// rules applied to the raw branch names.
  void _deriveTopology() {
    final names = _branches.map((b) => b.name).toList();
    final nameToId = {for (final b in _branches) b.name: b.id};
    for (final branch in _branches) {
      final type = _config.typeFor(branch.name);
      branch.type = type.id;
      final upstreamName = _config.upstreamFor(branch.name, names);
      branch.parentId = upstreamName == null ? null : nameToId[upstreamName];
      branch.strategy = _config.strategyFor(branch.name);
    }
  }

  Branch? _byId(String id) {
    for (final branch in _branches) {
      if (branch.id == id) {
        return branch;
      }
    }
    return null;
  }

  @override
  Graph getGraph() => Graph(
        _branches
            .map((b) => b.copyWith())
            .toList(),
      );

  @override
  AtlasConfig getConfig() => _config;

  @override
  List<Commit> getCommits(String id) {
    final commits = _commits[id];
    if (commits == null) {
      return [];
    }
    return commits
        .map((c) => Commit(
              hash: c.hash,
              message: c.message,
              author: c.author,
              mins: c.mins,
              onParent: c.onParent,
            ))
        .toList();
  }

  @override
  void Function() subscribe(void Function(Graph graph) listener) {
    _subscribers.add(listener);
    return () => _subscribers.remove(listener);
  }

  void _emit() {
    final graph = getGraph();
    for (final listener in List.of(_subscribers)) {
      listener(graph);
    }
  }

  Commit _mkCommit(String message, String author) {
    _hashCounter += 26417;
    final hash = _hashCounter.toRadixString(16);
    return Commit(
      hash: hash.substring(max(0, hash.length - 7)),
      message: message,
      author: author,
      mins: 0,
      onParent: false,
    );
  }

  /// Authoritative effect of an integrate — the executor calls this once the
  /// op is accepted. How commits land on the parent depends on the strategy:
  /// merge/rebase move the individual commits (amt), squash collapses to one.
  void applyIntegrate(String id, String? strategy) {
    final branch = _byId(id);
    final parent =
        branch?.parentId == null ? null : _byId(branch!.parentId!);
    if (branch == null || parent == null) {
      return;
    }
    final amount = branch.ahead;
    final landed = strategy == 'squash' ? (amount > 0 ? 1 : 0) : amount;
    for (final commit in _commits[branch.id] ?? const <Commit>[]) {
      commit.onParent = false;
    }
    parent.ahead += landed;
    // Siblings fall behind by however many commits actually landed upstream.
    for (final other in _branches) {
      if (other.parentId == parent.id && other.id != branch.id) {
        other.behind += landed;
      }
    }
    branch.ahead = 0;
    _emit();
  }

  /// Authoritative effect of an update (pull-down): the branch is no longer
  /// behind; the commit list is unchanged.
  void applyUpdate(String id) {
    final branch = _byId(id);
    if (branch == null) {
      return;
    }
    branch.behind = 0;
    _emit();
  }

  /// Authoritative effect of a clean-up: the branches are gone.
  void applyCleanUp(List<String> ids) {
    _branches.removeWhere((branch) => ids.contains(branch.id));
    _emit();
  }

  /// Simulated remote activity for "live" mode. Usually a task gains a commit
  /// (ahead +1); sometimes another branch falls behind. Returns the changed id.
  @override
  String? drift() {
    String? changed;
    final tasks = _branches.where((b) => b.type == 'task').toList();
    if (_random.nextDouble() < 0.78 && tasks.isNotEmpty) {
      final picked = tasks[_random.nextInt(tasks.length)];
      picked.ahead += 1;
      final commits = _commits[picked.id];
      if (commits != null) {
        commits.insert(
          0,
          _mkCommit(
            _driftMessages[_random.nextInt(_driftMessages.length)],
            _authors[_random.nextInt(_authors.length)],
          ),
        );
      }
      changed = picked.id;
    } else {
      final candidates = _branches.where((b) => b.parentId != null).toList();
      if (candidates.isNotEmpty) {
        final picked = candidates[_random.nextInt(candidates.length)];
        picked.behind += 1;
        changed = picked.id;
      }
    }
    _emit();
    return changed;
  }
}

/// In-memory command executor. Integrations can conflict (default ~14%);
/// updates are assumed safe. The strategy recorded on the branch determines how
/// commits are brought over.
class MockGitExecutor implements GitExecutor {
  MockGitExecutor(
    this._provider, {
    this.latencyMs = const [500, 1000],
    this.conflictRate = 0.14,
    Random? random,
  }) : _random = random ?? Random();

  final MockGitProvider _provider;
  final List<int> latencyMs;
  final double conflictRate;
  final Random _random;

  Future<void> _run(String kind, String id) {
    final lo = latencyMs[0];
    final hi = latencyMs[1];
    final ms = lo + _random.nextInt(max(1, hi - lo));
    final completer = Completer<void>();
    Timer(Duration(milliseconds: ms), () {
      if (kind == 'integrate' && _random.nextDouble() < conflictRate) {
        completer.completeError(const _ConflictException('merge conflict'));
        return;
      }
      final branch = _provider.getGraph().branches.firstWhere(
            (b) => b.id == id,
            orElse: () => Branch(
              id: id,
              name: id,
              type: 'task',
              parentId: null,
              ahead: 0,
              behind: 0,
              strategy: 'merge',
            ),
          );
      if (kind == 'integrate') {
        _provider.applyIntegrate(id, branch.strategy);
      } else {
        _provider.applyUpdate(id);
      }
      completer.complete();
    });
    return completer.future;
  }

  @override
  Future<void> integrate(String id) => _run('integrate', id);

  @override
  Future<void> update(String id) => _run('update', id);

  @override
  Future<void> cleanUp(List<String> ids) =>
      Future.delayed(Duration(milliseconds: latencyMs[0]))
          .then((_) => _provider.applyCleanUp(ids));
}

class _ConflictException implements Exception {
  const _ConflictException(this.reason);
  final String reason;
  @override
  String toString() => 'Conflict: $reason';
}
