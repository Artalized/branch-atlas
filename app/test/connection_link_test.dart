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

import 'package:branch_atlas/data/connection_link.dart';
import 'package:flutter_test/flutter_test.dart';

final _fingerprint = 'A' * 43;

/// The same text as in launcher/tests/test_phone.py.
final _link = 'branch-atlas:connect?server=wss%3A%2F%2F192.0.2.7%3A8766'
    '&project=p-1&credential=a%2Bb%2F&certificate=$_fingerprint';

void main() {
  test('reads the code that the launcher shows', () {
    final values = parseConnectionLink('$_link\n')!;
    expect(values.serverUrl, 'wss://192.0.2.7:8766');
    expect(values.projectId, 'p-1');
    expect(values.credential, 'a+b/');
    expect(values.certificate, _fingerprint);
  });

  test('refuses any other code', () {
    for (final code in [
      '',
      'https://example.com',
      'branch-atlas:other?server=wss%3A%2F%2Fhost&project=p&credential=c',
      _link.replaceFirst('project=p-1', 'project='),
      _link.replaceFirst('credential=a%2Bb%2F', 'credential='),
      _link.replaceFirst('wss%3A', 'ws%3A'),
      _link.replaceFirst(_fingerprint, 'short'),
      _link.replaceFirst('%2B', '%FF'),
    ]) {
      expect(parseConnectionLink(code), isNull, reason: code);
    }
  });
}
