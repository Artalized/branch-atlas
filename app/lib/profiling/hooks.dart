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

import '../data/git_provider.dart';

/// No-op fallback used on non-web targets (VM/`flutter test`). The real web
/// implementation in `hooks_web.dart` is selected by the conditional import in
/// `main.dart`, and even it short-circuits unless the build sets
/// `--dart-define=PROFILE_HOOKS=true`. This keeps `dart:js_interop` out of any
/// normal or test build.
void installProfilingHooks(GitProvider provider) {}
