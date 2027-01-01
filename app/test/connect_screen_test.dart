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

import 'package:branch_atlas/data/artalized/discovery.dart';
import 'package:branch_atlas/data/artalized/endpoint_policy.dart';
import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/connection_store.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:branch_atlas/live_app.dart';
import 'package:branch_atlas/main.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:branch_atlas/ui/connect_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _credential = 'secret-credential-value';
const _server = 'wss://atlas.example.com/ws';
const _packaged =
    ConnectionValues(serverUrl: _server, projectId: 'proj-branch-atlas');

/// The repository's fake server behind a link that can be cut and that records
/// what the client sends.
class _Server {
  final socket = FakeArtalizedSocket.demo();
  final opened = <Uri>[];
  final certificates = <String>[];
  final sent = <Map<String, dynamic>>[];
  int connections = 0;
  bool reachable = true;

  LiveLink link(Uri endpoint, String certificate) {
    opened.add(endpoint);
    certificates.add(certificate);
    return (
      transportFactory: () {
        connections++;
        return _Recorder(this, socket.connect());
      },
      discovery: _Discovery(this),
    );
  }

  /// What the platform does: end the sessions, then refuse the credential.
  void revoke() {
    socket.authOutcome = AuthOutcome.invalidCredential;
    socket.drop();
    connections--; // The fake ends one session, and the client the other.
  }

  Iterable<Object?> get presented => sent
      .where((message) => message['type'] == Verbs.auth)
      .map((message) => message['addon_token']);
}

class _Discovery implements ArtalizedDiscovery {
  _Discovery(this.server);
  final _Server server;

  @override
  Future<ArtalizedDiscoveryDocument> fetch() async => server.reachable
      ? await server.socket.discovery.fetch()
      : throw const ArtalizedTransportException('connection refused');
}

class _Recorder implements ArtalizedTransport {
  _Recorder(this.server, this.inner);
  final _Server server;
  final ArtalizedTransport inner;

  @override
  Stream<Map<String, dynamic>> get messages => inner.messages;
  @override
  void send(Map<String, dynamic> message) {
    server.sent.add(message);
    inner.send(message);
  }

  @override
  Future<void> close() {
    server.connections--;
    return inner.close();
  }
}

class _LauncherStore extends ConnectionStore {
  const _LauncherStore();

  @override
  ConnectionValues loadLauncherConnection() => const ConnectionValues(
        serverUrl: 'ws://127.0.0.1:8765',
        projectId: 'proj-branch-atlas',
        credential: _credential,
      );
}

