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

import '../git_provider.dart';

/// Wire protocol for the Artalized public API read binding: the pinned version
/// line, verb/capability identifiers, envelope builders and parsers, and the
/// connection error taxonomy. Pinned to the published public add-on API
/// contract (the platform's `doc/public-addon-api.md`).

/// Sole compatibility constant. Its value derives from the published contract's
/// generated version line and is advertised by the pre-authentication discovery
/// document (`GET /api`, `public_api_version`) — never from prose. Only this
/// line changes when the platform publishes a new version line.
const String kArtalizedApiBaseline = '1.0.0-alpha';

/// The negotiated compatibility boundary — the major component of the published
/// version line, advertised pre-authentication as `public_api_major` in the
/// discovery document. A server advertising a different major fails closed at
/// discovery, before any credential is presented (no silent downgrade).
const int kArtalizedApiMajor = 1;

/// The wire version of the pack-capability verb family, sent on every
/// `pack.query` / `pack.subscribe` and echoed on every reply and pushed frame.
/// Naming it makes an unimplemented version a typed `unsupported_api_version`
/// refusal instead of a silent reinterpretation of the payload.
const int kPackCapabilityApiVersion = 1;

/// The pack that declares every capability the read binding addresses. A
/// capability is addressed by three fields together — `project_id`, `pack` and
/// `capability` — so the pack name is a wire field in its own right, not a
/// prefix on the capability name.
const String kBranchOpsPack = 'branch-ops';

/// The capabilities the Branch-Ops pack declares. Each is a separately named,
/// separately declared capability with a fixed kind: the three reads are
/// `query` capabilities and the live graph is a `subscribe` capability.
/// Invoking one with the wrong verb is refused with `capability_kind_mismatch`
/// rather than coerced.
class PackCapability {
  static const String graph = 'branch-graph';
  static const String commits = 'commits';
  static const String config = 'config';
  static const String graphLive = 'branch-graph-live';
}

/// The provenance the server resolves for every pipeline the Branch-Ops pack
/// ships, and the pack address (`<pack>:<path>`) those pipelines register under.
/// Together they are how the add-on finds its own pipelines: the platform
/// resolves a pipeline only by the registration id it minted at install, so a
/// namespaced name is never an address (Section 6.2).
const String kBranchOpsPipelinePack = 'branch-atlas/branch-ops';
const String kBranchOpsPipelineAddressPrefix = '$kBranchOpsPack:pipelines/';

/// The two pipelines the write binding triggers, named by the stem of the
/// config each registered from. This is a *client-side* label used to pick the
/// discovered registration and to title the activity card — never a wire
/// address.
class PipelineKind {
  static const String integrate = 'integrate';
  static const String update = 'update';
  static const String cleanUp = 'clean-up';
}

/// Stands for the branches of a clean-up where a run names the one branch it
/// works on. Git allows no branch of this name.
const String kMergedBranches = '~merged';

/// When a run asks the person before it writes. [wireName] is the value that
/// the pack's pipelines take.
enum ApprovalMode {
  whenUnsure('when_unsure'),
  always('always'),
  never('never');

  const ApprovalMode(this.wireName);

  final String wireName;
}

/// A pipeline registration as `pipelines_list` reports it. The `id` is the only
/// address `trigger_pipeline` accepts.
class PipelineRegistration {
  const PipelineRegistration({
    required this.id,
    required this.name,
    required this.pipelineConfig,
    this.pack,
    this.userInvocable = true,
  });

  final String id;
  final String name;
  final String pipelineConfig;
  final String? pack;
  final bool userInvocable;

