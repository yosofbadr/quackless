import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { test } from "node:test";
import { NotInstalledError, NotRunningError, send, sendOrOpen, type Status } from "../src/agent.ts";
import { summarize } from "../src/presentation.ts";

const base: Status = {
  version: "0.1.0",
  mode: "calls",
  micLock: false,
  menuIcon: true,
  openAtLogin: true,
  permission: "granted",
  protecting: false,
  callApps: [],
};

test("summary tells working, idle and blocked apart", () => {
  assert.deepEqual(summarize(base), { title: "Ready for your next call", tone: "good" });
  assert.equal(summarize({ ...base, protecting: true, callApps: ["x"] }).title, "Protecting this call");
  assert.equal(summarize({ ...base, mode: "off", permission: "denied" }).tone, "idle");
  for (const permission of ["denied", "undecided", "unavailable"] as const)
    assert.equal(summarize({ ...base, permission }).tone, "problem");
  assert.equal(summarize({ ...base, error: "Broken" }).tone, "problem");
  assert.deepEqual(summarize({ ...base, dictationMute: true, dictationMuting: true }), {
    title: "Muting call while dictating",
    tone: "good",
  });
  assert.deepEqual(summarize({ ...base, dictationMute: true, dictationError: "Driver missing" }), {
    title: "Driver missing",
    tone: "problem",
  });
});

test("client sends a request, reads split replies and opens the app when it is not running", async () => {
  const home = mkdtempSync("/tmp/ql-");
  process.env.QUACKLESS_HOME = home;
  try {
    await assert.rejects(send(), NotRunningError);
    let received = "";
    const server = createServer((client) =>
      client.on("data", (data) => {
        received += data;
        const reply = JSON.stringify({ ...base, mode: "always" }) + "\n";
        client.write(reply.slice(0, 10));
        setTimeout(() => client.end(reply.slice(10)), 20);
      }),
    );
    await assert.rejects(
      sendOrOpen({}, () => Promise.reject(new Error("no such app"))),
      NotInstalledError,
    );
    const opened = await sendOrOpen({ mode: "always" }, async () => {
      setTimeout(() => server.listen(join(home, "agent.sock")), 250);
    });
    assert.equal(opened.mode, "always");
    assert.equal(received, '{"mode":"always"}\n');
    server.close();

    const other = createServer((client) => client.on("data", () => client.end('{"version":"9.0.0","state":"on"}\n')));
    await new Promise<void>((done) => other.listen(join(home, "agent.sock"), done));
    await assert.rejects(send(), /do not match/);
    other.close();
  } finally {
    rmSync(home, { recursive: true });
  }
});
