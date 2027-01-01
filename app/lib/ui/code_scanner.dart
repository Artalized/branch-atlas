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
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../theme/atlas_theme.dart';

/// Reads one code with the camera; null when the user goes back.
typedef CodeScanner = Future<String?> Function(BuildContext context);

/// The scanner of this platform, or null where a camera is not of use.
CodeScanner? get platformCodeScanner =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? _scanWithCamera
        : null;

Future<String?> _scanWithCamera(BuildContext context) =>
    Navigator.of(context).push<String>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => const _ScannerPage(),
    ));

class _ScannerPage extends StatefulWidget {
  const _ScannerPage();

  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<_ScannerPage> {
  bool _finished = false;

  void _onDetect(BarcodeCapture capture) {
    final value = capture.barcodes
        .map((barcode) => barcode.rawValue ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => '');
    if (_finished || value.isEmpty) {
      return;
    }
    _finished = true;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Scan the code on your computer')),
        body: MobileScanner(
          onDetect: _onDetect,
          errorBuilder: (context, error) => Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Text(
                error.errorCode == MobileScannerErrorCode.permissionDenied
                    ? 'Branch Atlas needs the camera to scan the code. Allow it '
                        'in the system settings of this app.'
                    : 'The camera does not work. Go back and enter the '
                        'connection by hand.',
                textAlign: TextAlign.center,
                style: AppTypeScale.body
                    .copyWith(color: context.tokens.colors.text),
              ),
            ),
          ),
        ),
      );
}