void main() {
  late _Server server;

  setUp(() {
    server = _Server();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  /// Two seconds of app time. Cancelling a stream subscription completes in the
  /// real event loop and not on the test's clock, hence runAsync.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> start(WidgetTester tester,
      [ConnectionValues build = _packaged]) async {
    await tester.pumpWidget(
        LiveAtlasApp(key: UniqueKey(), build: build, link: server.link));
    await settle(tester);
  }

  Finder field(String label) => find.descendant(
      of: find.byWidgetPredicate((widget) =>
          widget is Semantics && widget.properties.label == label),
      matching: find.byType(EditableText));
  final credentialField = field('Add-on credential');
  String contents(WidgetTester tester, Finder field) =>
      tester.widget<EditableText>(field).controller.text;

  Future<void> connect(WidgetTester tester,
      [String credential = _credential]) async {
    await tester.enterText(credentialField, credential);
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await settle(tester);
  }

  /// Every text on the screen, except what the obscured field holds.
  String shownText(WidgetTester tester) => [
        for (final text in tester.widgetList<RichText>(find.byType(RichText)))
          text.text.toPlainText(),
        for (final text
            in tester.widgetList<EditableText>(find.byType(EditableText)))
          if (!text.obscureText) text.controller.text,
      ].join('\n');

  /// Unmounts the app, so that no timer or connection outlives the test.
  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  Future<Map<String, Object>> storedPreferences() async {
    final preferences = await SharedPreferences.getInstance();
    return {
      for (final key in preferences.getKeys()) key: preferences.get(key)!,
    };
  }

  final android = TargetPlatformVariant.only(TargetPlatform.android);
  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  testWidgets('asks only for the credential, connects and shows the graph',
      (tester) async {
    await start(tester);
    expect(find.byType(TextFormField), findsOneWidget);
    expect(find.text(_server), findsOneWidget);
    expect(find.text('proj-branch-atlas'), findsOneWidget);
    expect(server.opened, isEmpty);

    await connect(tester, ' $_credential\n');
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(find.textContaining('login-form'), findsWidgets);
    expect(server.opened, [Uri.parse(_server)]);
    expect(server.presented, everyElement(_credential));
    await stop(tester);
    expect(server.connections, 0);
  }, variant: desktop);

  testWidgets('asks for the address and the project a build does not supply',
      (tester) async {
    await start(tester, const ConnectionValues());
    await tester.enterText(field('Server address'), 'ws://atlas.example.com/ws');
    await tester.enterText(field('Project ID'), 'proj-branch-atlas');
    await connect(tester);
    expect(find.textContaining('must start with wss://'), findsOneWidget);
    expect(server.opened, isEmpty);

    await tester.enterText(field('Server address'), _server);
    await connect(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);

    // The next start remembers both, and on this platform not the credential.
    await start(tester, const ConnectionValues());
    expect(contents(tester, field('Server address')), _server);
    expect(contents(tester, field('Project ID')), 'proj-branch-atlas');
    expect(contents(tester, credentialField), '');
    await stop(tester);
  }, variant: desktop);

  testWidgets('uses a complete set of build values without asking',
      (tester) async {
    await start(tester, _packaged.withCredential(_credential));
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(await storedPreferences(), isEmpty);
    await stop(tester);
  }, variant: desktop);

  testWidgets('says that a credential is rejected and takes another one',
      (tester) async {
    server.socket.authOutcome = AuthOutcome.invalidCredential;
    await start(tester);
    await connect(tester);
    expect(find.textContaining('rejected this credential'), findsOneWidget);
    expect(contents(tester, credentialField), '');
    expect(server.presented, hasLength(1));

    server.socket.authOutcome = AuthOutcome.accept;
    await connect(tester, 'another-credential');
    expect(find.byType(AtlasScreen), findsOneWidget);
    await stop(tester);
  }, variant: desktop);

  testWidgets('asks for another credential when that of the build is rejected',
      (tester) async {
    server.socket.authOutcome = AuthOutcome.invalidCredential;
    await start(tester, _packaged.withCredential(_credential));
    expect(find.textContaining('rejected this credential'), findsOneWidget);
    expect(credentialField, findsOneWidget);
  }, variant: desktop);

  testWidgets('says that the project is not granted or not there',
      (tester) async {
    server.socket.denyPackQueries = true;
    await start(tester);
    await connect(tester);
    expect(find.textContaining('has no access to project'), findsOneWidget);

    await start(tester,
        const ConnectionValues(serverUrl: _server, projectId: 'other'));
    server.socket.denyPackQueries = false;
    await connect(tester);
    expect(find.textContaining('has no project “other”'), findsOneWidget);
    expect(server.connections, 0);
  }, variant: desktop);

  testWidgets('says that the server is unreachable and tries again',
      (tester) async {
    server.reachable = false;
    await start(tester);
    await connect(tester);
    expect(find.textContaining('Cannot reach the server at $_server'),
        findsOneWidget);
    expect(server.presented, isEmpty);

    server.reachable = true;
    // The entered credential is still there.
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    await stop(tester);
  }, variant: desktop);

  testWidgets('gives up on a server that never answers', (tester) async {
    await tester.pumpWidget(LiveAtlasApp(
      build: _packaged.withCredential(_credential),
      link: (_, _) => (
        transportFactory: _SilentTransport.new,
        discovery: server.socket.discovery,
      ),
    ));
    await tester.pump(kConnectTimeout + const Duration(seconds: 1));
    await settle(tester);
    expect(find.textContaining('Cannot reach the server'), findsOneWidget);
  }, variant: desktop);

  testWidgets('returns to the screen when the credential is revoked',
      (tester) async {
    await start(tester);
    await connect(tester);
    expect((await const FlutterSecureStorage().readAll()).values.single,
        contains(_credential));

    server.revoke();
    await settle(tester);
    expect(find.byType(AtlasScreen), findsNothing);
    expect(find.textContaining('no longer accepts this credential'),
        findsOneWidget);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    expect(server.connections, 0);

    // It is not presented again, not even on the next start.
    final presented = server.presented.length;
    await start(tester);
    expect(server.presented, hasLength(presented));
  }, variant: android);

  testWidgets('returns to the screen when the connection stays away',
      (tester) async {
    await start(tester);
    await connect(tester);
    server.reachable = false;
    server.socket.drop();
    await settle(tester);
    expect(find.textContaining('was lost'), findsOneWidget);

    server.reachable = true;
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    await stop(tester);
  }, variant: desktop);

  testWidgets('connects again by itself when the app comes back',
      (tester) async {
    await start(tester);
    await connect(tester);
    server.reachable = false;
    server.socket.drop();
    await settle(tester);
    expect(find.textContaining('was lost'), findsOneWidget);

    server.reachable = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    await stop(tester);
  }, variant: android);

  testWidgets('a scanned code connects at once and is remembered',
      (tester) async {
    final certificate = 'A' * 43;
    final codes = [
      'https://example.com',
      'branch-atlas:connect?server=wss%3A%2F%2F192.0.2.7%3A8766'
          '&project=proj-branch-atlas&credential=$_credential'
          '&certificate=$certificate',
    ];
    Future<void> open() async {
      await tester.pumpWidget(LiveAtlasApp(
        key: UniqueKey(),
        build: const ConnectionValues(),
        link: server.link,
        scanner: (_) async => codes.removeAt(0),
      ));
      await settle(tester);
    }

    await open();
    await tester.tap(find.text('Scan code'));
    await settle(tester);
    expect(find.textContaining('not a Branch Atlas code'), findsOneWidget);

    await tester.tap(find.text('Scan code'));
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(server.opened.last, Uri.parse('wss://192.0.2.7:8766'));
    expect(server.certificates.last, certificate);

    await open();
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(server.certificates.last, certificate);

    server.reachable = false;
    server.socket.drop();
    await settle(tester);
    expect(find.textContaining('scan the new code'), findsOneWidget);
    await stop(tester);
  }, variant: android);

  testWidgets('a desktop opens with the connection of the launcher',
      (tester) async {
    await tester.pumpWidget(LiveAtlasApp(
      build: const ConnectionValues(),
      store: const _LauncherStore(),
      link: server.link,
    ));
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(server.presented, contains(_credential));
    await stop(tester);
  }, variant: desktop);

  testWidgets('disconnects after a confirmation and forgets the credential',
      (tester) async {
    await start(tester);
    await connect(tester);
    await tester.tap(find.byTooltip('Disconnect'));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);

    await tester.tap(find.byTooltip('Disconnect'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await settle(tester);
    expect(find.byType(ConnectScreen), findsOneWidget);
    expect(contents(tester, credentialField), '');
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    expect(server.connections, 0);
  }, variant: android);

  testWidgets('Android stores the credential for its own server only',
      (tester) async {
    await start(tester);
    await connect(tester);
    await start(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);

    final presented = server.presented.length;
    await start(
        tester,
        const ConnectionValues(
            serverUrl: 'wss://other.example.com/ws',
            projectId: 'proj-branch-atlas'));
    expect(find.byType(ConnectScreen), findsOneWidget);
    expect(server.presented, hasLength(presented));
    await stop(tester);
  }, variant: android);

  for (final variant in [android, desktop]) {
    testWidgets('the credential is in no log, text or preference',
        (tester) async {
      final log = StringBuffer();
      final originalPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => log.writeln(message);
      await runZoned(() async {
        await start(tester);
        await tester.enterText(credentialField, _credential);
        expect(
            tester.widget<EditableText>(credentialField).obscureText, isTrue);
        // A failure, a server that repeats the credential, and a success.
        server.reachable = false;
        await connect(tester);
        expect(shownText(tester), contains('Cannot reach'));
        expect(shownText(tester), isNot(contains(_credential)));
        for (final error in const [
          ArtalizedAuthException('bad $_credential', code: _credential),
          ArtalizedRefusedException(_credential, 'bad $_credential'),
          ArtalizedVersionException(_credential),
          ArtalizedTransportException(_credential),
        ]) {
          expect(
              connectionFailureText(
                  error, _packaged.withCredential(_credential)),
              isNot(contains(_credential)));
        }
        server.reachable = true;
        await connect(tester);
        expect(find.byType(AtlasScreen), findsOneWidget);
        expect(shownText(tester), isNot(contains(_credential)));
        server.revoke();
        await settle(tester);
        expect(shownText(tester), contains('no longer accepts'));
        expect(shownText(tester), isNot(contains(_credential)));
      }, zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => log.writeln(line),
      ));
      debugPrint = originalPrint;

      expect(log.toString(), isNot(contains(_credential)));
      expect(await storedPreferences(), {
        'connection.server': _server,
        'connection.project': 'proj-branch-atlas',
      });
      expect(server.opened.join(), isNot(contains(_credential)));
      expect(
          server.sent
              .where((message) => message['type'] != Verbs.auth)
              .join(),
          isNot(contains(_credential)));
    }, variant: variant);
  }

  testWidgets('a desktop never writes to secure storage', (tester) async {
    await start(tester);
    await connect(tester);
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    await stop(tester);
  }, variant: desktop);

  testWidgets('the offline demo has nothing to disconnect', (tester) async {
    await tester.pumpWidget(
        BranchAtlasApp(bundle: await selectBackend(GitBackend.offline)));
    expect(find.byType(AtlasScreen), findsOneWidget);
    expect(find.byTooltip('Disconnect'), findsNothing);
    await stop(tester);
  });

  test('an unusable address is refused without repeating it', () {
    for (final address in [
      '',
      'atlas.example.com',
      'http://atlas.example.com',
      'ws://atlas.example.com/ws',
      'wss://user:$_credential@atlas.example.com/ws',
      'wss://atlas.example.com/ws?token=$_credential',
      'wss://atlas.example.com/ws#$_credential',
    ]) {
      expect(endpointProblem(address), isNotNull, reason: address);
      expect(endpointProblem(address), isNot(contains(_credential)));
    }
    expect(endpointProblem(_server), isNull);
    expect(endpointProblem('ws://127.0.0.1:8765'), isNull);
  });
}

/// A connection that opens and never says anything.
class _SilentTransport implements ArtalizedTransport {
  final _messages = StreamController<Map<String, dynamic>>();
  @override
  Stream<Map<String, dynamic>> get messages => _messages.stream;
  @override
  void send(Map<String, dynamic> message) {}
  @override
  Future<void> close() => _messages.close();
}
