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

import 'data/approval_choice.dart';
import 'data/artalized/endpoint_policy.dart';
import 'data/artalized/protocol.dart';
import 'data/connection_store.dart';
import 'data/git_provider.dart';
import 'data/provider_selection.dart';
import 'live_app.dart';
import 'startup_notice.dart';
import 'profiling/hooks.dart'
    if (dart.library.js_interop) 'profiling/hooks_web.dart';
import 'theme/atlas_theme.dart';
import 'theme/font_licences.dart';
import 'theme/theme_choice.dart';
import 'ui/atlas_screen.dart';

/// The read/write backend is chosen once at startup, from configuration only.
///
/// * default `offline` backs the UI with the in-memory mock;
/// * `--dart-define=ATLAS_BACKEND=websocket` runs the WebSocket read binding
///   against an in-process `FakeArtalizedSocket`;
/// * `--dart-define=ATLAS_BACKEND=live`, with `ATLAS_SERVER_URL`,
///   `ATLAS_CREDENTIAL` and `ATLAS_PROJECT_ID`, runs the same binding against a
///   real workspace serving the installed Branch-Ops pack. The connect screen
///   asks for each of the three that the build does not supply; a packaged
///   build (`tool/package_app.py`) never supplies the credential.
///
/// The three backends construct the same `GitProvider` / `GitExecutor` contract,
/// so pointing the app at a live pack changes no code in the UI or the bindings.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicences();
  await loadThemeChoice();
  await loadApprovalChoices();
  const backendName =
      String.fromEnvironment('ATLAS_BACKEND', defaultValue: 'offline');
  final backend = switch (backendName) {
    'websocket' => GitBackend.webSocket,
    'live' => GitBackend.live,
    _ => GitBackend.offline,
  };
  if (backend == GitBackend.live) {
    // The user cannot correct an address that the build supplies.
    final address = ConnectionValues.fromBuild.serverUrl;
    final problem = address.isEmpty ? null : endpointProblem(address);
    runApp(problem == null
        ? const LiveAtlasApp()
        : StartupNotice(
            error: ArtalizedTransportException('ATLAS_SERVER_URL: $problem')));
    return;
  }
  runApp(BranchAtlasApp(bundle: await selectBackend(backend)));
}

/// The one MaterialApp configuration, around whichever screen is shown.
Widget atlasMaterialApp({required Widget home}) => ValueListenableBuilder(
      valueListenable: themeChoice,
      builder: (context, themeMode, _) => MaterialApp(
        title: kAppDisplayName,
        debugShowCheckedModeBanner: false,
        theme: buildAtlasTheme(Brightness.light),
        darkTheme: buildAtlasTheme(Brightness.dark),
        themeMode: themeMode,
        home: home,
      ),
    );

/// Branch Atlas app root. The backend is selected by the provider-selection seam
/// and injected as a [ProviderBundle], so the UI is identical whether it runs on
/// the offline mock or the WebSocket-backed provider.
class BranchAtlasApp extends StatefulWidget {
  const BranchAtlasApp({
    super.key,
    required this.bundle,
    this.serverUrl,
    this.onDisconnect,
  });

  final ProviderBundle bundle;

  /// The server behind [bundle]; null for the offline demonstration.
  final String? serverUrl;

  /// Offered in the header when there is a connection to leave.
  final VoidCallback? onDisconnect;

  @override
  State<BranchAtlasApp> createState() => _BranchAtlasAppState();
}

class _BranchAtlasAppState extends State<BranchAtlasApp> {
  late final GitProvider _provider;
  late final GitExecutor _executor;

  @override
  void initState() {
    super.initState();
    _provider = widget.bundle.provider;
    _executor = widget.bundle.executor;
    installProfilingHooks(_provider);
  }

  @override
  Widget build(BuildContext context) {
    return atlasMaterialApp(
      home: AtlasScreen(
        provider: _provider,
        executor: _executor,
        runActivity: widget.bundle.runActivity,
        serverUrl: widget.serverUrl,
        onDisconnect: widget.onDisconnect,
      ),
    );
  }
}
