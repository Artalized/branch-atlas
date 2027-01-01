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

import 'approval_choice.dart';
import 'artalized/discovery.dart';
import 'artalized/fake_artalized_socket.dart';
import 'artalized/pinned_client.dart'
    if (dart.library.io) 'artalized/pinned_client_native.dart';
import 'artalized/protocol.dart';
import 'artalized/transport.dart';
import 'artalized/websocket_channel_transport.dart';
import 'artalized/websocket_git_executor.dart';
import 'artalized/websocket_git_provider.dart';
import 'git_provider.dart';
import 'live_backend_config.dart';
import 'run_activity.dart';

/// Which read/write backend drives the app. The offline in-memory mock is the
/// default; [GitBackend.webSocket] reads over the Artalized public verbs against
/// an in-process fake, and [GitBackend.live] reads the same verbs over a real
/// connection to a workspace with the Branch-Ops pack installed. The seam
/// changes only how [GitProvider] / [GitExecutor] are constructed — the UI
/// consumes any of them without modification.
enum GitBackend { offline, webSocket, live }

/// A ready-to-use provider + executor pair for the UI, plus teardown. The
/// optional [runActivity] surfaces live pipeline-run progress;
/// it is present only for the WebSocket backend, whose scoped run subscription
/// carries the node-run and output frames, and null for the offline mock.
class ProviderBundle {
  const ProviderBundle({
    required this.provider,
    required this.executor,
    this.runActivity,
    this.onDispose,
  });

  final GitProvider provider;
  final GitExecutor executor;
  final RunActivityController? runActivity;
  final Future<void> Function()? onDispose;

  Future<void> dispose() async {
    await onDispose?.call();
  }
}

/// How a live endpoint is opened: its connections and its discovery.
typedef LiveLink = ({
  ArtalizedTransportFactory transportFactory,
  ArtalizedDiscovery discovery,
});
typedef LiveLinkFactory = LiveLink Function(Uri endpoint, String certificate);

/// The real link: a WebSocket and `GET /api`. With the fingerprint of a
/// [certificate], both talk to the server that has it and to no other.
LiveLink openLiveLink(Uri endpoint, String certificate) => (
      transportFactory: () => WebSocketChannelTransport.connect(endpoint,
          certificate: certificate),
      discovery: HttpArtalizedDiscovery(
        endpoint,
        clientFactory:
            certificate.isEmpty ? null : () => pinnedHttpClient(certificate),
      ),
    );

/// Build the provider/executor pair for [backend]. Both WebSocket backends are
/// fully connected (baseline snapshot cached, live subscription open) before
/// they return; [GitBackend.webSocket] runs against an in-process
/// [FakeArtalizedSocket], and [GitBackend.live] needs a [liveConfig] naming the
/// endpoint, credential and workspace it reads. [onConnectionError] hears what
/// goes wrong on either connection after it was established.
Future<ProviderBundle> selectBackend(
  GitBackend backend, {
  LiveBackendConfig? liveConfig,
  LiveLinkFactory liveLink = openLiveLink,
  void Function(Object error)? onConnectionError,
}) async {
  if (backend == GitBackend.offline) {
    final provider = MockGitProvider();
    return ProviderBundle(
      provider: provider,
      executor: MockGitExecutor(provider),
    );
  }
  // The two WebSocket backends differ only in what a connection opens onto: the
  // in-process fake, or a real server serving the installed Branch-Ops pack.
  // Everything past this point — the read binding, the write binding and the UI
  // — is identical, which is what makes the cutover configuration rather than a
  // re-binding.
  FakeArtalizedSocket? socket;
  final ArtalizedTransportFactory transportFactory;
  final ArtalizedDiscovery discovery;
  final String credential;
  final String projectId;
  if (backend == GitBackend.live) {
    if (liveConfig == null) {
      throw ArtalizedTransportException(
        'the live backend needs a LiveBackendConfig naming the endpoint, '
        'credential and project_id to address',
      );
    }
    (:transportFactory, :discovery) = 
        liveLink(liveConfig.endpoint, liveConfig.certificate);
    credential = liveConfig.credential;
    projectId = liveConfig.projectId;
  } else {
    // Auto-drive triggered runs so the app streams a real multi-node-run arc
    // into the activity view with no server (AC-004).
    socket = FakeArtalizedSocket.demo()..autoDriveRuns = true;
    transportFactory = socket.connect;
    discovery = socket.discovery;
    credential = 'addon_live_fake';
    projectId = socket.projectId;
  }
  final provider = WebSocketGitProvider(
    transportFactory: transportFactory,
    discovery: discovery,
    credential: credential,
    projectId: projectId,
    onConnectionError: onConnectionError,
  );
  await provider.start();
  // The activity view is fed by the run/write binding's progress + state + HITL
  // callbacks; it is presentational only and never drives reconciliation.
  final runActivity = RunActivityController();
  // The write path discovers the pack's pipelines, triggers them by their
  // registration id and reconciles from the scoped run subscription. It opens
  // its own connection carrying the run frames, settles on the correlated truth
  // delta (nothing orders it against the run's terminal frame), and consults the
  // read provider for that fallback's bounded re-baseline.
  final executor = WebSocketGitExecutor(
    transportFactory: transportFactory,
    discovery: discovery,
    credential: credential,
    projectId: projectId,
    approvalFor: approvalFor,
    deltaObserver: provider,
    onConnectionError: onConnectionError,
    onNodeRunState: runActivity.onNodeRunState,
    onNodeOutput: runActivity.onNodeOutput,
    onRunSnapshot: runActivity.onRunSnapshot,
    onRunState: runActivity.onState,
    onHitl: (interaction) => runActivity.onHitl(
      interaction.branchId,
      interaction.runId,
      interaction.request,
      interaction.respond,
    ),
  );
  try {
    await executor.start();
  } catch (_) {
    // The caller gets no bundle to dispose, and may try again.
    await executor.close();
    await provider.close();
    runActivity.dispose();
    rethrow;
  }
  return ProviderBundle(
    provider: provider,
    executor: executor,
    runActivity: runActivity,
    onDispose: () async {
      socket?.cancelAutoDrive();
      await executor.close();
      await provider.close();
      runActivity.dispose();
    },
  );
}
