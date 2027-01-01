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

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'data/artalized/protocol.dart';
import 'data/artalized/transport.dart';
import 'data/connection_store.dart';
import 'data/live_backend_config.dart';
import 'data/provider_selection.dart';
import 'main.dart';
import 'ui/code_scanner.dart';
import 'ui/connect_screen.dart';

/// The app on the live backend: the connect screen until there is a connection,
/// and again when the connection ends for good.
class LiveAtlasApp extends StatefulWidget {
  const LiveAtlasApp({
    super.key,
    this.build = ConnectionValues.fromBuild,
    this.store = const ConnectionStore(),
    this.link = openLiveLink,
    this.scanner,
  });

  /// What the build supplies; the user is asked for the rest.
  final ConnectionValues build;
  final ConnectionStore store;

  /// Opens the endpoint. A test passes the in-process fake server.
  final LiveLinkFactory link;

  /// Reads a connection code; the camera of this platform when null.
  final CodeScanner? scanner;

  @override
  State<LiveAtlasApp> createState() => _LiveAtlasAppState();
}

class _LiveAtlasAppState extends State<LiveAtlasApp>
    with WidgetsBindingObserver {
  late ConnectionValues _build = widget.build;
  ConnectionValues _values = const ConnectionValues();
  ProviderBundle? _bundle;
  String? _notice;
  bool _connecting = true;

  /// The connection was good and went away, so it is worth another try.
  bool _lost = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restore());
  }

  /// A phone drops the connection while the app is in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _lost &&
        !_connecting &&
        _bundle == null &&
        _values.isComplete) {
      unawaited(_connect(_values));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_bundle?.dispose());
    super.dispose();
  }

  /// Fill in what is known, and connect when nothing is missing.
  Future<void> _restore() async {
    var values = _build;
    try {
      final launcher =
          _build.serverUrl.isEmpty ? widget.store.loadLauncherConnection() : null;
      if (launcher != null) {
        values = launcher;
      }
      final saved = launcher ?? await widget.store.load();
      final serverUrl =
          _build.serverUrl.isEmpty ? saved.serverUrl : _build.serverUrl;
      values = ConnectionValues(
        serverUrl: serverUrl,
        projectId:
            _build.projectId.isEmpty ? saved.projectId : _build.projectId,
        credential: _build.credential.isEmpty
            ? launcher?.credential ?? ''
            : _build.credential,
        certificate: _build.serverUrl.isEmpty ? saved.certificate : '',
      );
      if (values.credential.isEmpty) {
        values =
            values.withCredential(await widget.store.loadCredential(serverUrl));
      }
    } catch (_) {
      // Unreadable storage costs the user some typing, not the app.
    }
    if (!mounted) {
      return;
    }
    if (values.isComplete) {
      await _connect(values);
    } else {
      setState(() {
        _values = values;
        _connecting = false;
      });
    }
  }

  Future<void> _connect(ConnectionValues values) async {
    setState(() {
      _values = values;
      _notice = null;
      _lost = false;
      _connecting = true;
    });
    ProviderBundle? opened;
    Object? ended;
    try {
      opened = await selectBackend(
        GitBackend.live,
        liveConfig: LiveBackendConfig.parse(
          url: values.serverUrl,
          credential: values.credential,
          projectId: values.projectId,
          certificate: values.certificate,
        ),
        liveLink: widget.link,
        onConnectionError: (error) {
          if (ended != null || !_endsConnection(error)) {
            return;
          }
          ended = error;
          // Before the bundle is shown, the code below handles it.
          if (opened != null && identical(opened, _bundle)) {
            unawaited(_leave(error));
          }
        },
      );
    } catch (error) {
      ended = error;
    }
    if (opened != null && _build.credential.isEmpty) {
      // Before the app is shown, so that a disconnect cannot overtake it.
      try {
        await widget.store.save(values);
      } catch (_) {
        // The connection works; the user only has to enter the values again.
      }
    }
    if (!mounted) {
      await opened?.dispose();
      return;
    }
    final failure = ended;
    if (failure != null) {
      await opened?.dispose();
      await _fail(failure);
      return;
    }
    setState(() {
      _bundle = opened;
      _connecting = false;
    });
  }

  bool _endsConnection(Object error) =>
      error is ArtalizedAuthException ||
      error is ArtalizedVersionException ||
      error is ReconnectAbandonedException;

  /// Close the connection and show the connect screen with the reason.
  Future<void> _leave(Object error) async {
    final bundle = _bundle;
    _bundle = null;
    await _fail(error, duringSession: true);
    await bundle?.dispose();
  }

  Future<void> _fail(Object error, {bool duringSession = false}) async {
    if (!mounted) {
      return;
    }
    final rejected = error is ArtalizedAuthException &&
        error.code != AuthErrorCode.addonAuthUnavailable;
    final values = _values;
    setState(() {
      _connecting = false;
      _lost = error is ReconnectAbandonedException;
      _notice =
          connectionFailureText(error, _values, duringSession: duringSession);
      if (rejected) {
        _dropCredential();
      }
    });
    if (rejected) {
      await _forgetCredential(only: values);
    }
  }

  Future<void> _disconnect() async {
    final bundle = _bundle;
    if (bundle == null) {
      return;
    }
    setState(() {
      _bundle = null;
      _notice = null;
      _dropCredential();
    });
    await _forgetCredential();
    await bundle.dispose();
  }

  /// A credential of the build is not used again either, so the user is asked
  /// for another one.
  void _dropCredential() {
    _build = _build.withCredential('');
    _values = _values.withCredential('');
  }

  Future<void> _forgetCredential({ConnectionValues? only}) async {
    try {
      await widget.store.forgetCredential(only: only);
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'This device could not delete the stored '
            'credential. Clear the storage of this app in the system settings.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _bundle;
    if (bundle != null) {
      return BranchAtlasApp(
        key: ObjectKey(bundle),
        bundle: bundle,
        serverUrl: _values.serverUrl,
        onDisconnect: _disconnect,
      );
    }
    return atlasMaterialApp(
      home: ConnectScreen(
        build: _build,
        values: _values,
        keepsCredential: widget.store.keepsCredential,
        connecting: _connecting,
        notice: _notice,
        onConnect: _connect,
        scanner: widget.scanner ?? platformCodeScanner,
      ),
    );
  }
}

