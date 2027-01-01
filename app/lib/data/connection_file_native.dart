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

import 'dart:io';

/// The file in which the desktop launcher keeps the connection
/// (launcher/branch_atlas.py). Only the user can read it.
File? _connectionFile() {
  final environment = Platform.environment;
  if (!Platform.isLinux || environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  final home = environment['HOME'] ?? '';
  final configured = environment['XDG_CONFIG_HOME'] ?? '';
  final base = configured.isEmpty ? '$home/.config' : configured;
  return File('$base/branch-atlas/connection.json');
}

String? readConnectionFile() {
  final file = _connectionFile();
  return file != null && file.existsSync() ? file.readAsStringSync() : null;
}

void deleteConnectionFile() {
  final file = _connectionFile();
  if (file != null && file.existsSync()) {
    file.deleteSync();
  }
}