  /// The pipeline's kind, derived from the stem of the config path it
  /// registered from. The display `name` is derived from the same stem by the
  /// server but is not an identifier the platform resolves, so the path is what
  /// the client keys on.
  String get kind {
    final normalized = pipelineConfig.replaceAll(r'\', '/');
    final stem = normalized.split('/').last;
    final dot = stem.lastIndexOf('.');
    return dot <= 0 ? stem : stem.substring(0, dot);
  }

  /// Whether this registration is one of the Branch-Ops pack's own pipelines,
  /// judged by the provenance the server resolved and the pack address.
  bool get isBranchOps =>
      pack == kBranchOpsPipelinePack &&
      pipelineConfig.startsWith(kBranchOpsPipelineAddressPrefix);

  factory PipelineRegistration.fromWire(Map<String, dynamic> wire) =>
      PipelineRegistration(
        id: wire['id'] as String,
        name: wire['name'] as String? ?? '',
        pipelineConfig: wire['pipeline_config'] as String? ?? '',
        pack: wire['pack'] as String?,
        userInvocable: wire['user_invocable'] as bool? ?? true,
      );

  Map<String, dynamic> toWire() => {
        'id': id,
        'name': name,
        'pipeline_config': pipelineConfig,
        'pack': pack,
        'user_invocable': userInvocable,
      };
}

/// Select the Branch-Ops pipelines out of a `pipelines_list` payload, keyed by
/// [PipelineRegistration.kind].
Map<String, PipelineRegistration> branchOpsPipelines(List<dynamic> wire) {
  final discovered = <String, PipelineRegistration>{};
  for (final entry in wire) {
    final registration =
        PipelineRegistration.fromWire((entry as Map).cast<String, dynamic>());
    if (!registration.isBranchOps) {
      continue;
    }
    discovered[registration.kind] = registration;
  }
  return discovered;
}

/// `pack.query` / `pack.subscribe` / `trigger_pipeline` / `runs.subscribe`
/// message discriminators.
class Verbs {
  static const String auth = 'auth';
  static const String authOk = 'auth_ok';
  static const String authError = 'auth_error';
  static const String error = 'error';
  static const String packQuery = 'pack.query';
  static const String packQueryResult = 'pack.query.result';
  static const String packSubscribe = 'pack.subscribe';
  static const String packSubscribed = 'pack.subscribed';
  static const String packUnsubscribe = 'pack.unsubscribe';
  static const String packUnsubscribed = 'pack.unsubscribed';

  /// The single pushed frame of a capability subscription. The initial snapshot
  /// and every later update are the same frame produced the same way, so the
  /// client needs one code path for the first and for all the rest.
  static const String packUpdate = 'pack.update';

  /// Pipeline discovery — the only way to learn the registration id a trigger
  /// must address (Section 6.2).
  static const String listPipelines = 'list_pipelines';
  static const String pipelinesList = 'pipelines_list';

  /// The supervised write and its acknowledgement. The reply echoes nothing the
  /// caller sent, so every later frame correlates by the returned `run_id`.
  static const String triggerPipeline = 'trigger_pipeline';
  static const String pipelineTriggered = 'pipeline_triggered';

  /// The scoped run subscription and its acknowledgement (Section 7.2).
  static const String runsSubscribe = 'runs.subscribe';
  static const String runsSubscribed = 'runs_subscribed';

  /// The distinct pushed run frames. `run_state_changed` alone settles a write;
  /// `node_run_state_changed` and `node.output_chunk` are presentational.
  static const String runStateChanged = 'run_state_changed';
  static const String nodeRunStateChanged = 'node_run_state_changed';
  static const String nodeOutputChunk = 'node.output_chunk';

  /// The run-snapshot pull that rebuilds the whole tree after a gap, and its
  /// reply (Section 7.5). Recovery is active, never a passive wait.
  static const String runsGet = 'runs.get';
  static const String run = 'run';

  /// The four-verb human-in-the-loop exchange keyed by
  /// `(run_id, node_run_id, turn_index)` (Section 7.3).
  static const String hitlPending = 'hitl.pending';
  static const String hitlGet = 'hitl.get';
  static const String hitlGetChunk = 'hitl.get_chunk';
  static const String hitlRespondMessage = 'hitl.respond.message';
  static const String hitlRespondMessageOk = 'hitl.respond.message_ok';
  static const String hitlRespondAccept = 'hitl.respond.accept';
  static const String hitlRespondAcceptOk = 'hitl.respond.accept_ok';
}

/// The scopes a `runs.subscribe` may name. The client always subscribes per
/// run, using the `run_id` the trigger returned.
class RunScope {
  static const String project = 'project';
  static const String pipeline = 'pipeline';
  static const String run = 'run';
}

/// `error` codes the pack-capability verb family refuses a request with. Every
/// one is a typed refusal carried on an `error` frame, distinguishable from a
/// transport failure (which arrives as a closed socket, never as a frame).
class PackErrorCode {
  static const String missingField = 'missing_field';
  static const String notFound = 'not_found';
  static const String capabilityNotDeclared = 'capability_not_declared';
  static const String capabilityKindMismatch = 'capability_kind_mismatch';
  static const String invalidParams = 'invalid_params';
  static const String invalidDeclaration = 'invalid_declaration';
  static const String unsupportedApiVersion = 'unsupported_api_version';

