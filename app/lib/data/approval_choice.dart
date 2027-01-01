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
import 'package:shared_preferences/shared_preferences.dart';

import 'artalized/protocol.dart';

/// The choice for each kind of run, remembered on this device.
final Map<String, ValueNotifier<ApprovalMode>> approvalChoices = {
  for (final kind in const [PipelineKind.update, PipelineKind.integrate])
    kind: ValueNotifier(ApprovalMode.whenUnsure),
};

ApprovalMode approvalFor(String kind) =>
    approvalChoices[kind]?.value ?? ApprovalMode.whenUnsure;

String _key(String kind) => 'atlas.approval.$kind';

Future<void> loadApprovalChoices() async {
  try {
    final preferences = await SharedPreferences.getInstance();
    for (final MapEntry(key: kind, value: choice) in approvalChoices.entries) {
      choice.value =
          ApprovalMode.values.asNameMap()[preferences.getString(_key(kind))] ??
              ApprovalMode.whenUnsure;
    }
  } catch (_) {
    // Without its storage the app still opens, and asks when unsure.
  }
}

Future<void> chooseApproval(String kind, ApprovalMode mode) async {
  approvalChoices[kind]?.value = mode;
  try {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_key(kind), mode.name);
  } catch (_) {
    // The choice then lasts until the app closes.
  }
}
