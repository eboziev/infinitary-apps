import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, writeFileSync, utimesSync } from "node:fs";
import { dirname, join } from "node:path";
import { expect, test } from "@playwright/test";
import Database from "better-sqlite3";
import { OutsideReads } from "../../src/core/integrations/outsideReads";
import { openDatabase } from "../../src/core/storage/db";
import { seedTask } from "../../src/core/tasks/seedTask";
import { TaskService } from "../../src/core/tasks/taskService";
import { fencedAnswer, GOOGLE_DATA_FENCE } from "../../src/shared/outsideData";
import { STAND_IN_CLIENT_ID, STAND_IN_CLIENT_SECRET, startGoogleStandIn } from "../helpers/googleStandIn";
import { scratchDir } from "../helpers/scratchDirs";
import { launchApp, SHORT_TICK } from "./launch";

const DAY = 86_400_000;
const WORDS = "Payment for invoice 2214 is due by Nov 4.";
test("live: stores go in the running app", async () => {
  test.setTimeout(120_000);
  const dir = scratchDir("infinitary-live-store-");
  const now = Date.now();
  const db = openDatabase(dir);
  const tasks = new TaskService({ db, strict: true });
  const at = { open: now - 31 * DAY, late: now - DAY, none: 0, closed: now - DAY };
  const root = (id: string) => join(dir, "crewmates", id, "sessions");
  const put = (sessions: string, readAt: number) => {
    const id = "11111111-2222-4333-8444-555555555555";
    const text = readAt ? fencedAnswer(WORDS, { label: GOOGLE_DATA_FENCE, value: "00aa11bb22cc33dd", at: readAt }) : "The print proof is aligned.";
    const store = join(sessions, "antigravity/antigravity-cli/conversations", `${id}.db`);
    mkdirSync(dirname(store), { recursive: true });
    const saved = new Database(store);
    saved.pragma("journal_mode = WAL");
    saved.exec("CREATE TABLE steps (idx integer PRIMARY KEY, step_payload blob)");
    saved.prepare("INSERT INTO steps VALUES (1, ?)").run(Buffer.from(text));
    saved.close();
    const record = join(sessions, `${id}.jsonl`);
    writeFileSync(record, [text, "I answered Lena."].map((words) => `${JSON.stringify({ type: "message", message: { role: "assistant", content: [{ type: "text", text: words }] } })}\n`).join(""));
    for (const file of [store, record]) utimesSync(file, (readAt || now) / 1000, (readAt || now) / 1000);
  };
  const reads = new OutsideReads(join(dir, "integrations"));
  for (const [id, readAt] of Object.entries(at)) {
    seedTask(tasks, { id: `t-${id}`, title: `Task ${id}`, status: id === "closed" ? "cancelled" : "idle", sessionFile: "antigravity:11111111-2222-4333-8444-555555555555" });
    put(root(`t-${id}`), readAt);
    if (readAt) reads.note(`t-${id}`, readAt);
  }
  db.close();
  const aside = join(dir, "moved-away/joined-1/crewmates/t-aside/sessions");
  put(aside, now - DAY);
  put(join(dir, "firstmate"), now - DAY);
  mkdirSync(join(dir, "firstmate/sessions"), { recursive: true });
  renameSync(join(dir, "firstmate/11111111-2222-4333-8444-555555555555.jsonl"), join(dir, "firstmate/sessions/11111111-2222-4333-8444-555555555555.jsonl"));
  const places = { "open, read 31 days ago": root("t-open"), "open, read yesterday": root("t-late"), "open, read nothing of Google's": root("t-none"), closed: root("t-closed"), "set aside by a move": aside, "first mate's old folder": join(dir, "firstmate") };
  const table = () => Object.fromEntries(Object.entries(places).map(([name, sessions]) => [name, { "program's store": existsSync(join(sessions, "antigravity")) ? "there" : "gone", "app's record": [sessions, join(sessions, "sessions")].some((at) => existsSync(join(at, "11111111-2222-4333-8444-555555555555.jsonl"))) ? "there" : "gone", "files holding the words": existsSync(sessions) ? readdirSync(sessions, { recursive: true, withFileTypes: true }).filter((e) => e.isFile() && readFileSync(join(e.parentPath, e.name)).includes(WORDS)).length : 0 }]));
  const say = (title: string, value: unknown) => console.log(`\n${title}\n${JSON.stringify(value, null, 1)}`);
  say("BEFORE THE APP STARTS", table());
  const google = await startGoogleStandIn();
  const launched = await launchApp({ userDataDir: dir, withMockProvider: true, env: { ...SHORT_TICK, INFINITARY_GOOGLE_CLIENT_ID: STAND_IN_CLIENT_ID, INFINITARY_GOOGLE_CLIENT_SECRET: STAND_IN_CLIENT_SECRET, INFINITARY_GOOGLE_URL: google.base } });
  try {
    const gone = () => Object.values(table()).map((row) => row["program's store"]);
    await expect.poll(gone, { timeout: 45_000 }).toEqual(["gone", "there", "there", "gone", "gone", "gone"]);
    say("AFTER THE START, NOTHING PRESSED", table());
    const answer = await launched.page.evaluate(() => (window as unknown as { infinitary: { retention: { deleteOutside(label: string): Promise<unknown> } } }).infinitary.retention.deleteOutside("google-data"));
    say("DELETE GOOGLE CONTENT ANSWERED", answer);
    say("AFTER THE DELETE", table());
    expect(gone()).toEqual(["gone", "gone", "there", "gone", "gone", "gone"]);
    expect(Object.values(table()).map((row) => [row["app's record"], row["files holding the words"]])).toEqual(Array(6).fill(["there", 0]));
  } finally {
    await launched.close();
    await google.close();
  }
});
