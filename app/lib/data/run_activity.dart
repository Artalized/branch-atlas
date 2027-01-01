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

import 'package:flutter/foundation.dart';

import 'artalized/protocol.dart';

/// D1 (binding): the activity view is a live tail, not the log of record. Each
/// node run retains at most this many of its most recent output chunks in a
/// fixed-capacity ring buffer; older chunks drop off the front and are counted
/// as truncated so the view never silently misrepresents what it holds.
const int kNodeOutputTailChunks = 500;

/// The live output tail of a single node run — a fixed-capacity ring buffer over
/// its append-only [NodeOutputChunk] log. Chunks are appended strictly by their
/// per-node-run monotonic [NodeOutputChunk.seq]; a chunk already merged
/// (seq <= the highest seen) is never re-appended or rewritten, so re-sent
/// chunks are idempotent and only [rebuild] — the authoritative `runs.get`
/// recovery — replaces what the tail holds. When the buffer is full the oldest
/// chunk is evicted and [truncatedCount] increments.
class NodeOutputTail {
  NodeOutputTail({this.capacity = kNodeOutputTailChunks});

  final int capacity;
  final List<NodeOutputChunk> _chunks = [];
  int _truncatedCount = 0;
  int _highestSeq = -1;

  /// The retained tail, oldest-to-newest.
  List<NodeOutputChunk> get chunks => List.unmodifiable(_chunks);

  /// How many chunks have dropped off the front (0 while under capacity).
  int get truncatedCount => _truncatedCount;

  /// Whether any chunk has been evicted — drives the explicit truncation marker.
  bool get isTruncated => _truncatedCount > 0;

  int get length => _chunks.length;

  /// Rebuild the tail from an authoritative `runs.get` snapshot. A gap left the
  /// tail missing chunks the append-only merge can no longer accept (their seq
  /// is below the highest seen), so the snapshot replaces the tail rather than
  /// merging into it — which is what makes the pull a real recovery.
  void rebuild(List<NodeOutputChunk> chunks) {
    _chunks.clear();
    _truncatedCount = 0;
    _highestSeq = -1;
    append(chunks);
  }

  /// Merge [incoming] output chunks. Returns true if the tail changed. Incoming
  /// chunks are ordered by seq defensively; only chunks newer than the highest
  /// seq seen are appended (append-only, never reordered or rewritten).
  bool append(List<NodeOutputChunk> incoming) {
    if (incoming.isEmpty) {
      return false;
    }
    final ordered = [...incoming]..sort((a, b) => a.seq.compareTo(b.seq));
    var changed = false;
    for (final chunk in ordered) {
      if (chunk.seq <= _highestSeq) {
        continue;
      }
      _chunks.add(chunk);
      _highestSeq = chunk.seq;
      if (_chunks.length > capacity) {
        _chunks.removeAt(0);
        _truncatedCount++;
      }
      changed = true;
    }
    return changed;
  }
}

/// A single node run in the live activity list. Rebuilds only its own card when
/// its status or output tail changes (it is its own [ChangeNotifier]), so
/// streamed output updates incrementally without re-rendering the whole view.
class RunNodeView extends ChangeNotifier {
  RunNodeView(NodeRunEvent event)
      : nodeRunId = event.nodeRunId,
        _status = event.status,
        _nodeId = event.nodeId,
        _shortId = event.shortId,
        _nodeName = event.nodeName;

  final String nodeRunId;
  final NodeOutputTail tail = NodeOutputTail();

  String _status;
  String? _nodeId;
  String? _shortId;
  String? _nodeName;

  String get status => _status;
  String? get nodeId => _nodeId;

  /// The node's author-facing id, which is how the pack's pipeline names it.
  String? get shortId => _shortId;
  String? get nodeName => _nodeName;

  /// What the card titles this node run with, preferring the most human of the
  /// identities the frame carried.
  String get label => _nodeName ?? _shortId ?? _nodeId ?? nodeRunId;

  /// Whether this node run is the one holding an open human turn — the
  /// authoritative per-node signal that a person is needed (Section 7.3).
  bool get isAwaitingHitl => _status == NodeRunStatus.hitlNeeded;

