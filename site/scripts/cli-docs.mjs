#!/usr/bin/env node
// Regenerates src/data/cli.json from the real tess binary and the README so /cli never
// drifts from the shipped help text, environment variables and vault paths.
//   TESS_BIN=/path/to/tess node scripts/cli-docs.mjs
// Without TESS_BIN it builds the CLI from ../go into a temporary folder.
//   node scripts/cli-docs.mjs --check
// builds the CLI from ../go and exits 1 when src/data/cli.json differs from what it prints.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = join(here, "..", "..");
export const CLI_JSON_PATH = join(here, "..", "src", "data", "cli.json");
export const REGENERATE_COMMAND = "node site/scripts/cli-docs.mjs";

const SAMPLE_PASSPHRASE = "cli-docs-sample-passphrase";
const SAMPLE_URI = "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub";
const SAMPLE_ARGS = ["code", "github", "--json", "--at", "2026-03-01T09:00:13Z"];
export const SAMPLE_ID = "412a531ecbef1dc1eec6e339c5cad7d9";
const ACCOUNT_ID = /^[0-9a-f]{32}$/;
const SHOWN_LINE_LENGTH = 100;

export class CliDocsError extends Error {
  constructor(message, context) {
    super(message);
    this.name = "CliDocsError";
    this.context = context;
  }
}

export function buildTess(outDir, goDir = join(REPO_ROOT, "go")) {
  const bin = join(outDir, "tess");
  try {
    execFileSync("go", ["-C", goDir, "build", "-o", bin, "./cmd/tess"], { stdio: ["ignore", "inherit", "inherit"] });
  } catch (err) {
    throw new CliDocsError("go build of ./cmd/tess failed", { goDir, status: err.status });
  }
  return bin;
}

function sandboxEnv(work, extra = {}) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("TESSERA_")));
  const home = join(work, "home");
  const data = join(work, "data");
  mkdirSync(home, { recursive: true });
  mkdirSync(data, { recursive: true });
  return { ...env, NO_COLOR: "1", HOME: home, XDG_DATA_HOME: data, TESSERA_VAULT: join(work, "vault.json"), ...extra };
}

function makeRunner(bin, work) {
  return (args, extra) => {
    try {
      return execFileSync(bin, args, { encoding: "utf8", env: sandboxEnv(work, extra), stdio: ["ignore", "pipe", "pipe"] });
    } catch (err) {
      throw new CliDocsError(`tess ${args.join(" ")} failed`, { bin, status: err.status, stderr: err.stderr });
    }
  };
}

// Command names live between the Usage and Flags headings. A help text's Long
// description can hold example lines shaped exactly like a command row, so the
// whole text is not safe to scan.
function commandNamesIn(help) {
  const start = help.indexOf("Usage:");
  const end = help.indexOf("\nFlags:", start);
  const section = help.slice(start < 0 ? 0 : start, end < 0 ? help.length : end);
  return [...section.matchAll(/^  ([a-z]+)\s{2,}/gm)].map((m) => m[1]).filter((n) => n !== "help");
}

function readmeSection(readme, heading) {
  const start = readme.indexOf(`\n## ${heading}\n`);
  if (start < 0) throw new CliDocsError(`README.md has no "## ${heading}" section`, { heading });
  const body = readme.slice(start + heading.length + 5);
  const end = body.search(/^## /m);
  return (end < 0 ? body : body.slice(0, end)).trim();
}

function assertPlain(text, where) {
  if (/\[[^\]]*\]\(|\*\*|<[a-z]/i.test(text)) throw new CliDocsError(`README ${where} holds markup /cli cannot render`, { text });
  return text;
}

function paragraphs(text, where) {
  return text.split(/\n{2,}/).map((p) => assertPlain(p.replace(/\n/g, " ").trim(), where)).filter(Boolean);
}

function parseEnvironment(readme) {
  const section = readmeSection(readme, "Environment");
  const lines = section.split("\n");
  const rows = lines.filter((l) => /^\| `[A-Z_]+` \|/.test(l));
  const variables = rows.map((l) => {
    const m = l.match(/^\| `([A-Z_]+)` \| (.+?) \|$/);
    if (!m) throw new CliDocsError("README environment row has an unexpected shape", { line: l });
    return { name: m[1], effect: assertPlain(m[2], "environment row") };
  });
  if (variables.length === 0) throw new CliDocsError("README environment table is empty", {});
  const afterTable = lines.slice(lines.findLastIndex((l) => l.startsWith("|")) + 1).join("\n");
  return { variables, notes: paragraphs(afterTable, "environment notes") };
}

function parseVaultLocation(readme) {
  const section = readmeSection(readme, "Vault location");
  const blocks = section.split(/\n{2,}/);
  const listIndex = blocks.findIndex((b) => b.startsWith("- "));
  if (listIndex < 1) throw new CliDocsError("README vault location has no lead and platform list", {});
  const platforms = blocks[listIndex].split("\n").map((l) => {
    const m = l.match(/^- ([^:]+): (.+)$/);
    if (!m) throw new CliDocsError("README vault location bullet has an unexpected shape", { line: l });
    return { os: m[1], path: assertPlain(m[2], "vault location bullet") };
  });
  return {
    lead: paragraphs(blocks.slice(0, listIndex).join("\n\n"), "vault location lead").join(" "),
    platforms,
    notes: paragraphs(blocks.slice(listIndex + 1).join("\n\n"), "vault location notes"),
  };
}

function goSources(dir) {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) return name === "testdata" ? [] : goSources(p);
    return name.endsWith(".go") && !name.endsWith("_test.go") ? [p] : [];
  });
}

