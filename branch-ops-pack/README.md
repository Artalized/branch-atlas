# Branch-Ops pack

The server-side half of Branch Atlas: a plug-and-play Artalized pack that serves the client its read
data over the generic pack-capability verb family, and performs its writes as two governed pipelines.
It runs on the Artalized engine and ships no server process of its own.

The wire contract this pack satisfies is the [public add-on API](https://github.com/Artalized/artalized/blob/master/doc/public-addon-api.md)
of Artalized. The pack owns the shape of each
capability's `result` and the behaviour of each pipeline node; the platform owns the envelope around
them.

## What comes from git-ops

The pipelines are developed in the [git-ops](https://github.com/Artalized/git-ops) pack, where
they are called `land`, `update` and `clean-up`. This pack includes one fixed version of them, so that
Atlas needs no second pack. [`git-ops.json`](git-ops.json) names the version, the commit and every
copied file: all of `nodes/`, `pipelines/`, `bindings/`, `contracts/` and `mock-workflows/`, and in
`scripts/` the files that `git-ops.json` lists. The whole
pack is under the Apache License 2.0 in `LICENSE`.

Do not edit a copied file here: `tool/run-tests.sh` fails when one differs. Change it in git-ops,
merge it there, and take the new version:

```bash
git -C ../git-ops fetch origin
tool/git_ops.py update          # --source <git-ops checkout>, --ref <commit>
```

The copy uses this pack's name and the pipeline names `integrate` and `update`. A project can
therefore also have git-ops itself installed, in any version, without a conflict. Both read their
rules from `.artalized/branch-ops.json` and take the same write lock.

## Capabilities

| Capability | Kind | Parameters | Result |
| ---------- | ---- | ---------- | ------ |
| `branch-graph` | `query` | none | `{ "branches": [...] }` |
| `commits` | `query` | `branchId` | `{ "branchId": ..., "commits": [...] }` |
| `config` | `query` | none | `{ "repoLabel", "root", "strategyLabels", "types", "fallbackType" }` |
| `branch-graph-live` | `subscribe` | none | `{ "branches": [...] }`, refreshed on every git-ref change |

`branch-graph` and `branch-graph-live` are served by the one handler. A `query` and a `subscribe`
differ in when the platform calls a handler, never in what it does, which is why the subscription's
initial snapshot and each of its updates are the identical full result with no incremental delta.

Every branch record arrives normalized: `type`, `parentId` and `strategy` are derived here, from the
declarative topology rules, because git stores none of them and a single server-side source of truth
is what keeps the client from recomputing the same rules and drifting.

`config` serves those same rules: the `types` table is the packaged topology verbatim -- per type an
`id`, a `label`, a `match` pattern, an `upstream` rule and a `strategy` -- so the client renders with
the rules the write path resolves against, and a pattern change reaches the UI without a client
rebuild. `fallbackType` names the type an unmatched branch is classified with; a configuration whose
declared fallback names no known type is refused at load time.

## Layout

```text
branch-ops-pack/
├── manifest.json        pack identity and supported engine range
├── capabilities.json    the four capability declarations
├── git-ops.json         the pinned git-ops version and its files
├── install.sh           declare this checkout as a workspace's branch-ops pack
├── run-tests.sh         the pack's own test suite
├── scripts/             handlers, the git-source adapter, the packaged topology
├── pipelines/           the integrate, update and clean-up pipeline definitions
├── nodes/               the reusable node prefabs the pipelines reference
├── contracts/           the branch-review node contract
├── bindings/            the binding profiles that resolve that contract
├── mock-workflows/      scripted reviews the mock and escalate profiles resolve to
└── tests/               adapter and handler tests, and the names the app looks for
```

Every reference to a pack file is a pack address, `branch-ops:<path in the pack>`, which the platform
resolves wherever the workspace gets the pack from. Capability handlers live directly under
`scripts/`. Each is executable, carries a shebang, reads its JSON parameters on stdin and writes its
JSON result on stdout, with the workspace root as its working directory.

## Pipelines

A pack declares its pipelines by presence: every file under `pipelines/` is registered with the
engine when the pack is installed, and each is addressed afterwards only by the registration id the
engine minted for it.

| Pipeline | Trigger input | What it does |
| -------- | ------------- | ------------ |
| `integrate` | `branch_id`, `approval` | Lands the branch in its derived parent, under the derived strategy. |
| `update` | `branch_id`, `approval` | Brings the derived parent's commits into the branch. |
| `clean-up` | `branches` | Deletes those local branches, separated by spaces, that are merged. |

`integrate` and `update` are the same ordered graph, differing only in the `direction` variable they carry: resolve the
operation and dry-run it, run the repository's test suite, collect the commits and the diff, let an
AI node review them, then gate on the reviewed confidence. The gate routes to the autonomous integration or to an interactive
node that raises a human-in-the-loop request carrying its two decision options. Nothing writes to the
repository before the gate has routed, which is what leaves the branches unchanged while a request is
outstanding -- there is no rollback because there was no write.

`approval` says when the run asks a person: `when_unsure` (the default: when the review is below the
threshold), `always` or `never`. The settings of the app send it. Whoever can start a run can also
answer its request, so this gives a caller no right it did not have.

The precheck stops everything that no approval can help: a merge conflict, uncommitted changes, and a
branch that is open in a worktree the run cannot write to. The gate repeats those checks, because the
branches may have moved since. Failing tests stop the run in every mode too.

A branch that is open in a linked worktree is written there, because git allows a branch in one
working tree only. Only the working trees that a write uses have to be clean. The runs are confined
to the workspace, so that worktree has to be inside it, such as in `.worktrees/`.

`clean-up` has no review and asks nothing, because the app asks before it starts the run. It judges
every branch again when it runs. It keeps a branch that is no longer merged, that is open in any
working tree, or that `longLived` names. It prints the command that brings each deleted branch back,
and never touches the remote.

Every git node is a prefab under `nodes/`, defined once and referenced by the pipelines, so a change
to a node is observed by all of them.

Three properties of the engine shape the wiring, and each is load-bearing:

- **A node reference is an activation edge.** The engine enqueues every consumer of a node the moment
  that node completes, with no join, so each node here references exactly one upstream. What a later
  node needs from the precheck it re-derives from the trigger's `branch_id` and the pipeline's
  `direction` -- pipeline-scoped references, which create no edge.
- **A routing channel carries no payload.** A node reached through `${nodes.gate.escalate}` receives
  the channel name, not the gate's output, which is the other reason the later nodes re-derive.
- **A contract-based agent node's declared outputs are not statically referenceable.** The
  `branch-review` contract therefore also requires the review as a JSON object closing the agent's
  final message, and the gate parses it off the node's output channel. The typed outputs are kept
  because the engine validates that the agent actually produced them.

The confidence gate is pack-owned rather than engine-owned: the engine parses a
`confidence_threshold` but evaluates nothing against it, so the routing node compares the reviewed
confidence against `confidenceThreshold` in the pack's own configuration. An unreadable confidence
escalates, unless `approval` is `never`: a gate that evaluated nothing may not decide by itself.

The push node sits only behind the human turn, so a run without one is never published. It also does
nothing unless `publishEnabled` is on and the configured remote exists. A script node runs under a
deny-by-default sandbox with no network grant, so an unattended remote write is not a behaviour this pack assumes.

### Binding profiles

The AI review node names the `branch-review` contract and no implementation; a binding resolves it,
and a missing binding fails pipeline startup rather than running the node unbound. Three profiles
ship, selected per run with `binding_profile` on the trigger:

| Profile | Resolves to | Used for |
| ------- | ----------- | -------- |
| `default` | the pack's own review node bundle, run by a real AI tool | production |
| `mock` | a scripted review above the threshold | driving the autonomous path with no LLM |
| `escalate` | a scripted review below the threshold | driving the escalated path with no LLM |

A mock profile substitutes the LLM node only. A script node is always dispatched to the real shell, so
a run on a scripted profile performs the same real git operations as a production run.

## Installing

The `branch-atlas` command installs the pack that came with it. To use this checkout instead, for
development:

```bash
branch-ops-pack/install.sh --workspace /path/to/project      # configuration in <project>/.artalized
branch-ops-pack/install.sh --config-root "$(artalized project root)"   # run in the project
artalized pack register --project <project-id> --pack branch-ops
```

`install.sh` only writes a *referenced pack* entry (`name`, `git`, `ref`, `checkout`) into the
project's `dependencies.json`, and replaces an earlier `branch-ops` entry. The platform reads the pack
in place, so nothing is copied and an edit here takes effect on the next run. `pack register` then
registers the pipelines; it refuses a checkout with uncommitted changes.

The entry points at this directory instead of the repository root, because the platform looks for
`manifest.json` in the directory it is given. The platform therefore cannot read the revision and
logs `the revision of checkout ... could not be read` at each start. The warning has no other effect.

## Configuring

`scripts/topology.json` is the packaged default: the ordered branch-type rules (name pattern,
upstream rule, merge strategy), the repository label (empty means the name of its directory), the
root trunk, the strategy labels and the per-branch commit limit. `longLived` names the branches that a
clean-up never deletes, and is `["requirements"]` when it is absent.
A workspace overrides any of those keys, shallow-merged, in `.artalized/branch-ops.json`:

```json
{
  "repoLabel": "acme / web-platform",
  "parents": {
    "task/login-form": "milestone/v2-auth"
  }
}
```

The pack always reads the workspace root, and `repositoryPath` accepts no other value: the
platform's `git.refs` watch fingerprints the workspace root's own `.git` with no path of its own, so
a redirected repository would leave the live subscription watching a history the handlers never
read -- refs moving in the configured repository would never push a frame, and unrelated activity in
the workspace root would push spurious ones. A non-default value is refused at load time rather than
silently serving a feed that never updates.

Without a configured `root`, the trunk is `main` or `master`; when both exist, the remote's default
branch decides. Failing those, it is that default branch, `trunk`, or the only branch there is.

A type's `upstream` is `null` (a root), a fixed branch name, or a `nearest-ancestor` rule that picks,
among the branches of a named type, the one the branch most recently diverged from -- which is how a
task finds its milestone when the name does not encode it. A candidate counts only when the branch
carries a commit unique to it, so a task branched straight off the rule's `fallback` is attributed to
that fallback rather than to an arbitrary candidate. An upstream naming a branch the repository does
not have falls back to the root trunk.

Ahead and behind are always counted against the derived parent -- the only base the rendered graph
draws an edge to, and the base the client's integrate and update actions gate on. A branch's
configured git upstream is deliberately ignored: in a cloned repository every branch tracks its own
remote counterpart, so upstream-relative counts would read 0/0 for a branch that has genuinely
diverged from its parent.

A squash leaves the branch's own commits out of the parent's history, so git keeps counting them. The
pack marks a squash branch as `merged`, with nothing ahead, when its merge would change no file of the
parent. That also recognises a squash made elsewhere, and it stops when the squash is reverted.

When the merge conflicts, the parent may have changed the same lines after the squash. The branch then
counts as merged when one commit of the parent since the branch point made exactly its change, and no
later one undid it. A branch that changes a binary file stays unmarked in that case, because a patch
does not show what changed. The app offers to delete merged branches with
`clean-up`, except those with a reason in `keptBecause`.

## Scale

The graph costs one `for-each-ref` for the branch list, one more per distinct parent for the
divergence counts (`%(ahead-behind:)`, git 2.41 and newer; older git falls back to one `rev-list` per
branch), one in-memory merge per squash branch that is ahead (git 2.38 and newer, eight at a time), up to five more
calls for each of those that conflicts,
and one `merge-base` per milestone candidate for each task branch. A `commits` query
resolves only the requested branch's parent, never the whole topology, because the client issues one
such query per branch and the uncorrelated-reply rule serializes them.

Handler invocations run under the platform's 60-second wall-clock budget, and each git call here has
its own 15-second timeout. The pack is expected to serve repositories in the low hundreds of local
branches within that budget; well beyond that, the per-task milestone scan is the term that grows,
and the derivation would need a cache spanning invocations.

## Testing

```bash
branch-ops-pack/run-tests.sh
```

The suite builds a real temporary git repository and drives the real adapter and handlers against
it. It needs no Artalized checkout and no server, and it is deliberately outside the client's
hermetic `flutter test` suite, which stays bound to the in-process fake transport. The pipelines are
tested in git-ops.


The real-repository end-to-end path -- a live server, this pack installed, the published verbs
driven over an authenticated add-on connection -- is the opt-in `tool/verify-real-server.sh`.
