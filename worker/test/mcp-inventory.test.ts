import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { depreciated, yearsBetween } from "../src/mcp/tools/inventory";
import { STAGED_PREFIX } from "../src/staged-files";
import { fake, installFake } from "./mcp-fake";
import { admin, connect, putBackupFile, rpc, tool } from "./mcp-helpers";
import { JPEG, PNG } from "./images";

/** Life › Inventory: inventory_items reads the backup; add / update / delete queue `inventory.item_*` for the phone. */

installFake();

const HOME = "2b000000-0000-4000-8000-000000000001";
const DESK = "2b000000-0000-4000-8000-000000000002";
const OFFICE = "2b000000-0000-4000-8000-000000000003";
const CHAIR = "2c000000-0000-4000-8000-000000000001";
const LAMP = "2c000000-0000-4000-8000-000000000002";
const CAMERA = "2c000000-0000-4000-8000-000000000003";

let access = "";

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

function b64(b: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < b.length; i += 0x8000) bin += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(bin);
}

async function last() {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

async function staged(): Promise<string[]> {
  return (await env.BACKUP.list({ prefix: STAGED_PREFIX })).objects.map((o) => o.key.slice(STAGED_PREFIX.length));
}

async function share(sections: Record<string, boolean>, financeAmounts = false) {
  expect((await admin("PUT", "/connector/settings", { sections, financeAmounts })).status).toBe(200);
}

async function seed() {
  await putBackupFile("Inventory/inventory.json", JSON.stringify({
    version: 1,
    categories: [
      { id: "furniture", name: "Furniture", depreciates: false, depreciation: { firstYear: 0.1, annual: 0.1, floor: 0.1 } },
      { id: "tech", name: "Tech", depreciates: true, depreciation: { firstYear: 0.25, annual: 0.25, floor: 0.1 } },
      { id: "other", name: "Other", depreciates: false, depreciation: { firstYear: 0.15, annual: 0.15, floor: 0.1 } },
    ],
    places: [{ id: HOME, name: "Home" }, { id: DESK, name: "Desk", parentId: HOME }, { id: OFFICE, name: "Office" }],
    items: [
      { id: CHAIR, name: "Dining chair", category: "furniture", brand: "IKEA", purchasePrice: 80, currency: "EUR", quantity: 4, placeId: HOME, photos: [{ original: "a.jpg" }], includeInNetWorth: true, notes: "oak" },
      { id: LAMP, name: "Desk lamp", category: "furniture", purchasePrice: 30, currency: "EUR", placeId: DESK, photos: [], includeInNetWorth: true,
        currentValue: { amount: 25, currency: "EUR", source: "manual", at: "2026-06-01T10:00:00Z" } },
      { id: CAMERA, name: "Camera", category: "tech", brand: "Fujifilm", model: "X100V", purchasePrice: 1000, currency: "EUR", purchaseDate: "2024-12-25", quantity: 2, placeId: OFFICE, photos: [],
        includeInNetWorth: false, barcode: "4547410423808" },
    ],
  }));
}

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  const old = await staged();
  if (old.length) await env.BACKUP.delete(old.map((id) => STAGED_PREFIX + id));
  await seed();
  access = (await connect()).access_token;
});

describe("inventory sharing", () => {
  it("is off until Andrea shares Inventory", async () => {
    for (const [name, args] of [["inventory_items", {}], ["inventory_add_item", { name: "Lamp" }], ["inventory_update_item", { id: LAMP, notes: "x" }], ["inventory_delete_item", { id: LAMP }]] as const) {
      expect(err(await tool(access, name, args)), name).toMatch(/Inventory is not shared/);
    }
    expect(await readCommands(env.BACKUP)).toEqual([]);
  });
});