function checkEnvironment(variables, goDir) {
  const source = goSources(goDir).map((p) => readFileSync(p, "utf8")).join("\n");
  const read = new Set([...source.matchAll(/"(TESSERA_[A-Z_]+)"/g)].map((m) => m[1]));
  const documented = new Set(variables.map((v) => v.name));
  const undocumented = [...read].filter((n) => !documented.has(n));
  const unread = [...documented].filter((n) => !source.includes(`"${n}"`));
  if (undocumented.length || unread.length) {
    throw new CliDocsError("README environment table and the CLI source disagree", { undocumented, unread });
  }
}

// A new account gets a random id; the sample shows a fixed one so the file is the same on every run.
export function fixSampleId(output) {
  const { id } = JSON.parse(output);
  if (typeof id !== "string" || !ACCOUNT_ID.test(id)) throw new CliDocsError("tess --json printed an id that is not 32 hex digits", { id });
  const field = `"id": "${id}"`;
  if (output.split(field).length !== 2) throw new CliDocsError("tess --json output does not hold its id field exactly once", { output });
  return output.replace(field, `"id": "${SAMPLE_ID}"`);
}

function jsonSample(run) {
  const env = { TESSERA_PASSPHRASE: SAMPLE_PASSPHRASE };
  run(["vault", "init"], env);
  run(["add", SAMPLE_URI], env);
  const output = fixSampleId(run(SAMPLE_ARGS, env).trim());
  return { command: `tess ${SAMPLE_ARGS.join(" ")}`, output };
}

