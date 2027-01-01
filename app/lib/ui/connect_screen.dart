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

import '../data/artalized/endpoint_policy.dart';
import '../data/connection_link.dart';
import '../data/connection_store.dart';
import '../theme/atlas_theme.dart';
import 'brand_wordmark.dart';
import 'code_scanner.dart';

/// Asks for what the build does not supply and hands it to [onConnect].
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.build,
    required this.values,
    required this.keepsCredential,
    required this.connecting,
    required this.onConnect,
    this.notice,
    this.scanner,
  });

  /// What the build supplies. Each value it holds is shown and not asked for.
  final ConnectionValues build;

  /// What the fields hold. A new object replaces their contents.
  final ConnectionValues values;

  /// Whether the credential is stored on the device after a connect.
  final bool keepsCredential;

  final bool connecting;
  final ValueChanged<ConnectionValues> onConnect;

  /// Why there is no connection, in plain language.
  final String? notice;

  /// Reads the code that connects this device; null without a camera.
  final CodeScanner? scanner;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _form = GlobalKey<FormState>();
  final _server = TextEditingController();
  final _project = TextEditingController();
  final _credential = TextEditingController();
  String? _scanProblem;

  /// A code replaces server and project, so a build that fixes them has none.
  CodeScanner? get _scanner =>
      widget.build.serverUrl.isEmpty && widget.build.projectId.isEmpty
          ? widget.scanner
          : null;

  @override
  void initState() {
    super.initState();
    _fill();
  }

  @override
  void didUpdateWidget(ConnectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.values, oldWidget.values)) {
      _fill();
    }
  }

  void _fill() {
    _server.text = widget.values.serverUrl;
    _project.text = widget.values.projectId;
    _credential.text = widget.values.credential;
  }

  @override
  void dispose() {
    _server.dispose();
    _project.dispose();
    _credential.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.connecting || !_form.currentState!.validate()) {
      return;
    }
    widget.onConnect(ConnectionValues(
      serverUrl: _server.text.trim(),
      projectId: _project.text.trim(),
      credential: _credential.text.trim(),
      // It belongs to the server that the code named.
      certificate: _server.text.trim() == widget.values.serverUrl
          ? widget.values.certificate
          : '',
    ));
  }

  Future<void> _scan(CodeScanner scanner) async {
    final code = await scanner(context);
    if (!mounted || code == null) {
      return;
    }
    final values = parseConnectionLink(code);
    setState(() => _scanProblem = values == null
        ? 'That is not a Branch Atlas code. Run branch-atlas phone on your '
            'computer and scan the code that it shows.'
        : null);
    if (values != null) {
      widget.onConnect(values);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final muted = AppTypeScale.body.copyWith(color: colors.textMuted);
    final notice = _scanProblem ?? widget.notice;
    final scanner = _scanner;
    final build = widget.build;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                  maxWidth: AppSpacing.launchPanelMaxWidth),
              child: Container(
                padding: const EdgeInsets.all(AppSpacing.xl),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(AppRadius.card),
                  border: Border.all(color: colors.line),
                ),
                child: Form(
                  key: _form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: BrandWordmark(size: AppSpacing.xl),
                      ),
                      const SizedBox(height: AppSpacing.xl),
                      Text('Connect to Artalized',
                          style: AppTypeScale.narration
                              .copyWith(color: colors.text)),
                      const SizedBox(height: AppSpacing.xs),
                      if (scanner != null || build.serverUrl.isNotEmpty)
                        Text(
                          scanner != null
                              ? 'On your computer, run this in the repository '
                                  'that you want to see:'
                              : 'Branch Atlas signs in with the add-on '
                                  'credential that the operator of your '
                                  'Artalized server gives you.',
                          style: muted,
                        )
                      else
                        Text(
                          'Run this in the repository that you want to see, '
                          'and the app opens connected:',
                          style: muted,
                        ),
                      if (build.serverUrl.isEmpty) ...[
                        const SizedBox(height: AppSpacing.sm),
                        SelectableText(
                          scanner != null
                              ? 'branch-atlas phone'
                              : 'branch-atlas',
                          style: AppTypeScale.identifier
                              .copyWith(color: colors.text),
                        ),
                      ],
                      if (notice != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        _Notice(notice),
                      ],
                      if (scanner != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        SizedBox(
                          height: controlHeight,
                          child: FilledButton(
                            onPressed: widget.connecting
                                ? null
                                : () => _scan(scanner),
                            child: Text(widget.connecting
                                ? 'Connecting…'
                                : 'Scan code'),
                          ),
                        ),
                      ],
                      if (build.serverUrl.isEmpty) ...[
                        const SizedBox(height: AppSpacing.xl),
                        Text('Or enter the connection by hand', style: muted),
                      ],
                      if (build.serverUrl.isEmpty)
                        _field(
                          label: 'Server address',
                          controller: _server,
                          hint: 'wss://atlas.example.com/ws',
                          keyboardType: TextInputType.url,
                          validator: (value) => endpointProblem(value!.trim()),
                        )
                      else
                        _supplied('Server', build.serverUrl),
                      if (build.projectId.isEmpty)
                        _field(
                          label: 'Project ID',
                          controller: _project,
                          validator: (value) => value!.trim().isEmpty
                              ? 'Enter the ID of the project.'
                              : null,
                        )
                      else
                        _supplied('Project', build.projectId),
                      if (build.credential.isEmpty) ...[
                        _field(
                          label: 'Add-on credential',
                          controller: _credential,
                          secret: true,
                          validator: (value) => value!.trim().isEmpty
                              ? 'Enter the credential.'
                              : null,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          widget.keepsCredential
                              ? 'The credential is stored encrypted on this '
                                  'device until you disconnect.'
                              : 'The credential is kept in memory only: enter '
                                  'it again after you reload or close the app.',
                          style: AppTypeScale.caption
                              .copyWith(color: colors.textMuted),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.xl),
                      Align(
                        alignment: Alignment.centerRight,
                        // A desktop's compact density shrinks a bare button.
                        child: SizedBox(
                          height: controlHeight,
                          child: FilledButton(
                            onPressed: widget.connecting ? null : _submit,
                            child: Text(
                                widget.connecting ? 'Connecting…' : 'Connect'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding:
            const EdgeInsets.only(top: AppSpacing.lg, bottom: AppSpacing.xs),
        child: Text(text,
            style: AppTypeScale.label
                .copyWith(color: context.tokens.colors.textMuted)),
      );

  /// A value of the build: shown, so that the user sees where the credential
  /// goes, and not editable.
  Widget _supplied(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label),
          Text(value,
              style: AppTypeScale.identifier
                  .copyWith(color: context.tokens.colors.text)),
        ],
      );

  Widget _field({
    required String label,
    required TextEditingController controller,
    required FormFieldValidator<String> validator,
    String? hint,
    TextInputType? keyboardType,
    bool secret = false,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: _label(label)),
          Semantics(
            label: label,
            child: TextFormField(
              controller: controller,
              enabled: !widget.connecting,
              obscureText: secret,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              // Null, not empty: it keeps the platform's autofill away.
              autofillHints: null,
              keyboardType: keyboardType,
              style: AppTypeScale.body
                  .copyWith(color: context.tokens.colors.text),
              decoration: InputDecoration(hintText: hint, errorMaxLines: 4),
              validator: validator,
              onFieldSubmitted: (_) => _submit(),
            ),
          ),
        ],
      );
}

/// Why there is no connection. Neutral, because in the house style a status hue
/// means the state of a run.
class _Notice extends StatelessWidget {
  const _Notice(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.raised,
          borderRadius: BorderRadius.circular(AppRadius.control),
          border: Border.all(color: colors.lineStrong),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(AppIcons.warning, size: AppIconSize.row, color: colors.text),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: SelectableText(text,
                  style: AppTypeScale.body.copyWith(color: colors.text)),
            ),
          ],
        ),
      ),
    );
  }
}
