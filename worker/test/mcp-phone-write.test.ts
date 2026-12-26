import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { admin, call, connect, putBackupFile, rpc, tool } from "./mcp-helpers";

const ACC = "a0000000-0000-4000-8000-000000000001";
const CASH = "a0000000-0000-4000-8000-000000000002";
const TX = "e0000000-0000-4000-8000-000000000001";
const NOTE = "0e000000-0000-4000-8000-000000000001";
const MEMO = "0f000000-0000-4000-8000-000000000001";
const ITEM = "1a000000-0000-4000-8000-000000000001";
const SHIRT = "1a000000-0000-4000-8000-000000000002";
const LOOK = "1b000000-0000-4000-8000-000000000001";
const WEAR = "1c000000-0000-4000-8000-000000000001";

let access = "";

async function seed() {
  await putBackupFile("Finance/finance.json", JSON.stringify({
    accounts: [{ id: ACC, name: "Fineco", kind: "bank", currency: "EUR", openingBalance: 100 }, { id: CASH, name: "Cash", kind: "cash", currency: "EUR", openingBalance: 0 }],
    categories: [{ name: "Groceries" }], budgets: [],
  }));
  await putBackupFile("Finance/Transactions/2026.json", JSON.stringify({ transactions: [{ id: TX, accountId: ACC, date: "2026-12-09T10:00:00Z", amount: -12.5, payee: "Esselunga", category: "Groceries", source: "manual" }] }));
  await putBackupFile("Notes/Shopping.md", `---\nid: ${NOTE}\nmodified: 2026-12-10T09:00:00Z\n---\n# Shopping\n- [ ] milk\n`);
  await putBackupFile("Notes/Ideas/Plan.md", "# Plan\nhand made, no front matter\n");
  await putBackupFile("Notes/Bank.md", "---\nid: n-bank\nlocked: true\n---\n# SECRET bank\n");
  await putBackupFile("Voice Memos/Idea.json", JSON.stringify({ id: MEMO, title: "Song idea", recordedAt: "2026-12-08T10:00:00Z", duration: 61 }));
  await putBackupFile("Voice Memos/Work/x.json", JSON.stringify({ id: "0f000000-0000-4000-8000-000000000009", title: "Standup", recordedAt: "2026-12-07T10:00:00Z" }));
  await putBackupFile(`Wardrobe/Items/${ITEM}.json`, JSON.stringify({ id: ITEM, name: "Blue jeans", category: "bottoms", laundry: "clean" }));
  await putBackupFile(`Wardrobe/Items/${SHIRT}.json`, JSON.stringify({ id: SHIRT, name: "White shirt", category: "tops", laundry: "clean" }));
  await putBackupFile(`Wardrobe/Looks/${LOOK}.json`, JSON.stringify({ id: LOOK, name: "Office", pieces: [{ itemId: ITEM }, { itemId: SHIRT }] }));
  await putBackupFile("Wardrobe/worn.json", JSON.stringify([{ id: WEAR, day: "2026-12-09", itemIds: [ITEM], note: "" }]));
  await env.BACKUP.put("rss/feeds.json", JSON.stringify(["https://feed.test/rss", "https://other.test/atom.xml"]));
}

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

async function last() {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

async function confirm(pending: any) {
  expect(pending.pending).toBe(true);
  const before = (await readCommands(env.BACKUP)).length;
  const out = data(await tool(access, "confirm_action", { action_id: pending.action_id }));
  expect(await readCommands(env.BACKUP)).toHaveLength(before + 1);
  return out;
}

async function share(sections: Record<string, boolean>, financeAmounts = false) {
  expect((await admin("PUT", "/connector/settings", { sections, financeAmounts })).status).toBe(200);
}

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  await seed();
  access = (await connect()).access_token;
});

describe("auth", () => {
  it("refuses without a token", async () => {
    const r = await call("/mcp", { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "finance_add_transaction", arguments: {} } }) });
    expect(r.status).toBe(401);
  });
});