  /// Handler-side failures, classified by the engine and forwarded verbatim
  /// alongside `pack` and `capability`.
  static const String handlerFailed = 'handler_failed';
  static const String handlerTimeout = 'handler_timeout';
  static const String handlerMissing = 'handler_missing';
  static const String invalidHandlerOutput = 'invalid_handler_output';
  static const String sandboxUnavailable = 'sandbox_unavailable';
}

/// The delivered `run_state_changed` vocabulary. `pending` / `running` /
/// `paused` are non-terminal (activity only); `completed` / `failed` /
/// `cancelled` are terminal and settle the optimistic action, with `completed`
/// as the sole terminal success. There is no run-level state for a human turn:
/// a run whose interactive node is waiting keeps the status it had, and the
/// suspension is carried by the node run (Section 7.2).
class RunState {
  static const String pending = 'pending';
  static const String running = 'running';
  static const String paused = 'paused';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';

  static const Set<String> terminal = {completed, failed, cancelled};

  static bool isTerminal(String state) => terminal.contains(state);
}

/// The delivered `node_run_state_changed` vocabulary (Section 7.5). Advisory
/// for rendering only — a node status never settles the write. `hitl_needed` is
/// the authoritative "a human is needed" signal, together with `hitl.pending`.
class NodeRunStatus {
  static const String running = 'running';
  static const String hitlNeeded = 'hitl_needed';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';
  static const String skipped = 'skipped';

  static const Set<String> terminal = {completed, failed, cancelled, skipped};

  static bool isTerminal(String status) => terminal.contains(status);
}

/// The three-way write/connection error taxonomy (shared `error` `$def`). Each
/// category maps to a distinct client reaction and always rolls the optimistic
/// prediction back.
class ErrorCategory {
  static const String refused = 'refused';
  static const String transport = 'transport';
  static const String version = 'version';
}

/// `auth_error` codes the published handshake refuses a credential with. Every
/// `auth_error` is terminal for the presented credential and none is retried;
/// the code names *which* refusal it was, so a credential the server rejected
/// ([invalidAddonCredential]) is distinguishable from a server that cannot
/// classify an add-on connection at all ([addonAuthUnavailable]) — the two call
/// for different operator action even though the client's reaction is the same.
class AuthErrorCode {
  /// The credential is unknown or has been revoked.
  static const String invalidAddonCredential = 'invalid_addon_credential';

  /// The server runs with connection authentication `none`, which never
  /// classifies a connection as an add-on, so the credential is refused before
  /// it is even resolved.
  static const String addonAuthUnavailable = 'addon_auth_unavailable';
}

/// `error` envelope codes the verb layer reacts to. A `not_authorized` denial
/// is evaluated live per request against the grant store — never at connect —
/// and maps to the refused taxonomy.
class RequestErrorCode {
  static const String notAuthorized = 'not_authorized';

  /// A trigger that does not satisfy the pipeline's declared inputs. Refused
  /// before any run row exists, so the write rejects with nothing to reconcile.
  static const String invalidInput = 'invalid_input';
}

/// Authentication was rejected at connect. Version-independent and terminal for
/// the presented credential — the client does not retry with the same token.
///
/// [code] carries the served [AuthErrorCode] verbatim, so the two published
/// refusals stay distinguishable to a caller: a credential the server rejected
/// is not the same condition as a server that offers no add-on path at all. It
/// is null when the server named no code.
class ArtalizedAuthException implements Exception {
  const ArtalizedAuthException(this.message, {this.code});
  final String message;
  final String? code;
  @override
  String toString() =>
      'ArtalizedAuthException${code == null ? '' : '($code)'}: $message';
}

/// The peer speaks an incompatible major. Fail closed, terminal, never retried
/// as if it were transport.
class ArtalizedVersionException implements Exception {
  const ArtalizedVersionException(this.message);
  final String message;
  @override
  String toString() => 'ArtalizedVersionException: $message';
}

/// The connection dropped or a handshake did not complete. Recoverable by
/// reconnect + re-baseline.
class ArtalizedTransportException implements Exception {
  const ArtalizedTransportException(this.message);
  final String message;
  @override
  String toString() => 'ArtalizedTransportException: $message';
}

/// The operation reached the pipeline and was declined by governance or
/// semantics (`merge_conflict`, `capability_denied`, `low_confidence_abort`).
/// The branch state is unchanged on the server; the client surfaces a domain
/// message and rolls the optimistic prediction back. This is the write-path
/// analog of the mock's conflict rejection.
class ArtalizedRefusedException implements Exception {
  const ArtalizedRefusedException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'ArtalizedRefusedException($code): $message';
}

/// Parse the major component out of a semantic version string
/// (`1.0.0-alpha` -> 1). Returns null when the string has no leading integer.
int? majorOf(String apiVersion) {
  final match = RegExp(r'^(\d+)').firstMatch(apiVersion);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}

/// Envelope builders — the request shapes the read binding sends. Kept as pure
/// functions so both the provider and the fake's contract tests share one
/// source of truth for the wire surface.
class Envelopes {
  /// The published non-interactive add-on handshake. The credential is a pure
  /// identity carrier forwarded verbatim — no version band, no capability or
  /// scope declaration rides along (authorization lives in the grant store,
  /// evaluated live per request).
  static Map<String, dynamic> auth(String addonToken) => {
        'type': Verbs.auth,
        'addon_token': addonToken,
      };

