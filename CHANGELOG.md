# Changelog

## 0.1.1

- `branch-atlas` says so when `python3` is missing, instead of an app that cannot show the project
- Android: Back closes the branch panel first, instead of leaving the app
- Android: after the computer disconnected the phone, the app says that it needs a new code
- The result of a finished run is readable whole, such as the command that brings a branch back
- "Cancel" is readable in the light theme

## 0.1.0

The first release, for Linux.

- `branch-atlas` sets up everything for a git repository in one step and opens the app: the Artalized
  server, the project, the branch-ops pack and a sign-in that is limited to that project
- The branches of the repository as a live graph, with a list, search and a map
- Integrate a branch into its parent, or update it from its parent, with one click. Your tests run and
  an AI agent reviews the change. By default, you are asked only when the agent is not sure
- Branches that are open in a worktree inside the repository are updated there
- "Clean up merged branches" lists the branches whose work is already in their parent, and deletes the
  ones that you leave ticked. The result shows the command that brings each one back
- A dark and a light theme, which follow your system