describe("inventory_items", () => {
  it("lists objects with place paths and pieces, prices only with amounts", async () => {
    await share({ inventory: true });
    const r = data(await tool(access, "inventory_items", {}));
    expect(r.amounts_shown).toBe(false);
    expect(r.total).toBe(3);
    expect(r.pieces).toBe(7);
    expect(r.by_category).toEqual({ Furniture: 5, Tech: 2 });
    expect(r.items.map((i: any) => i.name)).toEqual(["Camera", "Desk lamp", "Dining chair"]);
    const chair = r.items.find((i: any) => i.id === CHAIR);
    expect(chair).toMatchObject({ category: "Furniture", place: "Home", quantity: 4, photos: 1 });
    expect(r.items.find((i: any) => i.id === LAMP).place).toBe("Home › Desk");
    expect(JSON.stringify(r)).not.toMatch(/purchase_price|value/);
  });

  it("values per piece times the quantity, with the category's depreciation when switched on", async () => {
    await share({ inventory: true }, true);
    const r = data(await tool(access, "inventory_items", {}));
    const chair = r.items.find((i: any) => i.id === CHAIR);
    expect(chair).toMatchObject({ purchase_price: 80, value_each: 80, value: 320, value_basis: "purchase", currency: "EUR" });
    const lamp = r.items.find((i: any) => i.id === LAMP);
    expect(lamp).toMatchObject({ purchase_price: 30, value_each: 25, value: 25, value_basis: "manual", current_value: { amount: 25, source: "manual" } });
    const cam = r.items.find((i: any) => i.id === CAMERA);
    expect(cam.value_basis).toBe("depreciated");
    expect(cam.value).toBeCloseTo(cam.value_each * 2, 2);
    expect(cam.in_net_worth).toBe(false);
    // The camera is left out of net worth: 320 + 25.
    expect(r.value_by_currency).toEqual({ EUR: 345 });
  });

  it("filters by text, place (sub-places included) and category", async () => {
    await share({ inventory: true });
    expect(data(await tool(access, "inventory_items", { query: "x100v" })).items.map((i: any) => i.id)).toEqual([CAMERA]);
    expect(data(await tool(access, "inventory_items", { query: "4547410423808" })).items.map((i: any) => i.id)).toEqual([CAMERA]);
    expect(data(await tool(access, "inventory_items", { place: "Home" })).items.map((i: any) => i.id).sort()).toEqual([CHAIR, LAMP].sort());
    expect(data(await tool(access, "inventory_items", { place: "home > desk" })).items.map((i: any) => i.id)).toEqual([LAMP]);
    expect(data(await tool(access, "inventory_items", { category: "tech" })).items.map((i: any) => i.id)).toEqual([CAMERA]);
    expect(err(await tool(access, "inventory_items", { category: "Spaceships" }))).toMatch(/Categories: Furniture, Tech, Other/);
    expect(err(await tool(access, "inventory_items", { place: "Garage" }))).toMatch(/No place "Garage"/);
  });
});

