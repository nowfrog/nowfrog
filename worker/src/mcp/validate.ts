/** A small JSON Schema subset for tool inputs: objects of strings, integers, numbers, booleans, enums, string arrays. */

export interface PropSchema {
  type: "string" | "integer" | "number" | "boolean" | "array";
  description?: string;
  enum?: string[];
  minLength?: number;
  maxLength?: number;
  minimum?: number;
  maximum?: number;
  pattern?: string;
  format?: "uri" | "date";
  items?: { type: "string"; maxLength?: number; enum?: string[] } | { type: "integer"; minimum?: number; maximum?: number };
  maxItems?: number;
}

export interface ObjectSchema {
  type: "object";
  properties: Record<string, PropSchema>;
  required?: string[];
  additionalProperties: false;
}

export function schema(properties: Record<string, PropSchema>, required: string[] = []): ObjectSchema {
  return { type: "object", properties, required, additionalProperties: false };
}

/** Returns the cleaned arguments (strings trimmed) or an error message for Claude. */
export function validate(s: ObjectSchema, raw: unknown): { ok: true; value: Record<string, unknown> } | { ok: false; error: string } {
  const args = raw === undefined || raw === null ? {} : raw;
  if (typeof args !== "object" || Array.isArray(args)) return { ok: false, error: "Arguments must be an object" };
  const out: Record<string, unknown> = {};
  for (const k of Object.keys(args)) if (!(k in s.properties)) return { ok: false, error: `Unknown argument "${k}"` };
  for (const k of s.required ?? []) {
    const v = (args as Record<string, unknown>)[k];
    if (v === undefined || v === null || v === "") return { ok: false, error: `Missing argument "${k}"` };
  }
  for (const [k, p] of Object.entries(s.properties)) {
    let v = (args as Record<string, unknown>)[k];
    if (v === undefined || v === null) continue;
    switch (p.type) {
      case "string": {
        if (typeof v !== "string") return { ok: false, error: `"${k}" must be a string` };
        v = v.trim();
        const str = v as string;
        if (p.minLength !== undefined && str.length < p.minLength) return { ok: false, error: `"${k}" is too short` };
        if (str.length > (p.maxLength ?? 500)) return { ok: false, error: `"${k}" is too long (max ${p.maxLength ?? 500})` };
        if (p.enum && !p.enum.includes(str)) return { ok: false, error: `"${k}" must be one of: ${p.enum.join(", ")}` };
        if (p.pattern && !new RegExp(p.pattern).test(str)) return { ok: false, error: `"${k}" has the wrong format` };
        if (p.format === "date" && !/^\d{4}-\d{2}-\d{2}$/.test(str)) return { ok: false, error: `"${k}" must be a date YYYY-MM-DD` };
        if (p.format === "uri") {
          try {
            const u = new URL(str);
            if (u.protocol !== "https:" && u.protocol !== "http:") throw new Error();
          } catch {
            return { ok: false, error: `"${k}" must be an http(s) URL` };
          }
        }
        break;
      }
      case "integer":
      case "number": {
        if (typeof v !== "number" || !Number.isFinite(v)) return { ok: false, error: `"${k}" must be a number` };
        if (p.type === "integer" && !Number.isInteger(v)) return { ok: false, error: `"${k}" must be a whole number` };
        if (p.minimum !== undefined && v < p.minimum) return { ok: false, error: `"${k}" must be at least ${p.minimum}` };
        if (p.maximum !== undefined && v > p.maximum) return { ok: false, error: `"${k}" must be at most ${p.maximum}` };
        break;
      }
      case "boolean":
        if (typeof v !== "boolean") return { ok: false, error: `"${k}" must be true or false` };
        break;
      case "array": {
        if (!Array.isArray(v)) return { ok: false, error: `"${k}" must be a list` };
        if (v.length > (p.maxItems ?? 20)) return { ok: false, error: `"${k}" has too many items` };
        if (p.items?.type === "integer") {
          const it = p.items;
          if (v.some((x) => typeof x !== "number" || !Number.isInteger(x) || (it.minimum !== undefined && x < it.minimum) || (it.maximum !== undefined && x > it.maximum))) {
            return { ok: false, error: `"${k}" must be a list of whole numbers${it.minimum !== undefined ? ` from ${it.minimum}` : ""}${it.maximum !== undefined ? ` to ${it.maximum}` : ""}` };
          }
          break;
        }
        const strItems = p.items;
        const max = strItems?.maxLength ?? 200;
        if (v.some((x) => typeof x !== "string" || x.length > max)) return { ok: false, error: `"${k}" must be a list of short strings` };
        v = (v as string[]).map((x) => x.trim()).filter(Boolean);
        if (strItems?.enum && (v as string[]).some((x) => !strItems.enum!.includes(x))) return { ok: false, error: `"${k}" items must be among: ${strItems.enum.join(", ")}` };
        break;
      }
    }
    out[k] = v;
  }
  return { ok: true, value: out };
}

/** Shrinks a result until its JSON fits `max` bytes, halving the longest list each time; marks it truncated. */
export function capResult(data: unknown, max: number): { text: string; truncated: boolean } {
  let text = JSON.stringify(data);
  if (text.length <= max) return { text, truncated: false };
  const copy = JSON.parse(text) as unknown;
  for (let i = 0; i < 40 && text.length > max; i++) {
    const arr = longestArray(copy);
    if (!arr || arr.length <= 1) break;
    arr.length = Math.floor(arr.length / 2);
    if (copy && typeof copy === "object" && !Array.isArray(copy)) (copy as Record<string, unknown>).truncated = true;
    text = JSON.stringify(copy);
  }
  if (text.length > max) text = JSON.stringify({ truncated: true, note: "Result too large; ask for fewer items.", preview: text.slice(0, max - 200) });
  return { text, truncated: true };
}

function longestArray(v: unknown, depth = 0): unknown[] | null {
  if (depth > 3 || !v || typeof v !== "object") return null;
  let best: unknown[] | null = Array.isArray(v) ? v : null;
  for (const child of Array.isArray(v) ? [] : Object.values(v)) {
    const a = longestArray(child, depth + 1);
    if (a && (!best || JSON.stringify(a).length > JSON.stringify(best).length)) best = a;
  }
  return best;
}