export function generateCliDocs(tessBin, repoRoot = REPO_ROOT) {
  const work = mkdtempSync(join(tmpdir(), "tess-cli-docs-"));
  try {
    const run = makeRunner(tessBin, work);
    const readme = readFileSync(join(repoRoot, "README.md"), "utf8");
    const environment = parseEnvironment(readme);
    checkEnvironment(environment.variables, join(repoRoot, "go"));
    const vaultLocation = parseVaultLocation(readme);

    const root = run(["--help"]);
    const commands = commandNamesIn(root).map((name) => {
      const help = run([name, "--help"]);
      const subcommands = commandNamesIn(help).map((sub) => ({ name: sub, help: run([name, sub, "--help"]) }));
      return { name, help, subcommands };
    });
    const data = { root, commands, environment, vaultLocation, jsonSample: jsonSample(run) };
    return JSON.stringify(data, null, 2) + "\n";
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

function shorten(line, from = 0) {
  const start = Math.max(0, Math.min(from, line.length - SHOWN_LINE_LENGTH));
  const head = start > 0 ? "…" : "";
  const tail = start + SHOWN_LINE_LENGTH < line.length ? "…" : "";
  return `${head}${line.slice(start + head.length, start + SHOWN_LINE_LENGTH - tail.length)}${tail}`;
}

function firstDifferentLine(fileText, tessText) {
  const fileLines = fileText.split("\n");
  const tessLines = tessText.split("\n");
  let i = 0;
  while (i < fileLines.length && i < tessLines.length && fileLines[i] === tessLines[i]) i++;
  const [a = "", b = ""] = [fileLines[i], tessLines[i]];
  let column = 0;
  while (column < a.length && a[column] === b[column]) column++;
  const from = column - SHOWN_LINE_LENGTH / 2;
  const show = (lines) => (i < lines.length ? `line ${i + 1}: ${shorten(lines[i], from)}` : `no line ${i + 1}`);
  return { file: show(fileLines), tess: show(tessLines) };
}

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const describe = (v) => (v === undefined ? "absent" : shorten(JSON.stringify(v)));

function elementLabels(list) {
  const names = list.map((e) => (isObject(e) && typeof e.name === "string" ? e.name : null));
  const isNamed = !names.includes(null) && new Set(names).size === names.length;
  return isNamed ? names : list.map((_, i) => String(i));
}

function diffValues(fileValue, tessValue, path, found) {
  if (Array.isArray(fileValue) && Array.isArray(tessValue)) {
    const fileLabels = elementLabels(fileValue);
    const tessLabels = elementLabels(tessValue);
    const labels = [...new Set([...fileLabels, ...tessLabels])];
    for (const label of labels) {
      const f = fileLabels.indexOf(label);
      const t = tessLabels.indexOf(label);
      diffValues(f < 0 ? undefined : fileValue[f], t < 0 ? undefined : tessValue[t], `${path}[${label}]`, found);
    }
    if (labels.every((l) => fileLabels.includes(l) && tessLabels.includes(l)) && fileLabels.join("\n") !== tessLabels.join("\n")) {
      found.push({ path, file: `order ${shorten(fileLabels.join(", "))}`, tess: `order ${shorten(tessLabels.join(", "))}` });
    }
    return;
  }
  if (isObject(fileValue) && isObject(tessValue)) {
    for (const key of [...new Set([...Object.keys(tessValue), ...Object.keys(fileValue)])]) {
      diffValues(fileValue[key], tessValue[key], path ? `${path}.${key}` : key, found);
    }
    return;
  }
  if (typeof fileValue === "string" && typeof tessValue === "string") {
    if (fileValue !== tessValue) found.push({ path, ...firstDifferentLine(fileValue, tessValue) });
    return;
  }
  if (JSON.stringify(fileValue) !== JSON.stringify(tessValue)) found.push({ path, file: describe(fileValue), tess: describe(tessValue) });
}

export function compareCliDocs(fileText, tessText) {
  if (fileText === tessText) return [];
  if (fileText === null) return [{ path: "(file)", file: "missing", tess: "generated" }];
  let fileValue;
  try {
    fileValue = JSON.parse(fileText);
  } catch (err) {
    return [{ path: "(file)", file: `not JSON: ${shorten(err.message)}`, tess: "generated" }];
  }
  const found = [];
  diffValues(fileValue, JSON.parse(tessText), "", found);
  return found.length > 0 ? found : [{ path: "(formatting)", ...firstDifferentLine(fileText, tessText) }];
}

export function formatCheckReport(differences, limit = 10) {
  const count = differences.length === 1 ? "1 difference" : `${differences.length} differences`;
  const lines = [`site/src/data/cli.json does not match tess built from go/ (${count}):`];
  for (const d of differences.slice(0, limit)) lines.push(`  ${d.path}`, `    file: ${d.file}`, `    tess: ${d.tess}`);
  if (differences.length > limit) lines.push(`  and ${differences.length - limit} more`);
  lines.push(`Regenerate it: ${REGENERATE_COMMAND}`);
  return lines.join("\n");
}

function parseArgs(args) {
  const unknown = args.filter((a) => a !== "--check");
  if (unknown.length > 0) throw new CliDocsError(`unknown argument ${unknown[0]}; the only flag is --check`, { args });
  const isCheck = args.includes("--check");
  if (isCheck && process.env.TESS_BIN) throw new CliDocsError("--check builds tess from go/; unset TESS_BIN to run it", { TESS_BIN: process.env.TESS_BIN });
  return { isCheck };
}

function main(args) {
  const { isCheck } = parseArgs(args);
  const work = mkdtempSync(join(tmpdir(), "tess-cli-docs-build-"));
  try {
    const tessBin = process.env.TESS_BIN || buildTess(work);
    const text = generateCliDocs(tessBin);
    if (isCheck) {
      const differences = compareCliDocs(existsSync(CLI_JSON_PATH) ? readFileSync(CLI_JSON_PATH, "utf8") : null, text);
      if (differences.length > 0) {
        console.error(formatCheckReport(differences));
        process.exitCode = 1;
        return;
      }
      console.log("site/src/data/cli.json matches tess built from go/");
      return;
    }
    mkdirSync(dirname(CLI_JSON_PATH), { recursive: true });
    writeFileSync(CLI_JSON_PATH, text);
    const { commands, environment } = JSON.parse(text);
    console.log(`wrote ${CLI_JSON_PATH}: ${commands.length} commands, ${environment.variables.length} variables`);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

if (import.meta.main) main(process.argv.slice(2));
