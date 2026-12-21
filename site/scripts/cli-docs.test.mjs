import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CliDocsError,
  REGENERATE_COMMAND,
  SAMPLE_ID,
  buildTess,
  compareCliDocs,
  fixSampleId,
  formatCheckReport,
  generateCliDocs,
} from "./cli-docs.mjs";

const render = (data) => JSON.stringify(data, null, 2) + "\n";
const docs = () => ({
  root: "tess root\n\nUsage:\n  tess [command]\n",
  commands: [
    { name: "code", help: "Print a code\n\nFlags:\n  --json  output JSON\n", subcommands: [] },
    { name: "vault", help: "Manage the vault\n", subcommands: [{ name: "init", help: "Create a vault\n" }] },
  ],
  environment: { variables: [{ name: "TESSERA_VAULT", effect: "vault path" }], notes: ["one note"] },
  vaultLocation: { lead: "lead", platforms: [{ os: "macOS", path: "~/x" }, { os: "Linux", path: "~/y" }], notes: [] },
  jsonSample: { command: "tess code github --json", output: "{}" },
});

describe("compareCliDocs", () => {
  test("finds nothing when the bytes match", () => {
    assert.deepEqual(compareCliDocs(render(docs()), render(docs())), []);
  });

  test("names the command and the first changed help line", () => {
    const tess = docs();
    tess.commands[0].help = "Print a code\n\nFlags:\n  --json  print JSON\n";
    assert.deepEqual(compareCliDocs(render(docs()), render(tess)), [
      { path: "commands[code].help", file: "line 4:   --json  output JSON", tess: "line 4:   --json  print JSON" },
    ]);
  });

  test("reports a subcommand only one side has", () => {
    const tess = docs();
    tess.commands[1].subcommands.push({ name: "status", help: "Show the vault\n" });
    assert.deepEqual(compareCliDocs(render(docs()), render(tess)), [
      { path: "commands[vault].subcommands[status]", file: "absent", tess: '{"name":"status","help":"Show the vault\\n"}' },
    ]);
  });

  test("reports reordered commands", () => {
    const tess = docs();
    tess.commands.reverse();
    assert.deepEqual(compareCliDocs(render(docs()), render(tess)), [{ path: "commands", file: "order code, vault", tess: "order vault, code" }]);
  });

  test("reports fields that only the committed file holds", () => {
    const file = { version: "tess version dev", generated: "2026-11-20", ...docs() };
    assert.deepEqual(compareCliDocs(render(file), render(docs())), [
      { path: "version", file: '"tess version dev"', tess: "absent" },
      { path: "generated", file: '"2026-11-20"', tess: "absent" },
    ]);
  });

  test("labels unnamed list items by position", () => {
    const tess = docs();
    tess.vaultLocation.platforms[1].path = "~/z";
    assert.deepEqual(compareCliDocs(render(docs()), render(tess)), [{ path: "vaultLocation.platforms[1].path", file: "line 1: ~/y", tess: "line 1: ~/z" }]);
  });

  test("shows a long line from just before the change", () => {
    const lead = "a".repeat(300);
    const file = docs();
    const tess = docs();
    file.environment.notes[0] = `${lead} old ending`;
    tess.environment.notes[0] = `${lead} new ending`;
    const [difference] = compareCliDocs(render(file), render(tess));
    assert.equal(difference.path, "environment.notes[0]");
    assert.match(difference.file, /^line 1: …a+ old ending$/);
    assert.match(difference.tess, /^line 1: …a+ new ending$/);
    assert.equal(difference.tess.length, "line 1: ".length + 100);
  });

  test("reports a change in formatting alone", () => {
    const [difference] = compareCliDocs(JSON.stringify(docs()), render(docs()));
    assert.equal(difference.path, "(formatting)");
    assert.match(difference.file, /^line 1: \{"root":/);
    assert.equal(difference.tess, "line 1: {");
  });

  test("reports a missing or unreadable file", () => {
    assert.deepEqual(compareCliDocs(null, render(docs())), [{ path: "(file)", file: "missing", tess: "generated" }]);
    const [unreadable] = compareCliDocs("{", render(docs()));
    assert.equal(unreadable.path, "(file)");
    assert.match(unreadable.file, /^not JSON: /);
  });
});

describe("formatCheckReport", () => {
  test("lists each difference and the command that regenerates the file", () => {
    const report = formatCheckReport([{ path: "commands[code].help", file: "line 1: a", tess: "line 1: b" }]);
    assert.equal(
      report,
      [
        "site/src/data/cli.json does not match tess built from go/ (1 difference):",
        "  commands[code].help",
        "    file: line 1: a",
        "    tess: line 1: b",
        `Regenerate it: ${REGENERATE_COMMAND}`,
      ].join("\n"),
    );
  });

  test("caps the list and counts the rest", () => {
    const many = Array.from({ length: 13 }, (_, i) => ({ path: `p${i}`, file: "a", tess: "b" }));
    const report = formatCheckReport(many, 10);
    assert.match(report, /\(13 differences\)/);
    assert.match(report, /\n {2}p9\n/);
    assert.doesNotMatch(report, /\n {2}p10\n/);
    assert.match(report, /\n {2}and 3 more\n/);
  });
});

describe("fixSampleId", () => {
  const output = (id) => `{\n  "id": "${id}",\n  "issuer": "GitHub",\n  "code": "333380"\n}`;

  test("replaces the random account id and keeps every other byte", () => {
    assert.equal(fixSampleId(output("0123456789abcdef0123456789abcdef")), output(SAMPLE_ID));
  });

  test("rejects an id that is not 32 hex digits", () => {
    assert.throws(() => fixSampleId(output("not-an-id")), CliDocsError);
    assert.throws(() => fixSampleId('{"issuer": "GitHub"}'), CliDocsError);
  });

  test("rejects output that repeats the id field", () => {
    const id = "0123456789abcdef0123456789abcdef";
    assert.throws(() => fixSampleId(`{\n  "id": "${id}",\n  "linked": {\n    "id": "${id}"\n  }\n}`), CliDocsError);
  });
});

describe("generateCliDocs with tess built from go/", () => {
  let dir;
  let first;
  let second;

  before(() => {
    dir = mkdtempSync(join(tmpdir(), "tess-cli-docs-test-"));
    const tessBin = buildTess(dir);
    first = generateCliDocs(tessBin);
    second = generateCliDocs(tessBin);
  });

  after(() => rmSync(dir, { recursive: true, force: true }));

  test("gives the same bytes on every run", () => {
    assert.deepEqual(compareCliDocs(first, second), []);
    assert.equal(first, second);
  });

  test("holds no build date or version and a fixed sample id", () => {
    const data = JSON.parse(first);
    assert.deepEqual(Object.keys(data), ["root", "commands", "environment", "vaultLocation", "jsonSample"]);
    assert.equal(JSON.parse(data.jsonSample.output).id, SAMPLE_ID);
  });

  test("help text has no em dash", () => {
    const data = JSON.parse(first);
    const texts = [
      ["tess", data.root],
      ...data.commands.flatMap((c) => [[`tess ${c.name}`, c.help], ...c.subcommands.map((s) => [`tess ${c.name} ${s.name}`, s.help])]),
    ];
    assert.deepEqual(texts.filter(([, help]) => help.includes("—")).map(([name]) => name), []);
  });
});