  /// One request/response invocation of a `query` capability. There is no
  /// correlation id on the wire: a reply is addressed by the same
  /// `project_id` / `pack` / `capability` triple the request carried, which is
  /// what forces the read binding to keep one invocation of a capability in
  /// flight at a time.
  static Map<String, dynamic> packQuery(
    String projectId,
    String capability, {
    Map<String, dynamic>? params,
  }) {
    final envelope = <String, dynamic>{
      'type': Verbs.packQuery,
      'api_version': kPackCapabilityApiVersion,
      'project_id': projectId,
      'pack': kBranchOpsPack,
      'capability': capability,
    };
    if (params != null && params.isNotEmpty) {
      envelope['params'] = params;
    }
    return envelope;
  }

  /// Open a live feed on a `subscribe` capability. Such a capability is
  /// parameterless by contract — one invocation serves every subscriber — so
  /// `params` is omitted rather than sent empty.
  static Map<String, dynamic> packSubscribe(
    String projectId,
    String capability,
  ) =>
      {
        'type': Verbs.packSubscribe,
        'api_version': kPackCapabilityApiVersion,
        'project_id': projectId,
        'pack': kBranchOpsPack,
        'capability': capability,
      };

  /// Release a live feed. Addressed by the same triple as the subscription;
  /// the server accepts it even for a capability the pack no longer declares,
  /// so an upgraded pack never strands a subscriber.
  static Map<String, dynamic> packUnsubscribe(
    String projectId,
    String capability,
  ) =>
      {
        'type': Verbs.packUnsubscribe,
        'project_id': projectId,
        'pack': kBranchOpsPack,
        'capability': capability,
      };

  /// Discover the registered pipelines of the project, so the add-on can find
  /// its own by provenance and deployed path (Section 6.2).
  static Map<String, dynamic> listPipelines(String projectId) => {
        'type': Verbs.listPipelines,
        'project_id': projectId,
      };

  /// A supervised write. The pipeline is addressed by the registration id
  /// discovery resolved, and the inputs are a flat map keyed by the pipeline's
  /// own declared input name. The merge strategy is topology configuration the
  /// pack owns and is deliberately NOT part of the input (Section 6.1).
  static Map<String, dynamic> triggerPipeline(
    String pipelineId,
    Map<String, String> inputs, {
    String? bindingProfile,
  }) {
    final envelope = <String, dynamic>{
      'type': Verbs.triggerPipeline,
      'pipeline_id': pipelineId,
      'inputs': inputs,
    };
    if (bindingProfile != null) {
      envelope['binding_profile'] = bindingProfile;
    }
    return envelope;
  }

  /// Open a scoped run subscription. The client subscribes per run, using the
  /// `run_id` the trigger returned; a run-scope subscription replays the run's
  /// current state, node runs, output and outstanding human turns, so
  /// subscribing after the trigger loses nothing (Section 7.2).
  static Map<String, dynamic> runsSubscribe(String scope, String scopeId) => {
        'type': Verbs.runsSubscribe,
        'scope': scope,
        'scope_id': scopeId,
      };

  /// Pull the whole run tree — the run row plus its node runs and their
  /// accumulated output. The active recovery after a gap (Section 7.5).
  static Map<String, dynamic> runsGet(String projectId, String runId) => {
        'type': Verbs.runsGet,
        'project_id': projectId,
        'run_id': runId,
      };

