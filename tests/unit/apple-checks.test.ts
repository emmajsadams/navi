import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { afterEach, beforeEach, expect, test, vi } from "vitest";

// Which jobs on GitHub's Mac machines a change needs. They are slow to get, so a website change must not wait for them.
const script = resolve("scripts/apple-checks.sh");
vi.setConfig({ testTimeout: 30_000 }); // each test runs git several times, which is slow on a busy computer
let repo: string;
const git = (...args: string[]) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...args], { cwd: repo, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
const write = (path: string) => { mkdirSync(dirname(join(repo, path)), { recursive: true }); writeFileSync(join(repo, path), `${path}\n`); };
const commit = () => { git("add", "-A"); git("commit", "-qm", "x"); };
const jobs = (base = "HEAD^1") => execFileSync("bash", [script, base], { cwd: repo, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim().split("\n").filter((line) => line.endsWith("=true")).map((line) => line.split("=")[0]);
const needs = (...paths: string[]) => { paths.forEach(write); commit(); return jobs(); };
beforeEach(() => { repo = mkdtempSync(join(tmpdir(), "navi-ci-")); git("init", "-q"); write("ios/Navi/Core/Moved.swift"); write("README.md"); commit(); });
afterEach(() => rmSync(repo, { recursive: true, force: true }));

test.each([
  ["the website, database and docs", ["app/page.tsx", "convex/tokens.ts", "docs/ios.md", "components/watch/clock.tsx"], []],
  ["the Mac app", ["mac/Navi/App.swift"], ["mac"]],
  ["iPhone code the Mac and Watch apps share", ["ios/Navi/Core/WatchMessages.swift"], ["ios", "watch", "mac"]],
  ["the made-up data they share", ["ios/Navi/App/DemoAPI.swift"], ["ios", "watch", "mac"]],
  ["only the iPhone tests", ["ios/NaviUITests/NaviUITests.swift"], ["ios"]],
  ["the Watch app, which the iPhone app contains", ["watch/Shared/DueView.swift"], ["ios", "watch"]],
  ["the Xcode project that builds both", ["ios/Navi.xcodeproj/project.pbxproj"], ["ios", "watch"]],
  ["settings both are built with", ["ios/Config/App.xcconfig"], ["ios", "watch"]],
  ["the CI setup", [".github/workflows/ci.yml"], ["ios", "watch", "mac"]],
  ["how they run on a Mac", ["scripts/apple-tests.sh"], ["ios", "watch", "mac"]],
  ["how this is decided", ["scripts/apple-checks.sh"], ["ios", "watch", "mac"]],
  ["a website file and an app file together", ["app/page.tsx", "mac/Navi/App.swift"], ["mac"]],
  ["a file name with unusual letters", ["mac/Navi/Café “1”.swift"], ["mac"]],
])("%s", (_, paths, expected) => { expect(needs(...paths)).toEqual(expected); });
test("a file moved out of an app still counts as a change to it", () => {
  mkdirSync(join(repo, "docs")); renameSync(join(repo, "ios/Navi/Core/Moved.swift"), join(repo, "docs/Moved.swift")); commit();
  expect(jobs()).toEqual(["ios", "watch", "mac"]);
});
test("every commit since the base counts, not only the last", () => {
  const base = git("rev-parse", "HEAD");
  needs("mac/Navi/App.swift"); needs("app/page.tsx");
  expect(jobs(base)).toEqual(["mac"]);
});
test("everything runs when the base is unknown", () => {
  for (const base of ["0".repeat(40), "", "nonsense"]) expect(jobs(base)).toEqual(["ios", "watch", "mac"]);
});
test("GitHub's Mac machines are used only when the repository asks for them", () => {
  const jobs = readFileSync(resolve(".github/workflows/ci.yml"), "utf8").split(/^ {2}(?=[\w-]+:$)/m).filter((job) => /runs-on: macos/.test(job));
  expect(jobs.map((job) => job.split(":")[0])).toEqual(["ios", "watch", "mac"]);
  for (const job of jobs) expect(job).toMatch(/^ {4}if: \$\{\{ vars\.GITHUB_MAC_TESTS == 'on' && /m);
});