  /// Merge a later transition for this same node run. Notifies listeners only
  /// when something the card draws actually changed.
  void merge(NodeRunEvent event) {
    var changed = false;
    if (event.status != _status) {
      _status = event.status;
      changed = true;
    }
    if (event.nodeId != null && event.nodeId != _nodeId) {
      _nodeId = event.nodeId;
      changed = true;
    }
    if (event.shortId != null && event.shortId != _shortId) {
      _shortId = event.shortId;
      changed = true;
    }
    if (event.nodeName != null && event.nodeName != _nodeName) {
      _nodeName = event.nodeName;
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// Append streamed output for this node run.
  void appendOutput(List<NodeOutputChunk> chunks) {
    if (tail.append(chunks)) {
      notifyListeners();
    }
  }

  /// Replace this node run's output with the snapshot's authoritative chunks.
  void rebuildOutput(List<NodeOutputChunk> chunks) {
    tail.rebuild(chunks);
    notifyListeners();
  }
}

/// The live activity for one run: its flat list of node runs with their streamed
/// output, its overall run state, and any open human turn. The delivered model
/// has no phase level (Section 7.5). Correlated to its run by [runId] and to the
/// triggering branch by [branchId]. Notifies on structural changes (a new node
/// run, a status change, a human turn, the terminal result); streamed output
/// churn notifies the affected node run instead.
class RunActivity extends ChangeNotifier {
  RunActivity({
    required this.runId,
    required this.branchId,
    required this.kind,
  });

  final String runId;
  final String branchId;

  /// The pipeline kind that was triggered ([PipelineKind]).
  final String kind;

  final List<RunNodeView> nodeRuns = [];
  final Map<String, RunNodeView> _nodeRunsById = {};

  String _overallState = RunState.pending;
  HitlRequest? _hitlRequest;
  void Function(String response)? _hitlResponder;

  /// Run state from the `run_state_changed` stream (Section 7.2). Per-node
  /// statuses live on the node runs; this is the run's overall result.
  String get overallState => _overallState;

  /// The open human turn awaiting an answer, or null.
  HitlRequest? get hitlRequest => _hitlRequest;

  bool get isTerminal => RunState.isTerminal(_overallState);

  /// A human turn is keyed on the notification plus the node run's status —
  /// never on a run-level state, because the delivered vocabulary has none.
  bool get isAwaitingHitl =>
      _hitlRequest != null || nodeRuns.any((node) => node.isAwaitingHitl);

  /// A friendly kind label for the run card.
  String get kindLabel {
    if (kind == PipelineKind.integrate) {
      return 'Integrate';
    }
    if (kind == PipelineKind.update) {
      return 'Update';
    }
    if (kind == PipelineKind.cleanUp) {
      return 'Clean up';
    }
    return 'Run';
  }

  /// Merge a `node_run_state_changed` frame. Node runs are keyed by their stable
  /// `node_run_id` and held in the order the server first reported them.
  void applyNodeRun(NodeRunEvent event) {
    final existing = _nodeRunsById[event.nodeRunId];
    if (existing == null) {
      final view = RunNodeView(event);
      _nodeRunsById[event.nodeRunId] = view;
      nodeRuns.add(view);
      notifyListeners();
      return;
    }
    final beforeStatus = existing.status;
    existing.merge(event);
    if (existing.status != beforeStatus) {
      notifyListeners();
    }
  }

  /// Append a `node.output_chunk` to its node run. An unknown node run is
  /// tolerated: the chunk creates the card so output is never dropped for want
  /// of a state frame that has not arrived yet.
  void appendOutput(NodeOutputChunk chunk) {
    final existing = _nodeRunsById[chunk.nodeRunId];
    if (existing != null) {
      existing.appendOutput([chunk]);
      return;
    }
    final view = RunNodeView(NodeRunEvent(
      runId: chunk.runId,
      nodeRunId: chunk.nodeRunId,
      status: NodeRunStatus.running,
      nodeId: chunk.nodeId,
    ));
    _nodeRunsById[chunk.nodeRunId] = view;
    nodeRuns.add(view);
    view.appendOutput([chunk]);
    notifyListeners();
  }

  /// Rebuild from a `runs.get` snapshot after a gap (Section 7.5). The snapshot
  /// is the server's whole truth for the run: node runs merge through the same
  /// keys as the pushed frames, and each node run's output tail is rebuilt from
  /// the snapshot so chunks lost in the gap are restored in seq order.
  void applySnapshot(RunSnapshot snapshot) {
    applyState(snapshot.status);
    for (final nodeRun in snapshot.nodeRuns) {
      applyNodeRun(nodeRun.asEvent(snapshot.runId));
      final view = _nodeRunsById[nodeRun.nodeRunId];
      view?.rebuildOutput(nodeRun.outputChunks);
    }
  }

  /// Apply a `run_state_changed` transition.
  void applyState(String state) {
    if (state == _overallState) {
      return;
    }
    _overallState = state;
    if (RunState.isTerminal(state) && _hitlRequest != null) {
      _hitlRequest = null;
      _hitlResponder = null;
    }
    notifyListeners();
  }

  /// Surface an open human turn with the [responder] the inline UI answers it
  /// with.
  void applyHitl(HitlRequest request, void Function(String response) responder) {
    _hitlRequest = request;
    _hitlResponder = responder;
    notifyListeners();
  }

  /// Answer the open human turn. The prompt clears optimistically; the run's
  /// next state arrives over `run_state_changed`.
  void respondHitl(String response) {
    final responder = _hitlResponder;
    _hitlRequest = null;
    _hitlResponder = null;
    notifyListeners();
    responder?.call(response);
  }

  @override
  void dispose() {
    for (final nodeRun in nodeRuns) {
      nodeRun.dispose();
    }
    super.dispose();
  }
}

/// Owns the live [RunActivity] per branch, fed by the run/write binding's
/// node-run, output, state and HITL callbacks. The activity view listens to this
/// to know which runs to render; each run's [RunActivity] and its node runs are
/// the finer-grained notifiers that keep streamed-output updates incremental.
class RunActivityController extends ChangeNotifier {
  final Map<String, RunActivity> _byBranch = {};

  /// Runs already superseded on their branch. Supersession is monotonic: the
  /// run-scope subscription of a settled run stays open for the session, so a
  /// late frame for it (a trailing output chunk, a node transition, the
  /// `runs.get` snapshot pulled for it) must be dropped rather than resurrect
  /// the old run over the one currently executing on that branch.
  final Set<String> _supersededRuns = {};

  /// All runs currently being surfaced, ordered by branch id for stability.
  List<RunActivity> get activities {
    final list = _byBranch.values.toList();
    list.sort((a, b) => a.branchId.compareTo(b.branchId));
    return list;
  }

  /// The live run for [branchId], or null.
  RunActivity? forBranch(String branchId) => _byBranch[branchId];

  /// Feed a `node_run_state_changed` frame.
  void onNodeRunState(
      String branchId, String runId, String kind, NodeRunEvent event) {
    _ensure(branchId, runId, kind)?.applyNodeRun(event);
  }

  /// Feed a `node.output_chunk` frame.
  void onNodeOutput(
      String branchId, String runId, String kind, NodeOutputChunk chunk) {
    _ensure(branchId, runId, kind)?.appendOutput(chunk);
  }

  /// Feed the `runs.get` snapshot pulled after an output gap.
  void onRunSnapshot(
      String branchId, String runId, String kind, RunSnapshot snapshot) {
    _ensure(branchId, runId, kind)?.applySnapshot(snapshot);
  }

  /// Feed a `run_state_changed` transition.
  void onState(String branchId, String runId, String kind, String state) {
    _ensure(branchId, runId, kind)?.applyState(state);
  }

  /// Stop surfacing a finished run. Late frames for it are dropped.
  void dismiss(RunActivity activity) {
    if (!activity.isTerminal || _byBranch[activity.branchId] != activity) {
      return;
    }
    _byBranch.remove(activity.branchId);
    _supersededRuns.add(activity.runId);
    notifyListeners();
    activity.dispose();
  }

  /// Attach an open human turn to the run for [branchId]. [responder] answers
  /// it with the human's text.
  void onHitl(
    String branchId,
    String runId,
    HitlRequest request,
    void Function(String response) responder,
  ) {
    _ensure(branchId, runId, '')?.applyHitl(request, responder);
  }

  /// The activity a frame for [runId] belongs to, or null when the frame is for
  /// a run this branch has already moved past.
  RunActivity? _ensure(String branchId, String runId, String kind) {
    if (_supersededRuns.contains(runId)) {
      return null;
    }
    final existing = _byBranch[branchId];
    if (existing != null && existing.runId == runId) {
      return existing;
    }
    if (existing != null) {
      // A new run supersedes the prior run surfaced for this branch, and the
      // prior run can never come back.
      _supersededRuns.add(existing.runId);
      existing.dispose();
    }
    final activity = RunActivity(runId: runId, branchId: branchId, kind: kind);
    _byBranch[branchId] = activity;
    notifyListeners();
    return activity;
  }

  @override
  void dispose() {
    for (final activity in _byBranch.values) {
      activity.dispose();
    }
    _byBranch.clear();
    _supersededRuns.clear();
    super.dispose();
  }
}