  /// Read the open human-in-the-loop prompt; the answer arrives as one or more
  /// `hitl.get_chunk` frames concatenated in `index` order.
  static Map<String, dynamic> hitlGet(String runId, String nodeRunId) => {
        'type': Verbs.hitlGet,
        'run_id': runId,
        'node_run_id': nodeRunId,
      };

  /// Record the human's answer as the turn's reply. The decision options live in
  /// the prompt text the node wrote; the engine validates the response against
  /// them and re-prompts rather than passing a non-member value downstream.
  static Map<String, dynamic> hitlRespondMessage(
    String runId,
    String nodeRunId,
    int turnIndex,
    String response,
  ) =>
      {
        'type': Verbs.hitlRespondMessage,
        'run_id': runId,
        'node_run_id': nodeRunId,
        'turn_index': turnIndex,
        'response': response,
      };

  /// Close the turn so the blocked node reads the answer. Required after
  /// [hitlRespondMessage] — an accept without a prior message closes the turn
  /// with an empty answer.
  static Map<String, dynamic> hitlRespondAccept(
    String runId,
    String nodeRunId,
    int turnIndex,
  ) =>
      {
        'type': Verbs.hitlRespondAccept,
        'run_id': runId,
        'node_run_id': nodeRunId,
        'turn_index': turnIndex,
      };
}

/// A taxonomy error the client resolves a refusal to: a generic `error` frame
/// answering a request, or a terminal `failed` / `cancelled` run state (the
/// shared `error` `$def`).
class ArtalizedError {
  const ArtalizedError({
    required this.category,
    required this.code,
    required this.message,
    this.retryable,
  });

  final String category;
  final String code;
  final String message;
  final bool? retryable;

  factory ArtalizedError.fromWire(Map<String, dynamic> wire) => ArtalizedError(
        category: wire['category'] as String,
        code: wire['code'] as String,
        message: wire['message'] as String,
        retryable: wire['retryable'] as bool?,
      );

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'category': category,
      'code': code,
      'message': message,
    };
    if (retryable != null) {
      wire['retryable'] = retryable;
    }
    return wire;
  }
}

/// A decoded `run_state_changed` frame — the run's own status transition. This
/// is the only frame that settles a supervised write: `completed` resolves it,
/// `failed` / `cancelled` reject it and roll the optimistic prediction back
/// (Section 7.2).
class RunStateEvent {
  const RunStateEvent({
    required this.runId,
    required this.status,
    this.pipelineId,
    this.failureReason,
    this.failureKind,
  });

  final String runId;
  final String status;
  final String? pipelineId;
  final String? failureReason;
  final String? failureKind;

  bool get isTerminal => RunState.isTerminal(status);

  /// The taxonomy error a terminal failure rejects the write with. A failed run
  /// reached the pipeline and was declined by governance or semantics, so it is
  /// always a `refused`, named by the node that stopped it (Section 6.4).
  ArtalizedError get error => ArtalizedError(
        category: ErrorCategory.refused,
        code: failureKind ?? 'run_$status',
        message: failureReason ?? 'run reached a terminal $status state',
        retryable: false,
      );

  factory RunStateEvent.fromWire(Map<String, dynamic> wire) => RunStateEvent(
        runId: wire['run_id'] as String,
        status: wire['status'] as String,
        pipelineId: wire['pipeline_id'] as String?,
        failureReason: wire['failure_reason'] as String?,
        failureKind: wire['failure_kind'] as String?,
      );

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'type': Verbs.runStateChanged,
      'run_id': runId,
      'status': status,
    };
    if (pipelineId != null) {
      wire['pipeline_id'] = pipelineId;
    }
    if (failureReason != null) {
      wire['failure_reason'] = failureReason;
    }
    if (failureKind != null) {
      wire['failure_kind'] = failureKind;
    }
    return wire;
  }
}

/// A decoded `node_run_state_changed` frame — one node run's transition. The
/// delivered model has no phase level: a run is a flat list of these
/// (Section 7.5). Presentational only.
class NodeRunEvent {
  const NodeRunEvent({
    required this.runId,
    required this.nodeRunId,
    required this.status,
    this.nodeId,
    this.shortId,
    this.nodeName,
    this.variableScope,
  });

  final String runId;
  final String nodeRunId;
  final String status;
  final String? nodeId;

  /// The node's author-facing id, which is what the pack's pipeline names its
  /// nodes by and therefore the stable label the activity view shows.
  final String? shortId;
  final String? nodeName;

  /// Disambiguates a node id appearing on both sides of a subpipeline boundary.
  final String? variableScope;

