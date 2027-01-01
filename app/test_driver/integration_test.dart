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

/// The `flutter drive` entrypoint for the web integration run. Web has no
/// on-device test runner, so the browser-side test is driven from here through
/// the WebDriver session `flutter drive` opens.
library;

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
