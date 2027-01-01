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
import 'package:shared_preferences/shared_preferences.dart';

const String _key = 'atlas.theme';

/// Follows the system unless the person chose dark or light.
final ValueNotifier<ThemeMode> themeChoice = ValueNotifier(ThemeMode.system);

Future<void> loadThemeChoice() async {
  try {
    final preferences = await SharedPreferences.getInstance();
    themeChoice.value =
        ThemeMode.values.asNameMap()[preferences.getString(_key)] ??
            ThemeMode.system;
  } catch (_) {
    // Without its storage the app still opens, in the default theme.
  }
}

Future<void> chooseTheme(ThemeMode theme) async {
  themeChoice.value = theme;
  try {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_key, theme.name);
  } catch (_) {
    // The choice then lasts until the app closes.
  }
}