  factory NodeRunEvent.fromWire(Map<String, dynamic> wire) => NodeRunEvent(
        runId: wire['run_id'] as String,
        nodeRunId: wire['node_run_id'] as String,
        status: wire['status'] as String,
        nodeId: wire['node_id'] as String?,
        shortId: wire['short_id'] as String?,
        nodeName: wire['node_name'] as String?,
        variableScope: wire['variable_scope'] as String?,
      );

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'type': Verbs.nodeRunStateChanged,
      'run_id': runId,
      'node_run_id': nodeRunId,
      'status': status,
    };
    if (nodeId != null) {
      wire['node_id'] = nodeId;
    }
    if (shortId != null) {
      wire['short_id'] = shortId;
    }
    if (nodeName != null) {
      wire['node_name'] = nodeName;
    }
    if (variableScope != null) {
      wire['variable_scope'] = variableScope;
    }
    return wire;
  }
}

/// A decoded `node.output_chunk` frame — append-only output for one node run,
/// ordered by a per-node-run monotonic [seq]. A delivered chunk is never
/// reordered or rewritten (Section 7.5).
class NodeOutputChunk {
  const NodeOutputChunk({
    required this.runId,
    required this.nodeRunId,
    required this.seq,
    required this.content,
    this.nodeId,
    this.stream,
    this.variableScope,
  });

  final String runId;
  final String nodeRunId;
  final int seq;
  final String content;
  final String? nodeId;
  final String? stream;
  final String? variableScope;

  factory NodeOutputChunk.fromWire(Map<String, dynamic> wire) =>
      NodeOutputChunk(
        runId: wire['run_id'] as String,
        nodeRunId: wire['node_run_id'] as String,
        seq: wire['seq'] as int,
        content: wire['content'] as String,
        nodeId: wire['node_id'] as String?,
        stream: wire['stream'] as String?,
        variableScope: wire['variable_scope'] as String?,
      );

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'type': Verbs.nodeOutputChunk,
      'run_id': runId,
      'node_run_id': nodeRunId,
      'seq': seq,
      'content': content,
    };
    if (nodeId != null) {
      wire['node_id'] = nodeId;
    }
    if (stream != null) {
      wire['stream'] = stream;
    }
    if (variableScope != null) {
      wire['variable_scope'] = variableScope;
    }
    return wire;
  }
}

/// One node run inside a [RunSnapshot]: its identity, its status, and the
/// output it has accumulated so far.
class NodeRunSnapshot {
  const NodeRunSnapshot({
    required this.nodeRunId,
    required this.status,
    this.nodeId,
    this.shortId,
    this.nodeName,
    this.outputChunks = const [],
  });

  final String nodeRunId;
  final String status;
  final String? nodeId;
  final String? shortId;
  final String? nodeName;
  final List<NodeOutputChunk> outputChunks;

  /// The node-run transition this snapshot entry is equivalent to, so the
  /// progress model merges a pulled snapshot through exactly the same path as a
  /// pushed frame.
  NodeRunEvent asEvent(String runId) => NodeRunEvent(
        runId: runId,
        nodeRunId: nodeRunId,
        status: status,
        nodeId: nodeId,
        shortId: shortId,
        nodeName: nodeName,
      );

  factory NodeRunSnapshot.fromWire(String runId, Map<String, dynamic> wire) {
    final nodeRunId = wire['node_run_id'] as String;
    return NodeRunSnapshot(
      nodeRunId: nodeRunId,
      status: wire['status'] as String,
      nodeId: wire['node_id'] as String?,
      shortId: wire['short_id'] as String?,
      nodeName: wire['node_name'] as String?,
      outputChunks: [
        for (final chunk in (wire['output_chunks'] as List? ?? const []))
          NodeOutputChunk.fromWire({
            'run_id': runId,
            'node_run_id': nodeRunId,
            ...(chunk as Map).cast<String, dynamic>(),
          }),
      ],
    );
  }

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'node_run_id': nodeRunId,
      'status': status,
    };
    if (nodeId != null) {
      wire['node_id'] = nodeId;
    }
    if (shortId != null) {
      wire['short_id'] = shortId;
    }
    if (nodeName != null) {
      wire['node_name'] = nodeName;
    }
    if (outputChunks.isNotEmpty) {
      wire['output_chunks'] = [
        for (final chunk in outputChunks)
          {
            'seq': chunk.seq,
            'content': chunk.content,
            if (chunk.stream != null) 'stream': chunk.stream,
          },
      ];
    }
    return wire;
  }
}