describe("finance writes", () => {
  it("need Finance shared and amounts allowed", async () => {
    const args = { account: "Fineco", amount: 20, direction: "expense", date: "2026-12-10" };
    expect(err(await tool(access, "finance_add_transaction", args))).toMatch(/Finance is not shared/);
    await share({ finance: true });
    expect(err(await tool(access, "finance_add_transaction", args))).toMatch(/amounts/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("adds, edits and deletes transactions", async () => {
    await share({ finance: true }, true);
    const t = data(await tool(access, "finance_add_transaction", { account: "fineco", amount: 20.5, direction: "expense", date: "2026-12-10", payee: "Bar", category: "Food" }));
    expect(await last()).toMatchObject({ type: "finance.transaction_create", args: { transactionId: t.transaction_id, accountId: ACC, day: "2026-12-10", amount: "-20.50", payee: "Bar", category: "Food" } });
    data(await tool(access, "finance_add_transaction", { account: "Cash", amount: 100, direction: "income", date: "2026-12-10" }));
    expect((await last()).args.amount).toBe("100");
    const listed = data(await tool(access, "finance_transactions", { days: 3650 }));
    expect(listed.transactions[0].id).toBe(TX);
    data(await tool(access, "finance_update_transaction", { transaction: TX, amount: 15, category: "Supermarket" }));
    expect((await last()).args).toEqual({ transactionId: TX, amount: "-15", category: "Supermarket" });
    expect(err(await tool(access, "finance_update_transaction", { transaction: "nope" }))).toMatch(/Nothing to change|No transaction/);
    const p = data(await tool(access, "finance_delete_transaction", { transaction: TX }));
    expect(p.will_do).toMatch(/Esselunga/);
    await confirm(p);
    expect(await last()).toMatchObject({ type: "finance.transaction_delete", args: { transactionId: TX } });
  });

  it("manages accounts, transfers and budgets", async () => {
    await share({ finance: true }, true);
    const a = data(await tool(access, "finance_add_account", { name: "Revolut", kind: "card", currency: "EUR", opening_balance: 50 }));
    expect((await last()).args).toEqual({ accountId: a.account_id, name: "Revolut", kind: "card", currency: "EUR", openingBalance: "50" });
    data(await tool(access, "finance_update_account", { account: "Cash", archived: true }));
    expect((await last()).args).toEqual({ accountId: CASH, archived: true });
    await confirm(data(await tool(access, "finance_delete_account", { account: "Cash" })));
    expect((await last()).type).toBe("finance.account_delete");
    data(await tool(access, "finance_transfer", { from_account: "Fineco", to_account: "Cash", amount: 40, date: "2026-12-10" }));
    expect((await last()).args).toEqual({ fromAccountId: ACC, toAccountId: CASH, amount: "40", day: "2026-12-10" });
    data(await tool(access, "finance_set_budget", { category: "Groceries", monthly: 300 }));
    expect((await last()).args).toEqual({ category: "Groceries", monthly: "300" });
    data(await tool(access, "finance_set_budget", { category: "Groceries", clear: true }));
    expect((await last()).args).toEqual({ category: "Groceries" });
  });
});

describe("notes", () => {
  it("need Notes shared and never touch locked notes", async () => {
    expect(err(await tool(access, "pin_note", { note: "Shopping" }))).toMatch(/not shared/);
    await share({ notes: true });
    expect(err(await tool(access, "delete_note", { note: "SECRET bank" }))).toMatch(/No note/);
    expect(err(await tool(access, "update_note", { note: "n-bank", text: "x" }))).toMatch(/No note/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("updates, moves, pins and deletes", async () => {
    await share({ notes: true });
    data(await tool(access, "update_note", { note: "Shopping", text: "- [ ] milk\n- [ ] bread" }));
    expect(await last()).toMatchObject({ type: "notes.update", args: { noteId: NOTE, path: "Shopping.md", text: "- [ ] milk\n- [ ] bread" } });
    data(await tool(access, "move_note", { note: "Plan", folder: "" }));
    expect(await last()).toMatchObject({ type: "notes.move", args: { path: "Ideas/Plan.md" } });
    expect((await last()).args.noteId).toBeUndefined();
    data(await tool(access, "pin_note", { note: "Shopping", pinned: false }));
    expect((await last()).args).toEqual({ noteId: NOTE, path: "Shopping.md", pinned: false });
    const p = data(await tool(access, "delete_note", { note: "Shopping" }));
    expect(p.will_do).toMatch(/Recently Deleted/);
    await confirm(p);
    expect((await last()).type).toBe("notes.delete");
    data(await tool(access, "notes_create_folder", { name: "Travel" }));
    expect((await last()).args).toEqual({ name: "Travel" });
    data(await tool(access, "notes_rename_folder", { folder: "Ideas", new_name: "Projects" }));
    expect((await last()).args).toEqual({ name: "Ideas", newName: "Projects" });
    await confirm(data(await tool(access, "notes_delete_folder", { folder: "Ideas" })));
    expect((await last()).args).toEqual({ name: "Ideas" });
    expect(err(await tool(access, "notes_create_folder", { name: "a/b" }))).toMatch(/folder/);
  });
});

describe("voice memos", () => {
  it("rename, move, favourite and delete", async () => {
    expect(err(await tool(access, "voice_memo_update", { memo: "Song idea", title: "x" }))).toMatch(/not shared/);
    await share({ voiceMemos: true });
    const r = data(await tool(access, "voice_memo_update", { memo: "song", title: "Chorus idea", folder: "Work", favorite: true }));
    const cmds = (await readCommands(env.BACKUP)).map((c) => [c.type, c.args]);
    expect(cmds).toEqual([
      ["voiceMemos.rename", { memoId: MEMO, title: "Chorus idea" }],
      ["voiceMemos.move", { memoId: MEMO, folder: "Work" }],
      ["voiceMemos.favorite", { memoId: MEMO, favorite: true }],
    ]);
    expect(r.queued).toHaveLength(3);
    data(await tool(access, "voice_memo_update", { memo: MEMO, folder: "" }));
    expect((await last()).args).toEqual({ memoId: MEMO });
    await confirm(data(await tool(access, "voice_memo_delete", { memo: "Standup" })));
    expect((await last()).type).toBe("voiceMemos.delete");
    data(await tool(access, "voice_memos_rename_folder", { folder: "Work", new_name: "Office" }));
    expect((await last()).args).toEqual({ name: "Work", newName: "Office" });
  });
});

describe("wardrobe", () => {
  it("adds, edits and deletes items and looks", async () => {
    await share({ wardrobe: true });
    const it1 = data(await tool(access, "wardrobe_add_item", { name: "Grey hoodie", category: "tops", colors: ["grey"], seasons: ["autumn", "winter"], brand: "Uniqlo" }));
    expect((await last()).args).toEqual({ itemId: it1.item_id, name: "Grey hoodie", category: "tops", subcategory: "Hoodie", colors: ["grey"], seasons: ["autumn", "winter"], brand: "Uniqlo" });
    expect(it1.type).toBe("Hoodie");
    expect(err(await tool(access, "wardrobe_add_item", { name: "x", category: "tops", price: 30 }))).toMatch(/amounts/);
    data(await tool(access, "wardrobe_update_item", { item: "jeans", size: "32", favorite: true }));
    expect((await readCommands(env.BACKUP)).slice(-2).map((c) => [c.type, c.args])).toEqual([
      ["wardrobe.item_update", { itemId: ITEM, size: "32" }], ["wardrobe.item_favorite", { itemId: ITEM, favorite: true }],
    ]);
    const l = data(await tool(access, "wardrobe_create_look", { name: "Weekend", items: ["jeans", "hoodie"] }));
    expect((await last()).args).toEqual({ lookId: l.look_id, name: "Weekend", itemIds: [ITEM, it1.item_id] });
    await confirm(data(await tool(access, "wardrobe_delete_item", { item: "White shirt" })));
    expect((await last()).args).toEqual({ itemId: SHIRT });
    await confirm(data(await tool(access, "wardrobe_delete_look", { look: "Office" })));
    expect((await last()).args).toEqual({ lookId: LOOK });
  });

  it("names items by type: picked from the catalogue, custom accepted, name optional", async () => {
    await share({ wardrobe: true });
    // No name: the type is enough; the catalogue's spelling is kept; the name sent stands in for older apps.
    const tee = data(await tool(access, "wardrobe_add_item", { category: "tops", type: "t-SHIRT", brand: "Uniqlo", colors: ["navy"] }));
    expect(tee.type).toBe("T-shirt");
    expect(tee.will_do).toBe("Add “T-shirt” (Tops) to the wardrobe");
    expect((await last()).args).toEqual({ itemId: tee.item_id, name: "T-shirt", category: "tops", subcategory: "T-shirt", brand: "Uniqlo", colors: ["navy"] });
    // An unknown type is a custom one, kept as written.
    const henley = data(await tool(access, "wardrobe_add_item", { category: "tops", type: "Henley" }));
    expect((await last()).args).toMatchObject({ itemId: henley.item_id, subcategory: "Henley" });
    // Neither type nor a name that mentions one: the category's most used type (Henley once, T-shirt once: the catalogue's first wins).
    data(await tool(access, "wardrobe_add_item", { category: "tops", name: "Something comfy" }));
    expect((await last()).args).toMatchObject({ name: "Something comfy", subcategory: "T-shirt" });
    data(await tool(access, "wardrobe_add_item", { category: "shoes" }));
    expect((await last()).args).toMatchObject({ name: "Sneakers", subcategory: "Sneakers" });
    // The older field still works.
    data(await tool(access, "wardrobe_add_item", { category: "bottoms", subcategory: "chinos" }));
    expect((await last()).args).toMatchObject({ subcategory: "Chinos" });
    expect(err(await tool(access, "wardrobe_add_item", { type: "Jeans" }))).toMatch(/category/);

    // Reads show the type as the name; old names (no type) still show and still match.
    await putBackupFile(`Wardrobe/Items/${SHIRT}.json`, JSON.stringify({ id: SHIRT, name: "White shirt", category: "tops", subcategory: "Shirt", brand: "COS" }));
    const read = data(await tool(access, "wardrobe_items", { query: "white shirt" }));
    expect(read.items).toEqual([expect.objectContaining({ id: SHIRT, name: "Shirt", type: "Shirt", subcategory: "Shirt" })]);
    expect(data(await tool(access, "wardrobe_items", { query: "blue jeans" })).items).toEqual([expect.objectContaining({ id: ITEM, name: "Blue jeans" })]);

    // Edits find items by type, old name or brand; a type is checked against the item's category.
    data(await tool(access, "wardrobe_update_item", { item: "White shirt", type: "polo" }));
    expect((await last()).args).toEqual({ itemId: SHIRT, subcategory: "Polo" });
    data(await tool(access, "wardrobe_update_item", { item: "COS", size: "M" }));
    expect((await last()).args).toEqual({ itemId: SHIRT, size: "M" });
    // Items sharing a type: the error names brand and colour to tell them apart.
    data(await tool(access, "wardrobe_add_item", { category: "tops", type: "T-shirt", brand: "Zara", colors: ["white"] }));
    expect(err(await tool(access, "wardrobe_update_item", { item: "T-shirt", size: "L" }))).toMatch(/T-shirt · Uniqlo · navy.*T-shirt · Zara · white/);
    data(await tool(access, "wardrobe_update_item", { item: "zara t-shirt", size: "L" }));
    expect((await last()).args).toMatchObject({ size: "L" });
    // A new category resets the type to that category's usual one, unless the old type belongs to it too.
    const leggings = data(await tool(access, "wardrobe_add_item", { category: "bottoms", type: "Leggings" }));
    data(await tool(access, "wardrobe_update_item", { item: leggings.item_id, category: "activewear" }));
    expect((await last()).args).toEqual({ itemId: leggings.item_id, category: "activewear" });
    data(await tool(access, "wardrobe_update_item", { item: "COS", category: "outerwear" }));
    expect((await last()).args).toEqual({ itemId: SHIRT, category: "outerwear", subcategory: "Jacket" });
    // A name is still accepted (and stored), never shown.
    data(await tool(access, "wardrobe_update_item", { item: "COS", name: "My nice shirt" }));
    expect((await last()).args).toEqual({ itemId: SHIRT, name: "My nice shirt" });
  });

  it("carries a quantity: set on add and edit, read back with the pieces counted", async () => {
    await share({ wardrobe: true });
    const socks = data(await tool(access, "wardrobe_add_item", { category: "underwear", type: "Socks", quantity: 5 }));
    expect((await last()).args).toMatchObject({ itemId: socks.item_id, subcategory: "Socks", quantity: 5 });
    data(await tool(access, "wardrobe_update_item", { item: "jeans", quantity: 2 }));
    expect((await last()).args).toEqual({ itemId: ITEM, quantity: 2 });
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", quantity: 0 }))).toBeTruthy();
    expect(err(await tool(access, "wardrobe_add_item", { category: "tops", quantity: 100 }))).toBeTruthy();
    // Files from before quantities read as one piece each.
    await putBackupFile(`Wardrobe/Items/${SHIRT}.json`, JSON.stringify({ id: SHIRT, name: "White shirt", category: "tops", subcategory: "Shirt", quantity: 3 }));
    const read = data(await tool(access, "wardrobe_items", {}));
    expect(read.items.find((i: any) => i.id === SHIRT).quantity).toBe(3);
    expect(read.items.find((i: any) => i.id === ITEM).quantity).toBe(1);
    expect(read.pieces).toBe(read.total + 2);
  });

  it("no longer offers worn days or laundry, and keeps them out of what it reads", async () => {
    await share({ wardrobe: true });
    const list = ((await (await rpc(access, "tools/list")).json()) as any).result.tools as any[];
    const names = list.map((t) => t.name);
    for (const gone of ["wardrobe_log_worn", "wardrobe_remove_worn", "wardrobe_set_laundry", "wardrobe_worn"]) {
      expect(names, gone).not.toContain(gone);
      expect(err(await tool(access, gone, {})), gone).toMatch(/Unknown tool/);
    }
    for (const t of list.filter((x) => x.name.startsWith("wardrobe_"))) {
      expect(JSON.stringify(t), t.name).not.toMatch(/laundry|wears?_|worn/i);
    }
    // The backup still has a worn day and laundry states: nothing of them comes out.
    const items = data(await tool(access, "wardrobe_items", {}));
    expect(JSON.stringify(items)).not.toMatch(/laundry|wears|worn/i);
    expect(items.items.map((i: any) => i.name).sort()).toEqual(["Blue jeans", "White shirt"]);
    const before = (await readCommands(env.BACKUP)).length;
    data(await tool(access, "wardrobe_update_item", { item: "jeans", notes: "dark wash" }));
    expect((await last()).args).toEqual({ itemId: ITEM, notes: "dark wash" });
    expect((await readCommands(env.BACKUP)).length).toBe(before + 1);
    expect(err(await tool(access, "wardrobe_update_item", { item: "jeans", wears_before_wash: 3 }))).toBeTruthy();
  });
});

describe("rss", () => {
  it("marks read, stars, edits and unsubscribes (server and phone)", async () => {
    data(await tool(access, "rss_mark_read", { links: ["https://feed.test/a1"] }));
    expect(await last()).toMatchObject({ type: "rss.set_read", args: { links: ["https://feed.test/a1"], read: true } });
    data(await tool(access, "rss_mark_read", { feed: "other.test" }));
    expect((await last())).toMatchObject({ type: "rss.mark_all_read", args: { feedUrl: "https://other.test/atom.xml" } });
    data(await tool(access, "rss_mark_read", { all: true }));
    expect((await last()).args).toEqual({});
    expect(err(await tool(access, "rss_mark_read", {}))).toMatch(/links/);
    data(await tool(access, "rss_star", { link: "https://feed.test/a1" }));
    expect((await last()).args).toEqual({ link: "https://feed.test/a1", starred: true });
    data(await tool(access, "rss_update_feed", { feed: "feed.test", folder: "News" }));
    expect((await last()).args).toEqual({ feedUrl: "https://feed.test/rss", folder: "News" });
    const p = data(await tool(access, "rss_unsubscribe", { feed: "feed.test" }));
    expect(JSON.parse((await (await env.BACKUP.get("rss/feeds.json"))!.text()))).toHaveLength(2);
    await confirm(p);
    expect((await last()).args).toEqual({ feedUrl: "https://feed.test/rss" });
    expect(JSON.parse((await (await env.BACKUP.get("rss/feeds.json"))!.text()))).toEqual(["https://other.test/atom.xml"]);
  });
});

describe("confirmed deletes act only on the confirmed item", () => {
  it("notes: a renamed note is not deleted, a same-titled newcomer is never touched", async () => {
    await share({ notes: true });
    const p = data(await tool(access, "delete_note", { note: "Shopping" }));
    await putBackupFile("Notes/Shopping.md", `---\nid: ${NOTE}\n---\n# Groceries\n`);
    await putBackupFile("Notes/Other.md", "---\nid: 0e000000-0000-4000-8000-000000000099\n---\n# Shopping\n");
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("finance: a deleted transaction fails cleanly", async () => {
    await share({ finance: true }, true);
    const p = data(await tool(access, "finance_delete_transaction", { transaction: TX }));
    await putBackupFile("Finance/Transactions/2026.json", JSON.stringify({ transactions: [] }));
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
  });

  it("wardrobe: ambiguous names return the candidates", async () => {
    await share({ wardrobe: true });
    await putBackupFile(`Wardrobe/Items/${SHIRT}.json`, JSON.stringify({ id: SHIRT, name: "Blue jeans", category: "bottoms" }));
    const msg = err(await tool(access, "wardrobe_delete_item", { item: "Blue jeans" }));
    expect(msg).toContain(ITEM);
    expect(msg).toContain(SHIRT);
  });
});

describe("more phone actions", () => {
  it("finance: corrects a balance and manages holdings", async () => {
    await share({ finance: true }, true);
    data(await tool(access, "finance_correct_balance", { account: "Fineco", balance: 1234.5, date: "2026-12-10" }));
    expect((await last())).toMatchObject({ type: "finance.set_balance", args: { accountId: ACC, balance: "1234.50", day: "2026-12-10" } });
    const h = data(await tool(access, "finance_add_holding", { account: "Fineco", name: "Vanguard FTSE All-World", ticker: "VWCE", units: 12.5, price: 120.1, currency: "EUR" }));
    expect((await last()).args).toEqual({ holdingId: h.holding_id, accountId: ACC, name: "Vanguard FTSE All-World", ticker: "VWCE", units: "12.5", price: "120.1", currency: "EUR" });
    data(await tool(access, "finance_update_holding", { holding: "VWCE", units: 13 }));
    expect((await last()).args).toEqual({ holdingId: h.holding_id, units: "13" });
    await confirm(data(await tool(access, "finance_delete_holding", { holding: "Vanguard" })));
    expect((await last()).args).toEqual({ holdingId: h.holding_id });
  });

  it("finance: investment plans per holding (add, list, edit, delete confirmed)", async () => {
    const BROKER = "a0000000-0000-4000-8000-000000000003";
    const VWCE = "b0000000-0000-4000-8000-000000000001";
    const SP500 = "b0000000-0000-4000-8000-000000000002";
    const PLAN = "c0000000-0000-4000-8000-000000000001";
    const EX1 = "d0000000-0000-4000-8000-000000000001";
    const EX2 = "d0000000-0000-4000-8000-000000000002";
    await putBackupFile("Finance/finance.json", JSON.stringify({
      accounts: [{ id: ACC, name: "Buddy", kind: "bank", currency: "EUR" }, { id: BROKER, name: "Scalable", kind: "investment", currency: "EUR" }],
      holdings: [{ id: VWCE, accountId: BROKER, name: "All-World", ticker: "VWCE.DE", isin: "", units: 4.2, price: 140, currency: "EUR" },
        { id: SP500, accountId: BROKER, name: "S&P 500", ticker: "SXR8.DE", isin: "", units: 1, price: 600, currency: "EUR" }],
    }));
    await putBackupFile("Finance/plans.json", JSON.stringify({
      plans: [{ id: PLAN, holdingId: VWCE, amount: 100, schedule: { frequency: "monthly", rule: "dayOfMonth", day: 1, shift: "after" },
        fromAccountId: ACC, fee: 0, startDay: "2026-01-01", active: true,
        executions: [{ id: EX1, day: `${new Date().getUTCFullYear()}-01-02`, period: "x", amount: 100, units: 0.8, estimated: true },
          { id: EX2, day: "2001-02-01", amount: 100 }] }],
    }));
    await share({ finance: true }, false);
    expect(err(await tool(access, "finance_add_plan", { holding: "S&P", from_account: "Buddy", amount: 50, day: 1 }))).toContain("amounts");
    // Without the amounts switch no execution figures come back, and none can be changed.
    const before = (await readCommands(env.BACKUP)).length;
    const listed = await tool(access, "finance_plan_executions", {});
    expect(err(listed)).toContain("amounts");
    expect(listed.content[0].text).not.toContain("0.8");
    expect(err(await tool(access, "finance_holdings", {}))).toContain("amounts");
    expect(err(await tool(access, "finance_update_plan_execution", { execution: EX1, units: 1 }))).toContain("amounts");
    expect(err(await tool(access, "finance_delete_plan_execution", { execution: EX2 }))).toContain("amounts");
    expect(await readCommands(env.BACKUP)).toHaveLength(before);
    await share({ finance: true }, true);

    const list = data(await tool(access, "finance_holdings", {}));
    const vwce = list.holdings.find((h: any) => h.id === VWCE);
    expect(vwce.investment_plan).toMatchObject({ id: PLAN, amount: 100, day: 1, from_account: "Buddy", active: true, executions: 2, pending_price: 1, bought_this_year: 100 });
    expect(list.holdings.find((h: any) => h.id === SP500).investment_plan).toBeUndefined();

    expect(err(await tool(access, "finance_add_plan", { holding: "VWCE", from_account: "Buddy", amount: 50, day: 1 }))).toContain("already has");
    expect(err(await tool(access, "finance_add_plan", { holding: "SXR8", from_account: "Buddy", amount: 50, day: 29 }))).toBeTruthy();
    const added = data(await tool(access, "finance_add_plan", { holding: "SXR8", from_account: "Buddy", amount: 50, day: 15, fee: 0.99, start_date: "2026-12-01" }));
    expect(await last()).toMatchObject({ type: "finance.plan_create", args: { planId: added.plan_id, holdingId: SP500, fromAccountId: ACC, amount: "50", day: 15, fee: "0.99", startDay: "2026-12-01" } });
    // The queued plan counts at once: a second one for the same holding is refused, and it can be edited.
    expect(err(await tool(access, "finance_add_plan", { holding: "S&P 500", from_account: "Buddy", amount: 50, day: 1 }))).toContain("already has");
    data(await tool(access, "finance_update_plan", { holding: "S&P 500", active: false }));
    expect((await last()).args).toEqual({ planId: added.plan_id, active: false });

    expect(err(await tool(access, "finance_update_plan", { holding: "VWCE" }))).toContain("Nothing to change");
    data(await tool(access, "finance_update_plan", { holding: "VWCE", amount: 150, day: 3, from_account: "Scalable" }));
    expect((await last()).args).toEqual({ planId: PLAN, amount: "150", day: 3, fromAccountId: BROKER });

    data(await tool(access, "finance_pause_plan", { holding: "VWCE" }));
    expect(await last()).toMatchObject({ type: "finance.plan_update", args: { planId: PLAN, active: false } });
    data(await tool(access, "finance_resume_plan", { holding: "All-World" }));
    expect(await last()).toMatchObject({ type: "finance.plan_update", args: { planId: PLAN, active: true } });

    const ex = data(await tool(access, "finance_plan_executions", { holding: "VWCE" })).executions;
    expect(ex.map((e: any) => e.id)).toEqual([EX2, EX1]);
    expect(ex[1]).toMatchObject({ plan_id: PLAN, holding: "All-World VWCE.DE", amount: 100, units: 0.8, estimated: true });
    expect(ex[0].pending).toBe(true);
    expect(err(await tool(access, "finance_update_plan_execution", { execution: EX2, amount: 99 }))).toContain("no price yet");
    data(await tool(access, "finance_update_plan_execution", { execution: EX1, units: 0.812345, price: 123.1 }));
    expect(await last()).toMatchObject({ type: "finance.plan_execution_update", args: { executionId: EX1, planId: PLAN, units: "0.812345", price: "123.1" } });
    await confirm(data(await tool(access, "finance_delete_plan_execution", { execution: EX2 })));
    expect(await last()).toMatchObject({ type: "finance.plan_execution_delete", args: { executionId: EX2, planId: PLAN } });

    await confirm(data(await tool(access, "finance_delete_plan", { holding: PLAN })));
    expect(await last()).toMatchObject({ type: "finance.plan_delete", args: { planId: PLAN } });
  });

  it("notes and memos: restore, erase (confirmed) and duplicate", async () => {
    await share({ notes: true, voiceMemos: true });
    data(await tool(access, "notes_restore", { title: "Old list" }));
    expect((await last())).toMatchObject({ type: "notes.restore", args: { title: "Old list" } });
    await confirm(data(await tool(access, "notes_erase", { title: "Old list" })));
    expect((await last())).toMatchObject({ type: "notes.erase", args: { title: "Old list" } });
    data(await tool(access, "voice_memo_duplicate", { memo: "Song idea" }));
    expect((await last())).toMatchObject({ type: "voiceMemos.duplicate", args: { memoId: MEMO } });
    data(await tool(access, "voice_memo_restore", { title: "Old take" }));
    expect((await last()).type).toBe("voiceMemos.restore");
    await confirm(data(await tool(access, "voice_memo_erase", { title: "Old take" })));
    expect((await last())).toMatchObject({ type: "voiceMemos.erase", args: { title: "Old take" } });
  });
});
