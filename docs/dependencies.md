# Dependencies and security scanning

Everything here is free for a public repository, and nothing outside GitHub has access to it.

| What | When | Where it shows up |
|---|---|---|
| Known vulnerabilities in packages | As they are published | [Dependabot alerts](https://github.com/emmajsadams/navi/security/dependabot) |
| Mistakes in the TypeScript, Python and workflow code (CodeQL) | Every pull request, and weekly | [Code scanning](https://github.com/emmajsadams/navi/security/code-scanning) |
| Passwords and keys in commits | Every push; known kinds are refused | [Secret scanning](https://github.com/emmajsadams/navi/security/secret-scanning) |
| Package upgrades | Mondays | A pull request from Dependabot |
| GitHub Actions upgrades | Tuesdays | A pull request from Dependabot |
| Security fixes | As soon as one exists | A pull request from Dependabot |

CodeQL leaves out the Swift apps, because scanning them needs GitHub's Mac runners, which have long queues. They use no outside packages.

## What merges itself

Minor and patch package upgrades, security fixes included, merge once `quality` and `browser` pass: lint, types, unit tests, a production build and the browser tests. Merging to `main` publishes the web app, so **these upgrades go live without anyone looking**. Routine upgrades wait until a release is 7 days old, so a bad or hijacked one has time to be caught. Security fixes don't wait.

Some upgrades stay open for a person: major ones, GitHub Actions (GitHub doesn't let the workflow merge changes to workflows), and any pull request with a commit Dependabot didn't make. Major versions of TypeScript and ESLint are not offered; see the README's toolchain notes.

The `factory-native` check runs too, but a failure there does not stop a merge. These upgrades don't touch the iPhone, Watch and Mac apps, so their tests don't run.

Merging does not publish the code in `convex/` ([hosting.md](hosting.md)), so an upgrade to a package used there reaches the hosted database at the next `pnpm navi:hosted deploy`. A Navi running on a Mac gets upgrades when you pull and run `pnpm navi:install`.

## When one gets stuck

`main` only accepts branches that are up to date, and Dependabot doesn't update its own when `main` moves on. If an upgrade is behind, comment `@dependabot rebase`: Dependabot updates it, the checks run again, and it merges itself. Don't use "Update branch", because that adds a commit Dependabot didn't make and turns automatic merging off.

If checks fail, the pull request stays open. Comment `@dependabot recreate` to start over.

To stop automatic merging, turn off "Allow auto-merge" in the repository settings.