/// A decoded `run` reply to `runs.get` — the whole run tree in one pull: the run
/// row plus its flat list of node runs with their accumulated output. This is
/// the authoritative rebuild point after a gap; recovery is active, never a
/// passive wait for a server-pushed snapshot (Section 7.5).
class RunSnapshot {
  const RunSnapshot({
    required this.runId,
    required this.status,
    this.failureReason,
    this.failureKind,
    this.nodeRuns = const [],
  });

  final String runId;
  final String status;
  final String? failureReason;

  /// The node-named failure kind, carried so a write settled from the snapshot
  /// rejects with exactly the code the pushed `run_state_changed` would have.
  final String? failureKind;
  final List<NodeRunSnapshot> nodeRuns;

  bool get isTerminal => RunState.isTerminal(status);

  /// The taxonomy error a terminal failure settles the write with when the
  /// pushed `run_state_changed` was lost in the gap this snapshot recovers.
  /// Identical to [RunStateEvent.error] for the same run — the two are
  /// alternative settle routes, so neither may produce a different code.
  ArtalizedError get error => ArtalizedError(
        category: ErrorCategory.refused,
        code: failureKind ?? 'run_$status',
        message: failureReason ?? 'run reached a terminal $status state',
        retryable: false,
      );

  factory RunSnapshot.fromWire(Map<String, dynamic> wire) {
    final runId = wire['id'] as String? ?? wire['run_id'] as String;
    return RunSnapshot(
      runId: runId,
      status: wire['status'] as String,
      failureReason: wire['failure_reason'] as String?,
      failureKind: wire['failure_kind'] as String?,
      nodeRuns: [
        for (final entry in (wire['node_runs'] as List? ?? const []))
          NodeRunSnapshot.fromWire(
              runId, (entry as Map).cast<String, dynamic>()),
      ],
    );
  }

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'id': runId,
      'status': status,
      'node_runs': [for (final nodeRun in nodeRuns) nodeRun.toWire()],
    };
    if (failureReason != null) {
      wire['failure_reason'] = failureReason;
    }
    if (failureKind != null) {
      wire['failure_kind'] = failureKind;
    }
    return wire;
  }
}

/// A decoded `hitl.pending` frame — the notification that an interactive node
/// blocked and a human turn is open. Together with the node run's
/// `hitl_needed` status this is the authoritative "a human is needed" signal;
/// there is no run-level state for it (Section 7.3).
class HitlPending {
  const HitlPending({
    required this.runId,
    required this.nodeRunId,
    required this.turnIndex,
    this.nodeId,
    this.shortId,
    this.nodeLabel,
  });

  final String runId;
  final String nodeRunId;
  final int turnIndex;
  final String? nodeId;
  final String? shortId;
  final String? nodeLabel;

  factory HitlPending.fromWire(Map<String, dynamic> wire) => HitlPending(
        runId: wire['run_id'] as String,
        nodeRunId: wire['node_run_id'] as String,
        turnIndex: wire['turn_index'] as int,
        nodeId: wire['node_id'] as String?,
        shortId: wire['short_id'] as String?,
        nodeLabel: wire['node_label'] as String?,
      );

  Map<String, dynamic> toWire() {
    final wire = <String, dynamic>{
      'type': Verbs.hitlPending,
      'run_id': runId,
      'node_run_id': nodeRunId,
      'turn_index': turnIndex,
    };
    if (nodeId != null) {
      wire['node_id'] = nodeId;
    }
    if (shortId != null) {
      wire['short_id'] = shortId;
    }
    if (nodeLabel != null) {
      wire['node_label'] = nodeLabel;
    }
    return wire;
  }
}

/// A decoded `hitl.get_chunk` frame. The prompt is concatenated in [index]
/// order until [isFinal]; its decision options are carried in the prompt text
/// itself, so there is no options array on the wire (Section 7.3).
class HitlPromptChunk {
  const HitlPromptChunk({
    required this.runId,
    required this.nodeRunId,
    required this.index,
    required this.content,
    required this.isFinal,
    this.turnIndex = 0,
  });

  final String runId;
  final String nodeRunId;
  final int index;
  final String content;
  final bool isFinal;
  final int turnIndex;

