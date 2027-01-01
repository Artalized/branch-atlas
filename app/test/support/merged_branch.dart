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

import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/topology_config.dart';
import 'package:branch_atlas/ui/inspector_panel.dart';
import 'package:flutter/widgets.dart';

Branch mergedBranch({
  String name = 'chore/pin-tools',
  bool merged = true,
  String? keptBecause,
}) =>
    Branch(
      id: name,
      name: name,
      type: 'task',
      parentId: 'master',
      ahead: 0,
      behind: 12,
      strategy: 'squash',
      merged: merged,
      keptBecause: keptBecause,
    );

Widget mergedInspector({String name = 'chore/pin-tools', bool merged = true}) =>
    InspectorPanel(
      branch: mergedBranch(name: name, merged: merged),
      parent: Branch(
        id: 'master',
        name: 'master',
        type: 'master',
        parentId: null,
        ahead: 0,
        behind: 0,
        strategy: null,
      ),
      config: AtlasConfig.demo(),
      commits: [
        Commit(
            hash: '3b09d86',
            message: 'Pin the tools',
            author: 'Sam T.',
            mins: 300,
            onParent: true),
      ],
      busy: false,
      onIntegrate: () {},
      onUpdate: () {},
      onClose: () {},
    );
