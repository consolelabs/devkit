# Primary path implementation notes

- The skills directory links to the tracked sources under .agents/skills. Neither skill has a generated command adapter. The example pointer, hash list and feature registry follow the source changes.
- The hash generator sees only the history after the repository squash. Keep the older known hashes when adding the current contract and pointer.
- Sorting serialized JSON before formatting it changed the order of a local hook on the second refresh. Compare the objects directly to keep refresh stable.
- The shell linter reads the whole proof classifier. Quoting the existing fallback type removes an arithmetic warning without changing its value.