  factory HitlPromptChunk.fromWire(Map<String, dynamic> wire) =>
      HitlPromptChunk(
        runId: wire['run_id'] as String,
        nodeRunId: wire['node_run_id'] as String,
        index: wire['index'] as int,
        content: wire['content'] as String,
        isFinal: wire['final'] as bool? ?? false,
        turnIndex: wire['turn_index'] as int? ?? 0,
      );

  Map<String, dynamic> toWire() => {
        'type': Verbs.hitlGetChunk,
        'run_id': runId,
        'node_run_id': nodeRunId,
        'index': index,
        'content': content,
        'turn_index': turnIndex,
        'final': isFinal,
      };
}

/// An open human turn as the client surfaces it: the notification's identity
/// keys plus the prompt text assembled from the `hitl.get` chunks.
class HitlRequest {
  const HitlRequest({
    required this.runId,
    required this.nodeRunId,
    required this.turnIndex,
    required this.prompt,
    this.nodeLabel,
  });

  final String runId;
  final String nodeRunId;
  final int turnIndex;

  /// The prompt text the interactive node wrote, options included.
  final String prompt;
  final String? nodeLabel;
}

/// Map a taxonomy [error] to the exception the write `Future` rejects with, so
/// the optimistic loop's `.catchError` rolls back and the reaction (domain
/// message / reconnect-and-reconcile / fail-closed) is carried by the type.
/// An unknown category is treated as a domain refusal (open-on-read).
Exception errorToException(ArtalizedError error) {
  switch (error.category) {
    case ErrorCategory.transport:
      return ArtalizedTransportException(error.message);
    case ErrorCategory.version:
      return ArtalizedVersionException(error.message);
    case ErrorCategory.refused:
    default:
      return ArtalizedRefusedException(error.code, error.message);
  }
}

/// Map a per-request `error` envelope (e.g. `not_authorized` /
/// `capability_not_granted` — a live grant-store denial) to the exception the
/// affected request rejects with. Denials are handled at the verb layer and
/// fold into the existing refused taxonomy; no connect-time scope enforcement
/// exists in the published contract.
Exception requestErrorToException(Map<String, dynamic> wire) {
  final code = wire['reason'] as String? ?? wire['code'] as String? ?? 'error';
  final message = wire['message'] as String? ?? code;
  return errorToException(ArtalizedError(
    category: _categoryOfErrorCode(wire['code'] as String? ?? code),
    code: code,
    message: message,
  ));
}

/// Map a delivered wire `code` onto the client's three-way reaction (Section
/// 6.4). Only the codes the platform emits for a lost connection or an
/// incompatible major leave the `refused` default, because only those two need a
/// reaction other than surfacing a domain message.
String _categoryOfErrorCode(String code) {
  switch (code) {
    case 'socket_closed':
    case 'timeout':
    case 'unavailable':
      return ErrorCategory.transport;
    case 'version_mismatch':
      return ErrorCategory.version;
    default:
      return ErrorCategory.refused;
  }
}

/// Decode a wire branch object into the read-model [Branch]. Unknown fields are
/// ignored (forward compatibility within major 1).
Branch branchFromWire(Map<String, dynamic> wire) => Branch(
      id: wire['id'] as String,
      name: wire['name'] as String,
      type: wire['type'] as String,
      parentId: wire['parentId'] as String?,
      ahead: wire['ahead'] as int,
      behind: wire['behind'] as int,
      strategy: wire['strategy'] as String?,
      // A pack from before this field does not send it.
      merged: wire['merged'] as bool? ?? false,
      keptBecause: wire['keptBecause'] as String?,
    );

/// Encode a read-model [Branch] into its wire object (used by the fake server).
Map<String, dynamic> branchToWire(Branch branch) => {
      'id': branch.id,
      'name': branch.name,
      'type': branch.type,
      'parentId': branch.parentId,
      'ahead': branch.ahead,
      'behind': branch.behind,
      'strategy': branch.strategy,
      'merged': branch.merged,
      'keptBecause': branch.keptBecause,
    };

/// Decode a wire commit object into the read-model [Commit].
Commit commitFromWire(Map<String, dynamic> wire) => Commit(
      hash: wire['hash'] as String,
      message: wire['message'] as String,
      author: wire['author'] as String,
      mins: wire['mins'] as int,
      onParent: wire['onParent'] as bool,
    );

/// Encode a read-model [Commit] into its wire object (used by the fake server).
Map<String, dynamic> commitToWire(Commit commit) => {
      'hash': commit.hash,
      'message': commit.message,
      'author': commit.author,
      'mins': commit.mins,
      'onParent': commit.onParent,
    };