describe("inventory writes", () => {
  it("adds an object with every field; a price needs the amounts permission", async () => {
    await share({ inventory: true });
    expect(err(await tool(access, "inventory_add_item", { name: "Stool", purchase_price: 20 }))).toMatch(/amounts/);
    const out = data(await tool(access, "inventory_add_item", { name: "Stool", category: "furniture", place: "Home › Kitchen", quantity: 3, barcode: "8001234567890", brand: "IKEA", model: "Frosta", purchase_date: "2026-01-10", notes: "birch" }));
    expect(out.will_do).toBe("Add “Stool” ×3 to the Inventory in Home › Kitchen");
    const c = await last();
    expect(c.type).toBe("inventory.item_create");
    expect(c.args).toEqual({ itemId: out.item_id, name: "Stool", category: "furniture", place: "Home › Kitchen", quantity: 3, barcode: "8001234567890", brand: "IKEA", model: "Frosta", purchaseDay: "2026-01-10", notes: "birch" });
    await share({ inventory: true }, true);
    data(await tool(access, "inventory_add_item", { name: "Bike", purchase_price: 499.999, currency: "CHF" }));
    expect((await last()).args).toMatchObject({ name: "Bike", purchasePrice: "500", currency: "CHF" });
    expect((await last()).args.category).toBeUndefined();
  });

  it("refuses unknown categories, bad quantities and barcodes", async () => {
    await share({ inventory: true });
    expect(err(await tool(access, "inventory_add_item", { name: "X", category: "Spaceships" }))).toMatch(/No category "Spaceships"/);
    expect(err(await tool(access, "inventory_add_item", { name: "X", quantity: 0 }))).toBeTruthy();
    expect(err(await tool(access, "inventory_add_item", { name: "X", quantity: 100 }))).toBeTruthy();
    expect(err(await tool(access, "inventory_add_item", { name: "X", barcode: "<script>" }))).toBeTruthy();
    expect(err(await tool(access, "inventory_add_item", {}))).toMatch(/name/);
    expect(await readCommands(env.BACKUP)).toEqual([]);
  });

  it("edits by id or name, and lists the candidates when several match", async () => {
    await share({ inventory: true });
    data(await tool(access, "inventory_update_item", { id: "dining chair", quantity: 6, place: "" }));
    expect(await last()).toMatchObject({ type: "inventory.item_update", args: { itemId: CHAIR, quantity: 6, place: "" }, summary: "Edit object “Dining chair”" });
    data(await tool(access, "inventory_update_item", { id: CAMERA, barcode: "" }));
    expect((await last()).args).toEqual({ itemId: CAMERA, barcode: "" });
    expect(err(await tool(access, "inventory_update_item", { id: CHAIR }))).toMatch(/Nothing to change/);
    expect(err(await tool(access, "inventory_update_item", { id: "sofa", notes: "x" }))).toMatch(/No object matching "sofa"/);
    // A queued object can be edited before the phone applied it.
    const out = data(await tool(access, "inventory_add_item", { name: "Desk organiser" }));
    expect(err(await tool(access, "inventory_update_item", { id: "desk", notes: "x" }))).toMatch(/Several objects match "desk".*Desk lamp.*Desk organiser/);
    data(await tool(access, "inventory_update_item", { id: "desk organiser", quantity: 2 }));
    expect((await last()).args).toEqual({ itemId: out.item_id, quantity: 2 });
  });

  it("deletes only through confirm_action, and only the confirmed object", async () => {
    await share({ inventory: true });
    const p = data(await tool(access, "inventory_delete_item", { id: "Dining chair" }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toContain("Delete “Dining chair” (×4) from the Inventory with its photo");
    expect(await readCommands(env.BACKUP)).toEqual([]);
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect(await last()).toMatchObject({ type: "inventory.item_delete", args: { itemId: CHAIR } });

    const q = data(await tool(access, "inventory_delete_item", { id: LAMP }));
    await putBackupFile("Inventory/inventory.json", JSON.stringify({ items: [{ id: LAMP, name: "Reading lamp" }] }));
    expect(err(await tool(access, "confirm_action", { action_id: q.action_id }))).toMatch(/changed or no longer exists/);
  });
});

describe("inventory photos", () => {
  it("add stages the photo for the create command", async () => {
    await share({ inventory: true });
    const out = data(await tool(access, "inventory_add_item", { name: "Speaker", photo_base64: b64(JPEG) }));
    expect(out.photo).toBe(true);
    const c = await last();
    expect(c.summary).toBe("Add “Speaker” to the Inventory with its photo");
    expect(c.args).toMatchObject({ itemId: out.item_id, name: "Speaker", photo: { mime: "image/jpeg", bytes: JPEG.byteLength } });
    const obj = await env.BACKUP.head(STAGED_PREFIX + (c.args.photo as any).fileId);
    expect(obj!.customMetadata).toMatchObject({ section: "inventory", ref: out.item_id });
  });

  it("update queues the details, then the photo (from an address)", async () => {
    await share({ inventory: true });
    fake.routes = (c) => (c.url === "https://img.test/lamp.png" ? new Response(PNG) : undefined);
    const out = data(await tool(access, "inventory_update_item", { id: LAMP, notes: "LED", photo_url: "https://img.test/lamp.png" }));
    expect(out.queued).toHaveLength(2);
    const list = await readCommands(env.BACKUP);
    expect(list.map((c) => c.type)).toEqual(["inventory.item_update", "inventory.item_photo"]);
    expect(list[1].args).toMatchObject({ itemId: LAMP, photo: { mime: "image/png" } });
    expect(list[1].summary).toBe("Add a photo to object “Desk lamp”");
    const only = data(await tool(access, "inventory_update_item", { id: CHAIR, photo_base64: b64(JPEG) }));
    expect(only.will_do).toBe("Add a photo to object “Dining chair”");
  });

  it("remove_photo deletes one photo, named by its file, chosen with photo_index when there are several", async () => {
    await share({ inventory: true });
    // One photo: no index needed.
    const one = data(await tool(access, "inventory_update_item", { id: CHAIR, remove_photo: true }));
    expect(one.will_do).toBe("Remove photo 1 of 1 from object “Dining chair”");
    expect(await last()).toMatchObject({ type: "inventory.item_photo_remove", args: { itemId: CHAIR, photoName: "a.jpg" } });
    // Several: each one by its position.
    await putBackupFile("Inventory/inventory.json", JSON.stringify({ items: [{ id: LAMP, name: "Desk lamp", photos: [{ original: "l1.jpg", cutout: "l1.png" }, { original: "l2.jpg" }, { original: "l3.jpg" }] }] }));
    expect(err(await tool(access, "inventory_update_item", { id: LAMP, remove_photo: true }))).toMatch(/has 3 photos: give photo_index/);
    for (const [index, name] of [[1, "l1.jpg"], [2, "l2.jpg"], [3, "l3.jpg"]] as const) {
      data(await tool(access, "inventory_update_item", { id: LAMP, remove_photo: true, photo_index: index }));
      expect((await last()).args).toEqual({ itemId: LAMP, photoName: name });
    }
    expect(err(await tool(access, "inventory_update_item", { id: LAMP, remove_photo: true, photo_index: 4 }))).toMatch(/photo_index 4 is not one of them/);
    expect(err(await tool(access, "inventory_update_item", { id: LAMP, photo_index: 1 }))).toMatch(/goes with remove_photo/);
    expect(err(await tool(access, "inventory_update_item", { id: LAMP, remove_photo: false }))).toMatch(/Nothing to change/);
    // Removal and a new photo in one call: the removal is queued first.
    const before = (await readCommands(env.BACKUP)).length;
    data(await tool(access, "inventory_update_item", { id: LAMP, remove_photo: true, photo_index: 2, photo_base64: b64(JPEG) }));
    const list = (await readCommands(env.BACKUP)).slice(before);
    expect(list.map((c) => c.type)).toEqual(["inventory.item_photo_remove", "inventory.item_photo"]);
    // No photo at all.
    await putBackupFile("Inventory/inventory.json", JSON.stringify({ items: [{ id: CAMERA, name: "Camera", photos: [] }] }));
    expect(err(await tool(access, "inventory_update_item", { id: CAMERA, remove_photo: true }))).toMatch(/has no photo to remove/);
  });

  it("refuses other images and stages nothing for an unknown object", async () => {
    await share({ inventory: true });
    const gif = new TextEncoder().encode("GIF89a........");
    expect(err(await tool(access, "inventory_add_item", { name: "X", photo_base64: b64(gif) }))).toMatch(/not a JPEG, PNG or HEIC image \(it is GIF\)/);
    expect(err(await tool(access, "inventory_update_item", { id: "sofa", photo_base64: b64(JPEG) }))).toMatch(/No object/);
    expect(err(await tool(access, "inventory_add_item", { name: "X", category: "nope", photo_base64: b64(JPEG) }))).toMatch(/No category/);
    expect(await readCommands(env.BACKUP)).toEqual([]);
    expect(await staged()).toEqual([]);
  });

  it("are large-input tools with the photo parameters", async () => {
    const tools = ((await (await rpc(access, "tools/list")).json()) as any).result.tools as any[];
    for (const name of ["inventory_add_item", "inventory_update_item"]) {
      const t = tools.find((x) => x.name === name);
      expect(Object.keys(t.inputSchema.properties)).toEqual(expect.arrayContaining(["photo_base64", "photo_url", "quantity", "barcode", "place"]));
      expect(t.description).toMatch(/JPEG, PNG or HEIC/);
    }
    expect(tools.find((x) => x.name === "inventory_delete_item")).toBeTruthy();
    expect(tools.find((x) => x.name === "inventory_items")).toBeTruthy();
  });
});

describe("inventory depreciation", () => {
  it("counts years by anniversary and applies the floor, as the app", () => {
    expect(yearsBetween("2024-12-25", "2026-12-25")).toBe(2);
    expect(yearsBetween("2026-12-25", "2026-12-01")).toBe(0);
    expect(depreciated(1000, { firstYear: 0.25, annual: 0.25, floor: 0.1 }, 2)).toBe(562.5);
    expect(depreciated(100, { firstYear: 0.25, annual: 0.25, floor: 0.1 }, 50)).toBe(10);
    expect(depreciated(100, { firstYear: 0, annual: 0, floor: 1 }, 10)).toBe(100);
  });
});
