import { describe, expect, it } from "vitest";
import { saveFileName, uniqueSaveFileName } from "../src/mcp/tools/games";
import { crc32, isZip, storedZip } from "../src/stored-zip";
import { readStoredZip } from "./zip-read";

describe("Stored ZIP (StoredZip.write in TypeScript)", () => {
  it("computes the standard CRC-32", () => {
    expect(crc32(new TextEncoder().encode("123456789"))).toBe(0xcbf43926);
    expect(crc32(new Uint8Array(0))).toBe(0);
  });

  it("writes stored entries with UTF-8 names that read back intact", () => {
    const a = new TextEncoder().encode("save data");
    const b = new Uint8Array([0, 1, 2, 255]);
    const zip = storedZip([{ name: "Pokémon Smeraldo.sav", data: a }, { name: "dir/b.srm", data: b }]);
    expect(isZip(zip)).toBe(true);
    const entries = readStoredZip(zip);
    expect(entries.map((e) => e.name)).toEqual(["Pokémon Smeraldo.sav", "dir/b.srm"]);
    expect([...entries[0].data]).toEqual([...a]);
    expect([...entries[1].data]).toEqual([...b]);
    expect(entries.every((e) => e.flags === 0x0800 && e.date === 0x21)).toBe(true);
    // local headers + central directory + end record, nothing else
    const n1 = new TextEncoder().encode("Pokémon Smeraldo.sav").length;
    expect(zip.length).toBe(30 + n1 + a.length + 30 + 9 + b.length + 46 + n1 + 46 + 9 + 22);
  });

  it("recognises ZIPs by their signature, the empty archive included", () => {
    expect(isZip(storedZip([]))).toBe(true);
    expect(storedZip([]).length).toBe(22);
    expect(isZip(new Uint8Array([0x50, 0x4b, 3, 4, 0]))).toBe(true);
    expect(isZip(new Uint8Array([0x50, 0x4b, 7, 8]))).toBe(false);
    expect(isZip(new TextEncoder().encode("PK"))).toBe(false);
    expect(isZip(new TextEncoder().encode("SRAM...."))).toBe(false);
  });
});

describe("Save file names (SaveFileName in TypeScript)", () => {
  it("builds title (platform).zip like the web and the PC sync", () => {
    expect(saveFileName("Zelda: Breath of the Wild", "Switch")).toBe("Zelda - Breath of the Wild (Switch).zip");
    expect(saveFileName("A  :  B", "")).toBe("A - B.zip");
    expect(saveFileName("AC/DC \\\\ Live*?\"<>|", "PS1.")).toBe("AC-DC - Live (PS1).zip");
    expect(saveFileName("   ", "PC")).toBe("Salvataggio (PC).zip");
    expect(saveFileName("Game...", "")).toBe("Game.zip");
    const long = "The Legend of Heroes Trails in the Sky the 3rd Evolution Special Edition Deluxe Remaster";
    expect(saveFileName(long, "")).toBe("The Legend of Heroes Trails in the Sky the 3rd Evolution Special Edition.zip");
  });

  it("adds the game id when another game already uses the name", () => {
    expect(uniqueSaveFileName("Hades", "Switch", "g1-xyz-123", new Set())).toBe("Hades (Switch).zip");
    expect(uniqueSaveFileName("Hades", "Switch", "g1-xyz-123", new Set(["Hades (Switch).zip"]))).toBe("Hades (Switch) [g1xyz1].zip");
    expect(uniqueSaveFileName("Hades", "", "---", new Set(["Hades.zip"]))).toBe("Hades [2].zip");
  });
});