/// What the user reads when a connection fails. It never repeats text that the
/// server sent, which could hold anything, the credential included.
String connectionFailureText(
  Object error,
  ConnectionValues values, {
  bool duringSession = false,
}) {
  final project = '“${values.projectId}”';
  switch (error) {
    case ArtalizedAuthException(code: AuthErrorCode.addonAuthUnavailable):
      return 'This server does not accept add-on credentials, because its '
          'sign-in is turned off. Ask the operator of the server to turn it on.';
    case ArtalizedAuthException():
      return duringSession
          ? 'The server no longer accepts this credential: it was revoked or '
              'replaced. Ask the operator of the server for a new one.'
          : 'The server rejected this credential: it is wrong, revoked or '
              'replaced. Check it, or ask the operator of the server for a new '
              'one.';
    case ArtalizedVersionException():
      return 'This app and the server use different versions of the Artalized '
          'API. Update the older of the two.';
    case ArtalizedRefusedException(
        code: RequestErrorCode.notAuthorized || 'capability_not_granted'
      ):
      return 'The server accepted the credential, but Branch Atlas has no '
          'access to project $project. Ask the operator of the server to grant '
          'it.';
    case ArtalizedRefusedException(code: PackErrorCode.notFound):
      return 'The server has no project $project. Check the project ID.';
    case ArtalizedRefusedException():
      return 'The server could not show project $project. Check that the '
          'Branch-Ops pack is installed in it.';
    case ReconnectAbandonedException():
      return 'The connection to ${values.serverUrl} was lost. Connect again '
          'when the server is reachable.'
          '${values.certificate.isEmpty ? '' : ' If the phone was disconnected '
              'on the computer, run `branch-atlas phone` there and scan the '
              'new code.'}';
    case Error():
      return 'The server sent an answer that this app does not understand.';
    default:
      return 'Cannot reach the server at ${values.serverUrl}. Check the '
          'address and your network, then try again.'
          '${kIsWeb ? ' In a browser, this page and the server must have the same origin.' : ''}';
  }
}
