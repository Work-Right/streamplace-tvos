# Sync Decision Graph to GitHub Pages

Export the current decision graph to docs/graph-data.json and, on a public repo only, publish it.

The export stores **verbatim user prompts**, so it is gitignored and never committed automatically. Committing it to a public repo publishes every prompt in it, permanently (git history keeps it). Never publish a private repo's graph: a Pages site can be public even when the repo is private.

## Steps

1. Run `deciduous sync` to export the graph
2. Show the user how many nodes/edges were exported
3. Stop here unless the user asked to publish and the repo is public. To only look at the graph, use `/serve-ui`.
4. Read the prompts and descriptions that would become public, tell the user about anything sensitive, and get their explicit OK
5. Stage the exports past the ignore rule: `git add -f docs/graph-data.json docs/git-history.json`

Once that is merged to main, `.github/workflows/deploy-pages.yml` publishes `docs/` to the `gh-pages` branch. The pre-commit hook doesn't refresh the exports, so repeat these steps to update the site.

Once the exports are tracked, the ignore rule no longer protects them: any later `deciduous sync` rewrites them, and a broad `git add` or `git commit -a` would publish new prompts unchecked. Stage files by name, and heed the hook's warning when a commit includes an export.
