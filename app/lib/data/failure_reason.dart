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

import 'artalized/protocol.dart';

final _engineWrapping = RegExp(r"^.*? exited with code \d+: ");

/// What went wrong, in words for the person who pressed the button.
///
/// The engine puts the failing node and its exit code before the message of the
/// script, and scripts separate paragraphs with blank lines. Neither helps here.
String failureReason(Object error) {
  final message = switch (error) {
    ArtalizedRefusedException(:final message) => message,
    ArtalizedTransportException(:final message) => message,
    ArtalizedAuthException(:final message) => message,
    ArtalizedVersionException(:final message) => message,
    _ => '$error',
  };
  return message
      .replaceFirst(_engineWrapping, '')
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}
