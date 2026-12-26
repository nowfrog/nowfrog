import { INBOX_KEY as RSS_INBOX_KEY } from "../../rss";
import { ToolError, type Tool, type ToolCtx } from "../server";
import { readJSON, writeJSON } from "../util";
import { schema, type PropSchema } from "../validate";
import { limitProp, matches, norm, num } from "./backend";
import { byName, changed, newId } from "./life";
import { dateProp, money, pendingCommands, pinned, queue, requireAmounts, resolve, stillThere, todayIn, zoneOf, type Named } from "./life-common";
import { hasFile, photoProps, releaseStaged, stagePhoto } from "./file-input";
import { cleanFolder, cleanTitle, findNote, noMatch, scanNotes } from "./notes";
import { listDocs, memos, readDoc, requireSection, transactions, wardrobeItems, type FinanceFile } from "./phone";
import { WARDROBE_TYPES, canonicalType, categoryKey, categoryTitle, defaultType, displayName, inferType, typesHelp } from "./wardrobe-types";

/**
 * Write tools for Finance, Notes, Voice Memos, Wardrobe and the phone side of RSS. Like the Life tools they queue
 * commands for the phone (commands.ts); each keeps its Settings › Claude switch, and Finance writes also need the
 * amounts permission. Locked notes cannot be found, so no command ever names one. Destructive tools pin the item
 * Andrea confirmed (id + fingerprint) in the pending action and act only on it.
 */

// MARK: Finance

const KINDS = ["bank", "card", "cash", "wallet", "savings", "investment", "property", "loan", "creditCard", "other"];

function requireFinance(ctx: ToolCtx): void {
  requireSection(ctx, "finance");
  requireAmounts(ctx, "Changing Finance");
}

interface Acc extends Named { raw: any }
interface Txn extends Named { raw: any; accountId: string }

async function accounts(ctx: ToolCtx): Promise<Acc[]> {
  const fin = (await readDoc<FinanceFile>(ctx, "Finance/finance.json")) ?? {};
  const out: Acc[] = (fin.accounts ?? []).filter((a) => typeof a?.id === "string").map((a) => ({ id: a.id, name: a.name, raw: a }));
  for (const c of await pendingCommands(ctx, "finance.account_create")) out.push({ id: String(c.args.accountId), name: String(c.args.name), pending: true, raw: c.args });
  return out;
}

const accountsHint = (l: Acc[]) => `Accounts: ${l.map((a) => a.name).join(", ") || "(none)"}`;

async function findAccount(ctx: ToolCtx, ref: string, list?: Acc[]): Promise<Acc> {
  const l = list ?? (await accounts(ctx));
  return resolve(l, ref, "account", accountsHint(l));
}

async function txList(ctx: ToolCtx): Promise<Txn[]> {
  const list: Txn[] = (await transactions(ctx, 0)).map((t) => ({ id: t.id, name: `${t.date.slice(0, 10)} ${t.payee ?? ""}`.trim(), raw: t, accountId: t.accountId }));
  for (const c of await pendingCommands(ctx, "finance.transaction_create")) {
    list.push({ id: String(c.args.transactionId), name: `${c.args.day} ${c.args.payee ?? ""}`.trim(), pending: true, accountId: String(c.args.accountId), raw: { ...c.args, date: c.args.day } });
  }
  return list;
}

async function findTransaction(ctx: ToolCtx, ref: string): Promise<{ t: Txn; accounts: Acc[] }> {
  const accs = await accounts(ctx);
  const t = (await txList(ctx)).find((x) => x.id.toLowerCase() === ref.toLowerCase());
  if (!t) throw new ToolError(`No transaction with id "${ref}". Use finance_transactions to find its id.`);
  return { t, accounts: accs };
}

const txFp = (t: Txn) => JSON.stringify([String(t.raw.date).slice(0, 10), String(t.raw.amount), t.raw.payee ?? "", t.accountId]);

function signed(amount: number, direction: string): string {
  return (direction === "income" ? "" : "-") + money(amount);
}

function txText(t: Txn, accs: Acc[]): string {
  const acc = accs.find((a) => a.id.toLowerCase() === t.accountId.toLowerCase())?.name;
  return `${String(t.raw.date).slice(0, 10)} ${t.raw.payee || t.raw.category || "transaction"} ${num(t.raw.amount) ?? t.raw.amount}${acc ? ` (${acc})` : ""}`;
}

const txFields: Record<string, PropSchema> = {
  account: { type: "string", maxLength: 100, description: "Account name or id" },
  amount: { type: "number", minimum: 0.01, maximum: 100_000_000, description: "Positive amount; the direction gives the sign" },
  direction: { type: "string", enum: ["expense", "income"], description: "expense = money out (default), income = money in" },
  date: dateProp("Day, YYYY-MM-DD (default today)"),
  payee: { type: "string", maxLength: 200 },
  category: { type: "string", maxLength: 60 },
  notes: { type: "string", maxLength: 2000 },
};

