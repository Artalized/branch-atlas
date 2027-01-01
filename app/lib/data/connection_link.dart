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

import 'artalized/endpoint_policy.dart';
import 'connection_store.dart';

final RegExp _fingerprint = RegExp(r'^[A-Za-z0-9_-]{43}$');

/// The connection in a scanned or pasted code, or null when [text] is not one
/// that this app may use. `branch-atlas phone` writes it (launcher/phone.py).
ConnectionValues? parseConnectionLink(String text) {
  final link = Uri.tryParse(text.trim());
  if (link == null || link.scheme != 'branch-atlas' || link.path != 'connect') {
    return null;
  }
  final Map<String, String> parts;
  try {
    parts = link.queryParameters;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
  final values = ConnectionValues(
    serverUrl: parts['server'] ?? '',
    projectId: parts['project'] ?? '',
    credential: parts['credential'] ?? '',
    certificate: parts['certificate'] ?? '',
  );
  final usable = values.isComplete &&
      endpointProblem(values.serverUrl) == null &&
      (values.certificate.isEmpty || _fingerprint.hasMatch(values.certificate));
  return usable ? values : null;
}