const financeAddTx: Tool = {
  name: "finance_add_transaction",
  title: "Finance: add a transaction",
  description: "Records an expense or income in nowfrog Finance (only if Andrea shared Finance and allowed amounts): account, positive amount + direction, day, payee, category, notes. Not for subscriptions (subscriptions_create) or moving money between accounts (finance_transfer).",
  input: schema(txFields, ["account", "amount"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const acc = await findAccount(ctx, a.account);
    const day = a.date ?? todayIn(await zoneOf(ctx), ctx.now);
    const amount = signed(a.amount, a.direction ?? "expense");
    const id = newId();
    return queue(ctx, "finance.transaction_create", {
      transactionId: id, accountId: acc.id, day, amount, payee: a.payee, category: a.category, notes: a.notes,
    }, `Add ${a.direction === "income" ? "income" : "expense"} ${money(a.amount)} ${a.payee ? `(${a.payee}) ` : ""}on ${day} to ${acc.name}`, { transaction_id: id });
  },
};

const financeUpdateTx: Tool = {
  name: "finance_update_transaction",
  title: "Finance: edit a transaction",
  description: "Edits a transaction by its id (from finance_transactions): account, amount (keeps its sign unless direction is given), direction, day, payee, category, notes.",
  input: schema({ transaction: { type: "string", maxLength: 60, description: "Transaction id" }, ...txFields }, ["transaction"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    changed(a, Object.keys(txFields));
    const { t, accounts: accs } = await findTransaction(ctx, a.transaction);
    const acc = a.account ? await findAccount(ctx, a.account, accs) : undefined;
    let amount: string | undefined;
    if (a.amount !== undefined) {
      const was = num(t.raw.amount) ?? 0;
      amount = signed(a.amount, a.direction ?? (was > 0 ? "income" : "expense"));
    } else if (a.direction) {
      amount = signed(Math.abs(num(t.raw.amount) ?? 0), a.direction);
    }
    return queue(ctx, "finance.transaction_update", {
      transactionId: t.id, accountId: acc?.id, day: a.date, amount, payee: a.payee, category: a.category, notes: a.notes,
    }, `Edit transaction ${txText(t, accs)}`);
  },
};

const financeDeleteTx: Tool = {
  name: "finance_delete_transaction",
  title: "Finance: delete a transaction",
  description: "Prepares deleting a transaction (by id). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ transaction: { type: "string", maxLength: 60 } }, ["transaction"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireFinance(ctx);
    const { t, accounts: accs } = await findTransaction(ctx, a.transaction);
    return pinned(`Delete transaction ${txText(t, accs)}`, { id: t.id, fp: txFp(t) });
  },
  async run(ctx, a) {
    requireFinance(ctx);
    const t = stillThere(await txList(ctx), a.target, txFp, "transaction");
    return queue(ctx, "finance.transaction_delete", { transactionId: t.id }, `Delete transaction ${txText(t, await accounts(ctx))}`);
  },
};

const financeAddAccount: Tool = {
  name: "finance_add_account",
  title: "Finance: add an account",
  description: "Adds an account (bank, card, cash, savings, loan…) to nowfrog Finance with its currency and opening balance.",
  input: schema({
    name: { type: "string", minLength: 1, maxLength: 100 },
    kind: { type: "string", enum: KINDS },
    currency: { type: "string", maxLength: 3, pattern: "^[A-Z]{3}$" },
    opening_balance: { type: "number", minimum: -100_000_000, maximum: 100_000_000 },
    opening_date: dateProp("Day of the opening balance"),
    notes: { type: "string", maxLength: 2000 },
  }, ["name", "kind", "currency"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const id = newId();
    return queue(ctx, "finance.account_create", {
      accountId: id, name: a.name, kind: a.kind, currency: a.currency, openingBalance: a.opening_balance !== undefined ? money(a.opening_balance) : undefined,
      openingDay: a.opening_date, notes: a.notes,
    }, `Add ${a.kind} account “${a.name}” (${a.currency})`, { account_id: id });
  },
};

const financeUpdateAccount: Tool = {
  name: "finance_update_account",
  title: "Finance: edit / archive an account",
  description: "Renames an account, changes its kind or notes, or archives / unarchives it.",
  input: schema({
    account: { type: "string", maxLength: 100 }, name: { type: "string", minLength: 1, maxLength: 100 }, kind: { type: "string", enum: KINDS },
    notes: { type: "string", maxLength: 2000 }, archived: { type: "boolean" },
  }, ["account"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    changed(a, ["name", "kind", "notes", "archived"]);
    const acc = await findAccount(ctx, a.account);
    return queue(ctx, "finance.account_update", { accountId: acc.id, name: a.name, kind: a.kind, notes: a.notes, archived: a.archived }, `Edit account “${acc.name}”`);
  },
};

const financeDeleteAccount: Tool = {
  name: "finance_delete_account",
  title: "Finance: delete an account",
  description: "Prepares deleting an account the way the app does. Returns a pending action; it runs only through confirm_action after Andrea says yes. (finance_update_account archived: true hides it instead.)",
  input: schema({ account: { type: "string", maxLength: 100 } }, ["account"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireFinance(ctx);
    const acc = await findAccount(ctx, a.account);
    return pinned(`Delete the account “${acc.name}”`, { id: acc.id, fp: byName(acc) });
  },
  async run(ctx, a) {
    requireFinance(ctx);
    const acc = stillThere(await accounts(ctx), a.target, byName, "account");
    return queue(ctx, "finance.account_delete", { accountId: acc.id }, `Delete account “${acc.name}”`);
  },
};

const financeTransfer: Tool = {
  name: "finance_transfer",
  title: "Finance: transfer between accounts",
  description: "Records money moved from one account to another (not spending): amount, and the amount received if the currencies differ.",
  input: schema({
    from_account: { type: "string", maxLength: 100 }, to_account: { type: "string", maxLength: 100 },
    amount: { type: "number", minimum: 0.01, maximum: 100_000_000 }, received_amount: { type: "number", minimum: 0.01, maximum: 100_000_000 },
    date: dateProp("Day (default today)"), notes: { type: "string", maxLength: 2000 },
  }, ["from_account", "to_account", "amount"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const list = await accounts(ctx);
    const from = await findAccount(ctx, a.from_account, list);
    const to = await findAccount(ctx, a.to_account, list);
    if (from.id === to.id) throw new ToolError("Pick two different accounts");
    const day = a.date ?? todayIn(await zoneOf(ctx), ctx.now);
    return queue(ctx, "finance.transfer", {
      fromAccountId: from.id, toAccountId: to.id, amount: money(a.amount), receivedAmount: a.received_amount !== undefined ? money(a.received_amount) : undefined, day, notes: a.notes,
    }, `Transfer ${money(a.amount)} from ${from.name} to ${to.name} on ${day}`);
  },
};

const financeBudget: Tool = {
  name: "finance_set_budget",
  title: "Finance: set a monthly budget",
  description: "Sets the monthly budget of a spending category, or removes it (clear: true).",
  input: schema({ category: { type: "string", minLength: 1, maxLength: 60 }, monthly: { type: "number", minimum: 0, maximum: 100_000_000 }, clear: { type: "boolean" } }, ["category"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    if ((a.monthly === undefined) === !a.clear) throw new ToolError("Give either monthly or clear: true");
    return queue(ctx, "finance.budget_set", { category: a.category, monthly: a.clear ? undefined : money(a.monthly) },
      a.clear ? `Remove the budget of ${a.category}` : `Set the ${a.category} budget to ${money(a.monthly)} a month`);
  },
};

// MARK: Notes

async function unlockedNotes(ctx: ToolCtx) {
  requireSection(ctx, "notes");
  return (await scanNotes(ctx, false)).notes;
}

async function findNoteFile(ctx: ToolCtx, ref: string) {
  const notes = await unlockedNotes(ctx);
  const n = findNote(notes, ref);
  if (!n) throw noMatch(ref);
  return { n, notes };
}

const noteFp = (n: { path: string; title: string }) => JSON.stringify([n.path, n.title]);
const noteRef = { type: "string" as const, maxLength: 200, description: "Note id or title (from list_notes)" };

const updateNote: Tool = {
  name: "update_note",
  title: "Notes: rewrite a note",
  description: "Replaces the title and/or the whole text of an existing note (Markdown, one line per block like create_note; without the title). Read it first with read_note and send the full new text. To add lines at the end use append_note. Locked notes cannot be changed.",
  input: schema({ note: noteRef, title: { type: "string", minLength: 1, maxLength: 200 }, text: { type: "string", maxLength: 20_000 } }, ["note"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["title", "text"]);
    const { n } = await findNoteFile(ctx, a.note);
    const title = a.title !== undefined ? cleanTitle(a.title) : undefined;
    if (title === "") throw new ToolError("The title is empty");
    return queue(ctx, "notes.update", { noteId: n.noteId, path: n.path, title, text: a.text }, `Rewrite note “${n.title}”`);
  },
};

const notesAddImage: Tool = {
  name: "notes_add_image",
  title: "Notes: add a picture",
  description:
    "Adds a picture on a new line at the end of an existing note (by id or title from list_notes), stored as the editor's Choose Photo stores one " +
    "(downscaled to at most 2048 px, JPEG). Give photo_base64 or photo_url: JPEG, PNG or HEIC, at most 10 MB. The photo waits privately for the phone " +
    "and is deleted once applied. One picture per call. Locked notes cannot be changed.",
  input: schema({ note: noteRef, ...photoProps("The picture") }, ["note"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    if (!hasFile(a)) throw new ToolError("Give the picture as photo_base64 or photo_url.");
    const { n } = await findNoteFile(ctx, a.note);
    const photo = await stagePhoto(ctx, a, "notes_add_image", { section: "notes", ref: n.noteId ?? n.path });
    return releaseStaged(ctx, photo, () => queue(ctx, "notes.add_image", { noteId: n.noteId, path: n.path, photo }, `Add a picture to note “${n.title}”`));
  },
};

const moveNote: Tool = {
  name: "move_note",
  title: "Notes: move to a folder",
  description: "Moves a note to a folder (created if missing); without a folder (or \"\") it moves to the top level.",
  input: schema({ note: noteRef, folder: { type: "string", maxLength: 80 } }, ["note"]),
  kind: "write",
  async run(ctx, a) {
    const folder = cleanFolder(a.folder ?? "");
    const { n } = await findNoteFile(ctx, a.note);
    return queue(ctx, "notes.move", { noteId: n.noteId, path: n.path, folder }, `Move note “${n.title}” to ${folder ?? "the top level"}`);
  },
};

const pinNote: Tool = {
  name: "pin_note",
  title: "Notes: pin / unpin",
  description: "Pins a note to the top of the list (pinned: true, default) or unpins it.",
  input: schema({ note: noteRef, pinned: { type: "boolean" } }, ["note"]),
  kind: "write",
  async run(ctx, a) {
    const { n } = await findNoteFile(ctx, a.note);
    const on = a.pinned ?? true;
    return queue(ctx, "notes.pin", { noteId: n.noteId, path: n.path, pinned: on }, `${on ? "Pin" : "Unpin"} note “${n.title}”`);
  },
};

const deleteNote: Tool = {
  name: "delete_note",
  title: "Notes: delete",
  description: "Prepares moving a note to Recently Deleted (Andrea can restore it in the app for 30 days). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ note: noteRef }, ["note"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const { n } = await findNoteFile(ctx, a.note);
    return pinned(`Move note “${n.title}” to Recently Deleted`, { id: n.id, fp: noteFp(n) });
  },
  async run(ctx, a) {
    const n = stillThere(await unlockedNotes(ctx), a.target, noteFp, "note");
    return queue(ctx, "notes.delete", { noteId: n.noteId, path: n.path }, `Delete note “${n.title}”`);
  },
};

async function noteFolders(ctx: ToolCtx): Promise<Named[]> {
  const notes = await unlockedNotes(ctx);
  const names = new Set(notes.map((n) => n.folder).filter((f): f is string => !!f));
  for (const c of await pendingCommands(ctx, "notes.folder_create")) names.add(String(c.args.name));
  return [...names].map((f) => ({ id: f, name: f }));
}

const folderHint = "Use list_notes to see the folders.";

const notesCreateFolder: Tool = {
  name: "notes_create_folder",
  title: "Notes: create a folder",
  description: "Creates a folder in nowfrog Notes.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    const name = cleanFolder(a.name)!;
    return queue(ctx, "notes.folder_create", { name }, `Create notes folder “${name}”`);
  },
};

const notesRenameFolder: Tool = {
  name: "notes_rename_folder",
  title: "Notes: rename a folder",
  description: "Renames a folder in nowfrog Notes.",
  input: schema({ folder: { type: "string", maxLength: 80 }, new_name: { type: "string", minLength: 1, maxLength: 80 } }, ["folder", "new_name"]),
  kind: "write",
  async run(ctx, a) {
    const f = resolve(await noteFolders(ctx), a.folder, "folder", folderHint);
    const name = cleanFolder(a.new_name)!;
    return queue(ctx, "notes.folder_rename", { name: f.name, newName: name }, `Rename notes folder “${f.name}” to “${name}”`);
  },
};

const notesDeleteFolder: Tool = {
  name: "notes_delete_folder",
  title: "Notes: delete a folder",
  description: "Prepares deleting a Notes folder; its notes go to Recently Deleted, as in the app. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ folder: { type: "string", maxLength: 80 } }, ["folder"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const f = resolve(await noteFolders(ctx), a.folder, "folder", folderHint);
    const n = (await unlockedNotes(ctx)).filter((x) => x.folder === f.name).length;
    return pinned(`Delete the notes folder “${f.name}” and move its ${n} note${n === 1 ? "" : "s"} to Recently Deleted`, { id: f.id, fp: f.name });
  },
  async run(ctx, a) {
    const f = stillThere(await noteFolders(ctx), a.target, byName, "folder");
    return queue(ctx, "notes.folder_delete", { name: f.name }, `Delete notes folder “${f.name}”`);
  },
};

// MARK: Voice Memos

interface MemoRef extends Named { title: string; recorded_at?: string; folder?: string }

async function memoList(ctx: ToolCtx): Promise<MemoRef[]> {
  requireSection(ctx, "voiceMemos");
  return (await memos(ctx)).list.map((m) => ({ ...m, name: m.title }));
}

async function findMemo(ctx: ToolCtx, ref: string): Promise<MemoRef> {
  return resolve(await memoList(ctx), ref, "voice memo", "Use voice_memos_list.");
}

async function memoFolders(ctx: ToolCtx): Promise<Named[]> {
  const names = new Set((await memoList(ctx)).map((m) => m.folder).filter((f): f is string => !!f));
  for (const c of await pendingCommands(ctx, "voiceMemos.folder_create")) names.add(String(c.args.name));
  return [...names].map((f) => ({ id: f, name: f }));
}

function memoFolderName(raw: string): string | undefined {
  const f = raw.normalize("NFC").trim();
  if (!f) return undefined;
  if (/[/\\\0\r\n]/.test(f) || f.startsWith(".")) throw new ToolError("A folder is one name: no slashes, not starting with a dot.");
  return f;
}

const memoUpdate: Tool = {
  name: "voice_memo_update",
  title: "Voice Memos: rename / move / favourite",
  description: "Renames a voice memo, moves it to a folder (\"\" = top level) and/or marks it favourite (only if Andrea shared Voice Memos).",
  input: schema({
    memo: { type: "string", maxLength: 200, description: "Memo id or title" }, title: { type: "string", minLength: 1, maxLength: 200 },
    folder: { type: "string", maxLength: 80 }, favorite: { type: "boolean" },
  }, ["memo"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["title", "folder", "favorite"]);
    const m = await findMemo(ctx, a.memo);
    const folder = a.folder !== undefined ? memoFolderName(a.folder) : undefined;
    const out: unknown[] = [];
    if (a.title !== undefined) out.push(await queue(ctx, "voiceMemos.rename", { memoId: m.id, title: a.title }, `Rename voice memo “${m.title}” to “${a.title}”`));
    if (a.folder !== undefined) out.push(await queue(ctx, "voiceMemos.move", { memoId: m.id, folder }, `Move voice memo “${m.title}” to ${folder ?? "the top level"}`));
    if (a.favorite !== undefined) out.push(await queue(ctx, "voiceMemos.favorite", { memoId: m.id, favorite: a.favorite }, `${a.favorite ? "Favourite" : "Unfavourite"} voice memo “${m.title}”`));
    return { queued: out };
  },
};

const memoDelete: Tool = {
  name: "voice_memo_delete",
  title: "Voice Memos: delete",
  description: "Prepares moving a voice memo to Recently Deleted. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ memo: { type: "string", maxLength: 200 } }, ["memo"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const m = await findMemo(ctx, a.memo);
    return pinned(`Move voice memo “${m.title}”${m.recorded_at ? ` (${m.recorded_at.slice(0, 10)})` : ""} to Recently Deleted`, { id: m.id, fp: byName(m) });
  },
  async run(ctx, a) {
    const m = stillThere(await memoList(ctx), a.target, byName, "voice memo");
    return queue(ctx, "voiceMemos.delete", { memoId: m.id }, `Delete voice memo “${m.title}”`);
  },
};

const memoCreateFolder: Tool = {
  name: "voice_memos_create_folder",
  title: "Voice Memos: create a folder",
  description: "Creates a folder in Voice Memos.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "voiceMemos");
    const name = memoFolderName(a.name)!;
    return queue(ctx, "voiceMemos.folder_create", { name }, `Create voice memos folder “${name}”`);
  },
};

const memoRenameFolder: Tool = {
  name: "voice_memos_rename_folder",
  title: "Voice Memos: rename a folder",
  description: "Renames a Voice Memos folder.",
  input: schema({ folder: { type: "string", maxLength: 80 }, new_name: { type: "string", minLength: 1, maxLength: 80 } }, ["folder", "new_name"]),
  kind: "write",
  async run(ctx, a) {
    const f = resolve(await memoFolders(ctx), a.folder, "folder", "Use voice_memos_list to see the folders.");
    const name = memoFolderName(a.new_name)!;
    return queue(ctx, "voiceMemos.folder_rename", { name: f.name, newName: name }, `Rename voice memos folder “${f.name}” to “${name}”`);
  },
};

const memoDeleteFolder: Tool = {
  name: "voice_memos_delete_folder",
  title: "Voice Memos: delete a folder",
  description: "Prepares deleting a Voice Memos folder (as in the app). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ folder: { type: "string", maxLength: 80 } }, ["folder"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const f = resolve(await memoFolders(ctx), a.folder, "folder", "Use voice_memos_list.");
    return pinned(`Delete the voice memos folder “${f.name}”`, { id: f.id, fp: f.name });
  },
  async run(ctx, a) {
    const f = stillThere(await memoFolders(ctx), a.target, byName, "folder");
    return queue(ctx, "voiceMemos.folder_delete", { name: f.name }, `Delete voice memos folder “${f.name}”`);
  },
};

// MARK: Wardrobe

/** An item as the tools name it: `name` is what the app shows (the type, else the old name); `raw` its file. */
interface WItem extends Named { raw: any; oldName?: string }

function itemRef(raw: any, pending?: boolean): WItem {
  const name = displayName(raw);
  const old = typeof raw.name === "string" && raw.name.trim() && raw.name.trim() !== name ? raw.name.trim() : undefined;
  return { id: String(raw.id), name, oldName: old, raw, pending: pending || undefined };
}

/** The items in the backup plus the ones Claude queued (not on the phone yet). */
async function items(ctx: ToolCtx): Promise<WItem[]> {
  requireSection(ctx, "wardrobe");
  const out = (await wardrobeItems(ctx)).filter((i) => typeof i.id === "string").map((i) => itemRef(i));
  for (const c of await pendingCommands(ctx, "wardrobe.item_create")) {
    out.push(itemRef({ ...c.args, id: c.args.itemId }, true));
  }
  return out;
}

/** "T-shirt · Uniqlo · navy": enough to tell same-type items apart. */
function itemLabel(i: WItem): string {
  const colors = Array.isArray(i.raw.colors) ? i.raw.colors.join(", ") : "";
  return [i.name, typeof i.raw.brand === "string" ? i.raw.brand : "", colors].filter(Boolean).join(" · ");
}

/** By id, by the shown name or the old one when only one item has it, else by every word (type, old name, brand, colours). */
function resolveItem(list: WItem[], ref: string): WItem {
  const byId = list.find((i) => i.id.toLowerCase() === ref.toLowerCase());
  if (byId) return byId;
  const exact = list.filter((i) => norm(i.name) === norm(ref) || (i.oldName !== undefined && norm(i.oldName) === norm(ref)));
  if (exact.length === 1) return exact[0];
  const hits = exact.length > 1 ? exact : list.filter((i) => matches(ref, i.name, i.oldName, i.raw.brand, i.raw.colors));
  if (hits.length === 0) throw new ToolError(`No item matching "${ref}". ${itemHint}`);
  if (hits.length > 1) {
    throw new ToolError(`Several items match "${ref}": ${hits.slice(0, 8).map((i) => `${itemLabel(i)} (id ${i.id})`).join(", ")}. Pass the id.`);
  }
  return hits[0];
}

interface LookRef extends Named { itemIds: string[] }

async function looks(ctx: ToolCtx): Promise<LookRef[]> {
  requireSection(ctx, "wardrobe");
  const out: LookRef[] = [];
  for (const k of (await listDocs(ctx, "Wardrobe/Looks")).filter((x) => x.endsWith(".json")).slice(0, 300)) {
    const l = await readDoc<any>(ctx, k);
    if (typeof l?.id === "string" && typeof l.name === "string") {
      out.push({ id: l.id, name: l.name, itemIds: (Array.isArray(l.pieces) ? l.pieces : []).map((p: any) => p?.itemId).filter((x: unknown) => typeof x === "string") });
    }
  }
  for (const c of await pendingCommands(ctx, "wardrobe.look_create")) out.push({ id: String(c.args.lookId), name: String(c.args.name), itemIds: (c.args.itemIds as string[]) ?? [], pending: true });
  return out;
}

const itemHint = "Use wardrobe_items.";
const lookHint = "Use wardrobe_looks.";

const itemFields: Record<string, PropSchema> = {
  category: { type: "string", maxLength: 40, description: `One of ${Object.keys(WARDROBE_TYPES).join(", ")}` },
  type: {
    type: "string", minLength: 1, maxLength: 60,
    description: `What the item is; the app shows it as the item's name. One of the category's types (${typesHelp()}); any other is kept as a custom type. Left out: the type the name mentions, else the category's most used.`,
  },
  name: { type: "string", minLength: 1, maxLength: 100, description: "Optional and not shown (items are shown by type); kept as a note of what Andrea called it" },
  subcategory: { type: "string", maxLength: 60, description: "Older name of type" },
  colors: { type: "array", maxItems: 10, items: { type: "string", maxLength: 30 } },
  seasons: { type: "array", maxItems: 4, items: { type: "string", maxLength: 6, enum: ["spring", "summer", "autumn", "winter"] } },
  brand: { type: "string", maxLength: 60 },
  size: { type: "string", maxLength: 20 },
  price: { type: "number", minimum: 0, maximum: 1_000_000, description: "Needs the amounts permission" },
  currency: { type: "string", maxLength: 3, pattern: "^[A-Z]{3}$" },
  quantity: { type: "integer", minimum: 1, maximum: 99, description: "How many identical pieces the item stands for (default 1); the price is per piece" },
  purchase_date: dateProp("Day it was bought"),
  store: { type: "string", maxLength: 100 },
  notes: { type: "string", maxLength: 2000 },
  tags: { type: "array", maxItems: 20, items: { type: "string", maxLength: 40 } },
};

/**
 * The command's fields. `subcategory` is the type the app stores: checked against the catalogue (its spelling
 * kept), else one the category already uses, else taken as a custom type. A new item without a type gets the
 * one its name mentions or the category's usual one, as the app's editor does; a new category resets the type
 * unless the old one is also one of the new category's.
 */
function itemArgs(ctx: ToolCtx, a: Record<string, any>, all: WItem[], existing?: WItem) {
  if (a.price !== undefined) requireAmounts(ctx, "Setting a price");
  const raws = all.filter((i) => i.id !== existing?.id).map((i) => i.raw);
  const category = a.category ?? existing?.raw.category;
  let type = canonicalType(a.type ?? a.subcategory, category, raws);
  if (!existing) {
    type ??= inferType(a.name, category) ?? defaultType(category, raws);
  } else if (type === undefined && a.category !== undefined && categoryKey(a.category) !== categoryKey(existing.raw.category)) {
    const kept = canonicalType(existing.raw.subcategory, a.category);
    type = kept && (WARDROBE_TYPES[categoryKey(a.category)] ?? []).includes(kept) ? undefined : defaultType(a.category, raws);
  }
  // Older app versions need a name on a new item: the type stands in when none is given.
  const name = a.name ?? (existing ? undefined : type ?? categoryTitle(category));
  return {
    name, category: a.category, subcategory: type, colors: a.colors, seasons: a.seasons, brand: a.brand, size: a.size,
    price: a.price !== undefined ? money(a.price) : undefined, currency: a.currency, quantity: a.quantity, purchaseDay: a.purchase_date, store: a.store, notes: a.notes,
    tags: a.tags,
  };
}

const photoFields: Record<string, PropSchema> = {
  ...photoProps("The item's photo, prepared on the phone as New Item does (subject lifted, colours guessed)"),
  remove_background: { type: "boolean", description: "With a photo: show it with the background removed (on-device Vision; the photo as sent when no subject is found). Default true" },
};

/** The photo part of a wardrobe command: the staged file and whether to show it cut out. */
async function wardrobePhoto(ctx: ToolCtx, a: Record<string, any>, tool: string, ref?: string) {
  if (a.remove_background !== undefined && a.photo_base64 === undefined && a.photo_url === undefined) {
    throw new ToolError("remove_background goes with a photo: give photo_base64 or photo_url too.");
  }
  const photo = await stagePhoto(ctx, a, tool, { section: "wardrobe", ref });
  return photo ? { photo, removeBackground: a.remove_background ?? true } : undefined;
}

const wardrobeAdd: Tool = {
  name: "wardrobe_add_item",
  title: "Wardrobe: add an item",
  description:
    "Adds a piece of clothing to the Wardrobe (only if Andrea shared it) with its details. Give its category and type (the app shows the type as its name). " +
    "Optionally its photo (photo_base64 or photo_url: JPEG, PNG or HEIC, at most 10 MB): the phone prepares it as New Item does, with the background " +
    "removed on the device unless remove_background is false, and guesses the colours when none are given. The photo waits privately for the phone and is deleted once applied.",
  input: schema({ ...itemFields, ...photoFields }, ["category"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    requireSection(ctx, "wardrobe");
    const args = itemArgs(ctx, a, await items(ctx));
    const id = newId();
    const shown = displayName(args);
    const photo = await wardrobePhoto(ctx, a, "wardrobe_add_item", id);
    return releaseStaged(ctx, photo?.photo, () => queue(ctx, "wardrobe.item_create", { itemId: id, ...args, ...photo },
      `Add “${shown}” (${categoryTitle(a.category)}) to the wardrobe${photo ? " with its photo" : ""}`, { item_id: id, type: args.subcategory, photo: photo ? true : undefined }));
  },
};

const wardrobeUpdate: Tool = {
  name: "wardrobe_update_item",
  title: "Wardrobe: edit an item",
  description:
    "Edits a wardrobe item's details, marks it favourite or archives it. A photo (photo_base64 or photo_url: JPEG, PNG or HEIC, at most 10 MB) replaces " +
    "the item's photo, prepared on the phone as New Item does (background removed on the device unless remove_background is false).",
  input: schema({ item: { type: "string", maxLength: 100, description: "Item id, or its type / name (with brand or colour to tell same-type items apart)" }, ...itemFields, favorite: { type: "boolean" }, archived: { type: "boolean" }, ...photoFields }, ["item"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    changed(a, Object.keys(itemFields).concat(["favorite", "archived", "photo_base64", "photo_url"]));
    const all = await items(ctx);
    const it = resolveItem(all, a.item);
    const args = itemArgs(ctx, a, all, it);
    const photo = await wardrobePhoto(ctx, a, "wardrobe_update_item", it.id);
    return releaseStaged(ctx, photo?.photo, async () => {
      const out: unknown[] = [];
      if (Object.values(args).some((v) => v !== undefined)) out.push(await queue(ctx, "wardrobe.item_update", { itemId: it.id, ...args }, `Edit wardrobe item “${it.name}”`));
      if (photo) out.push(await queue(ctx, "wardrobe.item_photo", { itemId: it.id, ...photo }, `Set the photo of wardrobe item “${it.name}”${photo.removeBackground ? "" : " (background kept)"}`));
      if (a.favorite !== undefined) out.push(await queue(ctx, "wardrobe.item_favorite", { itemId: it.id, favorite: a.favorite }, `${a.favorite ? "Favourite" : "Unfavourite"} “${it.name}”`));
      if (a.archived !== undefined) out.push(await queue(ctx, "wardrobe.item_archive", { itemId: it.id, archived: a.archived }, `${a.archived ? "Archive" : "Unarchive"} “${it.name}”`));
      return out.length === 1 ? out[0] : { queued: out };
    });
  },
};

const wardrobeDelete: Tool = {
  name: "wardrobe_delete_item",
  title: "Wardrobe: delete an item",
  description: "Prepares deleting a wardrobe item (with its photo). Returns a pending action; it runs only through confirm_action after Andrea says yes. (wardrobe_update_item archived: true keeps it hidden instead.)",
  input: schema({ item: { type: "string", maxLength: 100 } }, ["item"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const it = resolveItem(await items(ctx), a.item);
    return pinned(`Delete “${it.name}” from the wardrobe`, { id: it.id, fp: byName(it) });
  },
  async run(ctx, a) {
    const it = stillThere(await items(ctx), a.target, byName, "item");
    return queue(ctx, "wardrobe.item_delete", { itemId: it.id }, `Delete wardrobe item “${it.name}”`);
  },
};

const wardrobeLooks: Tool = {
  name: "wardrobe_looks",
  title: "Wardrobe: looks",
  description: "Andrea's saved looks (outfits) with their items (only if he shared Wardrobe).",
  input: schema({ query: { type: "string", maxLength: 100 }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    const names = new Map((await items(ctx)).map((i) => [i.id, i.name]));
    const list = (await looks(ctx)).filter((l) => matches(a.query, l.name));
    return { total: list.length, looks: list.slice(0, a.limit ?? 25).map((l) => ({ id: l.id, name: l.name, items: l.itemIds.map((i) => names.get(i) ?? "(item)"), pending: l.pending })) };
  },
};

const wardrobeCreateLook: Tool = {
  name: "wardrobe_create_look",
  title: "Wardrobe: create a look",
  description: "Saves a look (outfit) from wardrobe items; the app lays the pieces out.",
  input: schema({
    name: { type: "string", minLength: 1, maxLength: 100 }, items: { type: "array", maxItems: 20, items: { type: "string", maxLength: 100 } },
    seasons: itemFields.seasons, notes: { type: "string", maxLength: 2000 }, tags: itemFields.tags,
  }, ["name", "items"]),
  kind: "write",
  async run(ctx, a) {
    if (!a.items.length) throw new ToolError("Give at least one item");
    const pool = await items(ctx);
    const ids = [...new Set(a.items.map((r: string) => resolveItem(pool, r).id))];
    const id = newId();
    return queue(ctx, "wardrobe.look_create", { lookId: id, name: a.name, itemIds: ids, seasons: a.seasons, notes: a.notes, tags: a.tags }, `Create look “${a.name}”`, { look_id: id });
  },
};

const wardrobeUpdateLook: Tool = {
  name: "wardrobe_update_look",
  title: "Wardrobe: favourite a look",
  description: "Marks a look favourite or not.",
  input: schema({ look: { type: "string", maxLength: 100 }, favorite: { type: "boolean" } }, ["look", "favorite"]),
  kind: "write",
  async run(ctx, a) {
    const l = resolve(await looks(ctx), a.look, "look", lookHint);
    return queue(ctx, "wardrobe.look_favorite", { lookId: l.id, favorite: a.favorite }, `${a.favorite ? "Favourite" : "Unfavourite"} look “${l.name}”`);
  },
};

const wardrobeDeleteLook: Tool = {
  name: "wardrobe_delete_look",
  title: "Wardrobe: delete a look",
  description: "Prepares deleting a look (the items stay). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ look: { type: "string", maxLength: 100 } }, ["look"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const l = resolve(await looks(ctx), a.look, "look", lookHint);
    return pinned(`Delete look “${l.name}”`, { id: l.id, fp: byName(l) });
  },
  async run(ctx, a) {
    const l = stillThere(await looks(ctx), a.target, byName, "look");
    return queue(ctx, "wardrobe.look_delete", { lookId: l.id }, `Delete look “${l.name}”`);
  },
};

// MARK: RSS (phone side)

const FEEDS_KEY = "rss/feeds.json";

async function feeds(ctx: ToolCtx): Promise<Named[]> {
  const urls = (await readJSON<string[]>(ctx.env.BACKUP, FEEDS_KEY)) ?? [];
  const inbox = (await readJSON<{ url: string; title?: string }[]>(ctx.env.BACKUP, RSS_INBOX_KEY)) ?? [];
  const title = new Map(inbox.map((f) => [f.url, f.title]));
  return urls.map((u) => ({ id: u, name: title.get(u) ? `${title.get(u)} ${u}` : u }));
}

async function findFeed(ctx: ToolCtx, ref: string): Promise<Named> {
  return resolve(await feeds(ctx), ref, "feed", "Use rss_feeds.");
}

const rssMarkRead: Tool = {
  name: "rss_mark_read",
  title: "RSS: mark read / unread",
  description: "Marks RSS articles read (by their links from rss_latest; read: false marks them unread), or every article of one feed, or all feeds (all: true). Applied on the phone.",
  input: schema({
    links: { type: "array", maxItems: 100, items: { type: "string", maxLength: 1000 } }, read: { type: "boolean" },
    feed: { type: "string", maxLength: 300, description: "Feed URL or title: mark all its articles read" }, all: { type: "boolean", description: "Mark every article read" },
  }),
  kind: "write",
  async run(ctx, a) {
    if (a.links?.length) {
      if (a.links.some((l: string) => !/^https?:\/\//i.test(l))) throw new ToolError("links must be http(s) URLs");
      const read = a.read ?? true;
      return queue(ctx, "rss.set_read", { links: a.links, read }, `Mark ${a.links.length} RSS article${a.links.length === 1 ? "" : "s"} ${read ? "read" : "unread"}`);
    }
    if (a.read === false) throw new ToolError("Marking unread needs links");
    if (a.feed) {
      const f = await findFeed(ctx, a.feed);
      return queue(ctx, "rss.mark_all_read", { feedUrl: f.id }, `Mark every article of ${f.id} read`);
    }
    if (a.all) return queue(ctx, "rss.mark_all_read", {}, "Mark every RSS article read");
    throw new ToolError("Give links, a feed, or all: true");
  },
};

const rssStar: Tool = {
  name: "rss_star",
  title: "RSS: star / unstar",
  description: "Stars an RSS article (by its link from rss_latest) so the phone keeps a copy, or unstars it (starred: false).",
  input: schema({ link: { type: "string", format: "uri", maxLength: 1000 }, starred: { type: "boolean" } }, ["link"]),
  kind: "write",
  async run(ctx, a) {
    const starred = a.starred ?? true;
    return queue(ctx, "rss.star", { link: a.link, starred }, `${starred ? "Star" : "Unstar"} RSS article ${a.link}`);
  },
};

const rssUpdateFeed: Tool = {
  name: "rss_update_feed",
  title: "RSS: rename / move a feed",
  description: "Renames a subscribed feed or moves it to a folder (\"\" = top level).",
  input: schema({ feed: { type: "string", maxLength: 300, description: "Feed URL or title" }, title: { type: "string", minLength: 1, maxLength: 200 }, folder: { type: "string", maxLength: 80 } }, ["feed"]),
  kind: "write",
  async run(ctx, a) {
    changed(a, ["title", "folder"]);
    const f = await findFeed(ctx, a.feed);
    return queue(ctx, "rss.feed_update", { feedUrl: f.id, title: a.title, folder: a.folder }, `Edit RSS feed ${f.id}`);
  },
};

const rssUnsubscribe: Tool = {
  name: "rss_unsubscribe",
  title: "RSS: unsubscribe",
  description: "Prepares removing an RSS feed: the server stops fetching it and the phone removes it from the subscriptions. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ feed: { type: "string", maxLength: 300 } }, ["feed"]),
  kind: "confirm",
  async summarize(ctx, a) {
    const f = await findFeed(ctx, a.feed);
    return pinned(`Unsubscribe from the RSS feed ${f.id}`, { id: f.id, fp: f.id });
  },
  async run(ctx, a) {
    const f = stillThere(await feeds(ctx), a.target, (x) => x.id, "feed");
    const urls = (await readJSON<string[]>(ctx.env.BACKUP, FEEDS_KEY)) ?? [];
    await writeJSON(ctx.env.BACKUP, FEEDS_KEY, urls.filter((u) => u !== f.id));
    const inbox = (await readJSON<{ url: string }[]>(ctx.env.BACKUP, RSS_INBOX_KEY)) ?? [];
    if (inbox.some((x) => x.url === f.id)) await writeJSON(ctx.env.BACKUP, RSS_INBOX_KEY, inbox.filter((x) => x.url !== f.id));
    return queue(ctx, "rss.unsubscribe", { feedUrl: f.id }, `Unsubscribe from ${f.id}`);
  },
};

function rssFolder(raw: string): string {
  const f = raw.normalize("NFC").trim();
  if (!f || /[\r\n\0]/.test(f)) throw new ToolError("Bad folder name");
  return f;
}

const rssCreateFolder: Tool = {
  name: "rss_create_folder",
  title: "RSS: create a folder",
  description: "Creates a folder for RSS feeds on the phone.",
  input: schema({ name: { type: "string", minLength: 1, maxLength: 80 } }, ["name"]),
  kind: "write",
  async run(ctx, a) {
    const name = rssFolder(a.name);
    return queue(ctx, "rss.folder_create", { name }, `Create RSS folder “${name}”`);
  },
};

const rssRenameFolder: Tool = {
  name: "rss_rename_folder",
  title: "RSS: rename a folder",
  description: "Renames an RSS folder on the phone.",
  input: schema({ folder: { type: "string", minLength: 1, maxLength: 80 }, new_name: { type: "string", minLength: 1, maxLength: 80 } }, ["folder", "new_name"]),
  kind: "write",
  async run(ctx, a) {
    const name = rssFolder(a.new_name);
    return queue(ctx, "rss.folder_rename", { name: rssFolder(a.folder), newName: name }, `Rename RSS folder “${a.folder}” to “${name}”`);
  },
};

const rssDeleteFolder: Tool = {
  name: "rss_delete_folder",
  title: "RSS: delete a folder",
  description: "Prepares deleting an RSS folder on the phone (as in the app). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ folder: { type: "string", minLength: 1, maxLength: 80 } }, ["folder"]),
  kind: "confirm",
  async summarize(_ctx, a) {
    // The folders live only on the phone: the exact name is what gets deleted (the phone fails if it is gone).
    const name = rssFolder(a.folder);
    return { summary: `Delete the RSS folder “${name}”`, args: { name } };
  },
  async run(ctx, a) {
    return queue(ctx, "rss.folder_delete", { name: a.name }, `Delete RSS folder “${a.name}”`);
  },
};

// MARK: Finance extras

/** Units and prices keep their precision ("12.5", "0.0031"). */
function dec(v: number): string {
  return String(Math.round(v * 1e8) / 1e8);
}

const financeCorrectBalance: Tool = {
  name: "finance_correct_balance",
  title: "Finance: correct an account balance",
  description: "Sets an account's balance on a day to the real figure (the app's \"Correct Balance\": it records an adjustment, not spending).",
  input: schema({ account: { type: "string", maxLength: 100 }, balance: { type: "number", minimum: -100_000_000, maximum: 100_000_000 }, date: dateProp("Day (default today)") }, ["account", "balance"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const acc = await findAccount(ctx, a.account);
    const day = a.date ?? todayIn(await zoneOf(ctx), ctx.now);
    return queue(ctx, "finance.set_balance", { accountId: acc.id, balance: money(a.balance), day }, `Correct the ${acc.name} balance to ${money(a.balance)} on ${day}`);
  },
};

interface Holding extends Named { raw: any }

async function holdings(ctx: ToolCtx): Promise<Holding[]> {
  const fin = (await readDoc<FinanceFile & { holdings?: any[] }>(ctx, "Finance/finance.json")) ?? {};
  const out: Holding[] = (Array.isArray(fin.holdings) ? fin.holdings : []).filter((h) => typeof h?.id === "string")
    .map((h) => ({ id: h.id, name: `${h.name ?? ""} ${h.ticker ?? ""}`.trim(), raw: h }));
  for (const c of await pendingCommands(ctx, "finance.holding_create")) {
    out.push({ id: String(c.args.holdingId), name: `${c.args.name} ${c.args.ticker ?? ""}`.trim(), pending: true, raw: c.args });
  }
  return out;
}

const holdingFields: Record<string, PropSchema> = {
  name: { type: "string", minLength: 1, maxLength: 100 },
  ticker: { type: "string", maxLength: 20 },
  isin: { type: "string", maxLength: 12, pattern: "^[A-Z]{2}[A-Z0-9]{9}\\d$" },
  units: { type: "number", minimum: 0, maximum: 1_000_000_000 },
  price: { type: "number", minimum: 0, maximum: 100_000_000, description: "Price per unit" },
  currency: { type: "string", maxLength: 3, pattern: "^[A-Z]{3}$" },
  cost_basis: { type: "number", minimum: 0, maximum: 1_000_000_000, description: "Total paid" },
};

function holdingArgs(a: Record<string, any>) {
  return {
    name: a.name, ticker: a.ticker, isin: a.isin, units: a.units !== undefined ? dec(a.units) : undefined, price: a.price !== undefined ? dec(a.price) : undefined,
    currency: a.currency, costBasis: a.cost_basis !== undefined ? money(a.cost_basis) : undefined,
  };
}

const financeHoldings: Tool = {
  name: "finance_holdings",
  title: "Finance: investments",
  description: "Andrea's investment holdings (ETFs, shares) per account: units, last price, value, cost (only with Finance shared and amounts allowed).",
  input: schema({ query: { type: "string", maxLength: 100 } }),
  kind: "read",
  async run(ctx, a) {
    requireFinance(ctx);
    const accs = new Map((await accounts(ctx)).map((x) => [x.id, x.name]));
    const hs = await holdings(ctx);
    const plansByHolding = new Map((await plans(ctx, hs)).map((p) => [p.holdingId.toLowerCase(), p]));
    return {
      holdings: hs.filter((h) => matches(a.query, h.name, h.raw.isin)).map((h) => {
        const units = num(h.raw.units);
        const price = num(h.raw.price);
        const plan = plansByHolding.get(h.id.toLowerCase());
        return {
          id: h.id, name: h.raw.name, ticker: h.raw.ticker || undefined, isin: h.raw.isin || undefined, account: accs.get(h.raw.accountId), units, price,
          value: units !== undefined && price !== undefined ? Math.round(units * price * 100) / 100 : undefined, currency: h.raw.currency,
          cost_basis: num(h.raw.costBasis), price_at: h.raw.priceAt, pending: h.pending || undefined,
          investment_plan: plan ? planInfo(plan, accs) : undefined,
        };
      }),
    };
  },
};

const financeAddHolding: Tool = {
  name: "finance_add_holding",
  title: "Finance: add an investment",
  description: "Adds an ETF or share holding to an investment account.",
  input: schema({ account: { type: "string", maxLength: 100 }, ...holdingFields }, ["account", "name", "units", "currency"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const acc = await findAccount(ctx, a.account);
    const id = newId();
    return queue(ctx, "finance.holding_create", { holdingId: id, accountId: acc.id, ...holdingArgs(a) }, `Add holding “${a.name}” to ${acc.name}`, { holding_id: id });
  },
};

const financeUpdateHolding: Tool = {
  name: "finance_update_holding",
  title: "Finance: edit an investment",
  description: "Edits a holding (by id, name or ticker): units after buying/selling, price, cost, name, ticker, ISIN, currency.",
  input: schema({ holding: { type: "string", maxLength: 100 }, ...holdingFields }, ["holding"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    changed(a, Object.keys(holdingFields));
    const h = resolve(await holdings(ctx), a.holding, "holding", "Use finance_holdings.");
    return queue(ctx, "finance.holding_update", { holdingId: h.id, ...holdingArgs(a) }, `Edit holding “${h.name}”`);
  },
};

const financeDeleteHolding: Tool = {
  name: "finance_delete_holding",
  title: "Finance: delete an investment",
  description: "Prepares deleting a holding. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ holding: { type: "string", maxLength: 100 } }, ["holding"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireFinance(ctx);
    const h = resolve(await holdings(ctx), a.holding, "holding", "Use finance_holdings.");
    return pinned(`Delete the holding “${h.name}”`, { id: h.id, fp: byName(h) });
  },
  async run(ctx, a) {
    requireFinance(ctx);
    const h = stillThere(await holdings(ctx), a.target, byName, "holding");
    return queue(ctx, "finance.holding_delete", { holdingId: h.id }, `Delete holding “${h.name}”`);
  },
};

// MARK: Investment plans (monthly purchases of one holding, executed by the app)

interface Plan extends Named { raw: any; holdingId: string }

async function plans(ctx: ToolCtx, hs?: Holding[]): Promise<Plan[]> {
  const list = hs ?? (await holdings(ctx));
  const nameOf = (id: unknown) => list.find((h) => h.id.toLowerCase() === String(id).toLowerCase())?.name ?? "holding";
  const file = (await readDoc<{ plans?: any[] }>(ctx, "Finance/plans.json")) ?? {};
  const out: Plan[] = (Array.isArray(file.plans) ? file.plans : []).filter((p) => typeof p?.id === "string" && typeof p?.holdingId === "string")
    .map((p) => ({ id: p.id, name: nameOf(p.holdingId), holdingId: p.holdingId, raw: p }));
  for (const c of await pendingCommands(ctx, "finance.plan_create")) {
    out.push({ id: String(c.args.planId), name: nameOf(c.args.holdingId), holdingId: String(c.args.holdingId), pending: true, raw: c.args });
  }
  return out;
}

function planInfo(p: Plan, accs: Map<string, string>) {
  const r = p.raw;
  const executions: any[] = Array.isArray(r.executions) ? r.executions : [];
  const year = new Date().getUTCFullYear().toString();
  const thisYear = executions.filter((e) => String(e?.day ?? "").startsWith(year));
  return {
    id: p.id, amount: num(r.amount), day: r.schedule?.day ?? r.day, from_account: accs.get(r.fromAccountId), fee: num(r.fee) ?? 0,
    start_date: r.startDay, active: r.active !== false, executions: executions.length,
    pending_price: executions.filter((e) => e?.units === undefined || e?.units === null).length,
    bought_this_year: Math.round(thisYear.reduce((s, e) => s + (num(e.amount) ?? 0), 0) * 100) / 100,
    last_execution: executions.length ? executions[executions.length - 1].day : undefined, pending: p.pending || undefined,
  };
}

/** The plan of a holding (by holding id, name or ticker), or a plan id. */
async function findPlan(ctx: ToolCtx, ref: string): Promise<{ plan: Plan; holding: Holding }> {
  const hs = await holdings(ctx);
  const list = await plans(ctx, hs);
  const byId = list.find((p) => p.id.toLowerCase() === ref.toLowerCase());
  const h = byId ? hs.find((x) => x.id.toLowerCase() === byId.holdingId.toLowerCase()) : resolve(hs, ref, "holding", "Use finance_holdings.");
  const plan = byId ?? list.find((p) => p.holdingId.toLowerCase() === h!.id.toLowerCase());
  if (!plan || !h) throw new ToolError(`“${h?.name ?? ref}” has no investment plan. Use finance_add_plan.`);
  return { plan, holding: h };
}

const planFields: Record<string, PropSchema> = {
  from_account: { type: "string", maxLength: 100, description: "Account the direct debit takes the money from (name or id)" },
  amount: { type: "number", minimum: 0.01, maximum: 1_000_000, description: "Debited each month, fee included, in that account's currency" },
  day: { type: "integer", minimum: 1, maximum: 28, description: "Day of the month; a weekend moves it to the Monday after" },
  fee: { type: "number", minimum: 0, maximum: 1_000, description: "Broker fee per execution (default 0)" },
  start_date: dateProp("First day an execution may happen, YYYY-MM-DD (default today; an earlier day catches up past months)"),
  active: { type: "boolean", description: "false pauses the plan" },
};

async function planArgs(ctx: ToolCtx, a: Record<string, any>) {
  const acc = a.from_account !== undefined ? await findAccount(ctx, a.from_account) : undefined;
  return {
    acc,
    args: {
      fromAccountId: acc?.id, amount: a.amount !== undefined ? money(a.amount) : undefined, day: a.day,
      fee: a.fee !== undefined ? money(a.fee) : undefined, startDay: a.start_date, active: a.active,
    },
  };
}

const financeAddPlan: Tool = {
  name: "finance_add_plan",
  title: "Finance: add an investment plan",
  description: "Adds a monthly investment plan (savings plan) to a holding: a fixed amount taken from an account on a day of the month to buy that ETF or share. The app records each execution itself (transfer, units at the day's close, cost), one plan per holding.",
  input: schema({ holding: { type: "string", maxLength: 100, description: "Holding name, ticker or id" }, ...planFields }, ["holding", "from_account", "amount", "day"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    const hs = await holdings(ctx);
    const h = resolve(hs, a.holding, "holding", "Use finance_holdings.");
    if ((await plans(ctx, hs)).some((p) => p.holdingId.toLowerCase() === h.id.toLowerCase())) {
      throw new ToolError(`“${h.name}” already has an investment plan. Use finance_update_plan.`);
    }
    const { acc, args } = await planArgs(ctx, a);
    const id = newId();
    return queue(ctx, "finance.plan_create", { planId: id, holdingId: h.id, ...args },
      `Add investment plan for “${h.name}”: ${money(a.amount)} on day ${a.day} from ${acc!.name}`, { plan_id: id });
  },
};

const financeUpdatePlan: Tool = {
  name: "finance_update_plan",
  title: "Finance: edit an investment plan",
  description: "Edits the investment plan of a holding (by holding name, ticker or id, or the plan id): amount, day, account, fee, start date, or pause/resume with active.",
  input: schema({ holding: { type: "string", maxLength: 100, description: "Holding name, ticker or id, or the plan id" }, ...planFields }, ["holding"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    changed(a, Object.keys(planFields));
    const { plan, holding } = await findPlan(ctx, a.holding);
    const { args } = await planArgs(ctx, a);
    return queue(ctx, "finance.plan_update", { planId: plan.id, ...args }, `Edit the investment plan of “${holding.name}”`);
  },
};

const financeDeletePlan: Tool = {
  name: "finance_delete_plan",
  title: "Finance: delete an investment plan",
  description: "Prepares deleting the investment plan of a holding (what it already bought stays). Returns a pending action; it runs only through confirm_action after Andrea says yes. (finance_update_plan active: false pauses it instead.)",
  input: schema({ holding: { type: "string", maxLength: 100, description: "Holding name, ticker or id, or the plan id" } }, ["holding"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireFinance(ctx);
    const { plan, holding } = await findPlan(ctx, a.holding);
    return pinned(`Delete the investment plan of “${holding.name}”`, { id: plan.id, fp: byName(plan) });
  },
  async run(ctx, a) {
    requireFinance(ctx);
    const p = stillThere(await plans(ctx), a.target, byName, "investment plan");
    return queue(ctx, "finance.plan_delete", { planId: p.id }, `Delete the investment plan of “${p.name}”`);
  },
};

function pauseTool(active: boolean): Tool {
  return {
    name: active ? "finance_resume_plan" : "finance_pause_plan",
    title: active ? "Finance: resume an investment plan" : "Finance: pause an investment plan",
    description: active
      ? "Resumes a paused investment plan (by holding name, ticker or id, or the plan id). The months it was paused are not bought: it starts again from today."
      : "Pauses an investment plan (by holding name, ticker or id, or the plan id): no execution is recorded until it is resumed.",
    input: schema({ holding: { type: "string", maxLength: 100, description: "Holding name, ticker or id, or the plan id" } }, ["holding"]),
    kind: "write",
    async run(ctx, a) {
      requireFinance(ctx);
      const { plan, holding } = await findPlan(ctx, a.holding);
      return queue(ctx, "finance.plan_update", { planId: plan.id, active }, `${active ? "Resume" : "Pause"} the investment plan of “${holding.name}”`);
    },
  };
}

interface Execution extends Named { raw: any; planId: string; holding: string }

async function executions(ctx: ToolCtx, ref?: string): Promise<{ list: Execution[]; holdings: Holding[] }> {
  const hs = await holdings(ctx);
  let list = (await plans(ctx, hs)).filter((p) => !p.pending);
  if (ref) {
    const { plan } = await findPlan(ctx, ref);
    list = list.filter((p) => p.id === plan.id);
  }
  const out: Execution[] = [];
  for (const p of list) {
    for (const e of Array.isArray(p.raw.executions) ? p.raw.executions : []) {
      if (typeof e?.id !== "string") continue;
      out.push({ id: e.id, name: `${p.name} ${e.day}`, planId: p.id, holding: p.name, raw: e });
    }
  }
  return { list: out, holdings: hs };
}

const execFp = (e: Execution) => JSON.stringify([e.raw.day, String(e.raw.amount), String(e.raw.units ?? "")]);

const financePlanExecutions: Tool = {
  name: "finance_plan_executions",
  title: "Finance: investment plan executions",
  description: "The executions the app recorded for investment plans (all, or one holding's): id, day, amount debited, fee, units, price, estimated (true until corrected from the broker's confirmation), pending (no price yet). Use the id with finance_update_plan_execution or finance_delete_plan_execution.",
  input: schema({ holding: { type: "string", maxLength: 100, description: "Holding name, ticker or id, or the plan id (default: every plan)" }, limit: limitProp }),
  kind: "read",
  async run(ctx, a) {
    // Units, prices and amounts: only with Finance shared and amounts allowed, like finance_holdings.
    requireSection(ctx, "finance");
    requireAmounts(ctx, "Reading investment plan executions");
    const { list } = await executions(ctx, a.holding);
    return {
      executions: list.slice().reverse().slice(0, a.limit ?? 50).map((e) => ({
        id: e.id, plan_id: e.planId, holding: e.holding, day: e.raw.day, amount: num(e.raw.amount),
        fee: num(e.raw.fee) ?? 0, units: num(e.raw.units), price: num(e.raw.price), estimated: e.raw.estimated !== false,
        pending: e.raw.units === undefined || e.raw.units === null || undefined,
      })),
    };
  },
};

const execRef = { type: "string" as const, maxLength: 60, description: "Execution id (from finance_plan_executions)" };

function findExecution(list: Execution[], ref: string): Execution {
  const e = list.find((x) => x.id.toLowerCase() === ref.toLowerCase());
  if (!e) throw new ToolError(`No execution with id "${ref}". Use finance_plan_executions to find its id.`);
  return e;
}

const financeUpdatePlanExecution: Tool = {
  name: "finance_update_plan_execution",
  title: "Finance: correct an investment plan execution",
  description: "Corrects one execution with the broker's confirmation: exact units (up to 6 decimals), price per unit, and the amount really debited. The app moves the holding's units, cost basis and the debit transaction by the difference and marks it confirmed.",
  input: schema({
    execution: execRef,
    units: { type: "number", minimum: 0.000001, maximum: 1_000_000_000 },
    price: { type: "number", minimum: 0.0001, maximum: 100_000_000, description: "Price per unit, in the holding's currency" },
    amount: { type: "number", minimum: 0.01, maximum: 1_000_000, description: "Amount debited, fee included" },
  }, ["execution"]),
  kind: "write",
  async run(ctx, a) {
    requireFinance(ctx);
    changed(a, ["units", "price", "amount"]);
    const e = findExecution((await executions(ctx)).list, a.execution);
    if (a.units === undefined && a.price === undefined && (e.raw.units === undefined || e.raw.units === null)) {
      throw new ToolError("This execution has no price yet: give units or price.");
    }
    return queue(ctx, "finance.plan_execution_update", {
      executionId: e.id, planId: e.planId, units: a.units !== undefined ? dec(a.units) : undefined,
      price: a.price !== undefined ? dec(a.price) : undefined, amount: a.amount !== undefined ? money(a.amount) : undefined,
    }, `Correct the investment plan execution ${e.name}`);
  },
};

const financeDeletePlanExecution: Tool = {
  name: "finance_delete_plan_execution",
  title: "Finance: delete an investment plan execution",
  description: "Prepares deleting one execution that did not happen: its units, cost and debit transaction are removed and that month is not recorded again. Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ execution: execRef }, ["execution"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireFinance(ctx);
    const e = findExecution((await executions(ctx)).list, a.execution);
    return pinned(`Delete the investment plan execution ${e.name} (${num(e.raw.amount) ?? e.raw.amount})`, { id: e.id, fp: execFp(e) });
  },
  async run(ctx, a) {
    requireFinance(ctx);
    const e = stillThere((await executions(ctx)).list, a.target, execFp, "execution");
    return queue(ctx, "finance.plan_execution_delete", { executionId: e.id, planId: e.planId }, `Delete the investment plan execution ${e.name}`);
  },
};

// MARK: Recently Deleted (Notes, Voice Memos)

/** Recently Deleted is not in the backup listing: the phone finds the one item with that exact title, or fails. */
const deletedTitle = { type: "string" as const, minLength: 1, maxLength: 200, description: "Exact title of the item in Recently Deleted" };

const notesRestore: Tool = {
  name: "notes_restore",
  title: "Notes: restore from Recently Deleted",
  description: "Brings a note back from Recently Deleted (by its exact title). The phone reports a failure if there is no such note or several.",
  input: schema({ title: deletedTitle }, ["title"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "notes");
    return queue(ctx, "notes.restore", { title: a.title }, `Restore note “${a.title}” from Recently Deleted`);
  },
};

const notesErase: Tool = {
  name: "notes_erase",
  title: "Notes: erase for good",
  description: "Prepares erasing a note from Recently Deleted for good (by exact title; cannot be undone). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ title: deletedTitle }, ["title"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireSection(ctx, "notes");
    return { summary: `Erase the note “${a.title}” from Recently Deleted for good (cannot be undone)`, args: { title: a.title } };
  },
  async run(ctx, a) {
    requireSection(ctx, "notes");
    return queue(ctx, "notes.erase", { title: a.title }, `Erase note “${a.title}”`);
  },
};

const memoDuplicate: Tool = {
  name: "voice_memo_duplicate",
  title: "Voice Memos: duplicate",
  description: "Makes a copy of a voice memo (with its transcript).",
  input: schema({ memo: { type: "string", maxLength: 200 } }, ["memo"]),
  kind: "write",
  async run(ctx, a) {
    const m = await findMemo(ctx, a.memo);
    return queue(ctx, "voiceMemos.duplicate", { memoId: m.id }, `Duplicate voice memo “${m.title}”`);
  },
};

const memoRestore: Tool = {
  name: "voice_memo_restore",
  title: "Voice Memos: restore from Recently Deleted",
  description: "Brings a voice memo back from Recently Deleted (by its exact title). The phone reports a failure if there is no such memo or several.",
  input: schema({ title: deletedTitle }, ["title"]),
  kind: "write",
  async run(ctx, a) {
    requireSection(ctx, "voiceMemos");
    return queue(ctx, "voiceMemos.restore", { title: a.title }, `Restore voice memo “${a.title}” from Recently Deleted`);
  },
};

const memoErase: Tool = {
  name: "voice_memo_erase",
  title: "Voice Memos: erase for good",
  description: "Prepares erasing a voice memo from Recently Deleted for good (by exact title; cannot be undone). Returns a pending action; it runs only through confirm_action after Andrea says yes.",
  input: schema({ title: deletedTitle }, ["title"]),
  kind: "confirm",
  async summarize(ctx, a) {
    requireSection(ctx, "voiceMemos");
    return { summary: `Erase the voice memo “${a.title}” from Recently Deleted for good (cannot be undone)`, args: { title: a.title } };
  },
  async run(ctx, a) {
    requireSection(ctx, "voiceMemos");
    return queue(ctx, "voiceMemos.erase", { title: a.title }, `Erase voice memo “${a.title}”`);
  },
};

export const phoneWriteTools: Tool[] = [
  financeCorrectBalance, financeHoldings, financeAddHolding, financeUpdateHolding, financeDeleteHolding,
  financeAddPlan, financeUpdatePlan, financeDeletePlan, pauseTool(false), pauseTool(true),
  financePlanExecutions, financeUpdatePlanExecution, financeDeletePlanExecution,
  notesRestore, notesErase, memoDuplicate, memoRestore, memoErase,
  financeAddTx, financeUpdateTx, financeDeleteTx, financeAddAccount, financeUpdateAccount, financeDeleteAccount, financeTransfer, financeBudget,
  updateNote, notesAddImage, moveNote, pinNote, deleteNote, notesCreateFolder, notesRenameFolder, notesDeleteFolder,
  memoUpdate, memoDelete, memoCreateFolder, memoRenameFolder, memoDeleteFolder,
  wardrobeAdd, wardrobeUpdate, wardrobeDelete, wardrobeLooks, wardrobeCreateLook, wardrobeUpdateLook, wardrobeDeleteLook,
  rssMarkRead, rssStar, rssUpdateFeed, rssUnsubscribe, rssCreateFolder, rssRenameFolder, rssDeleteFolder,
];
