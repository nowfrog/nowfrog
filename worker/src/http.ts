/**
 * Reads a response body from an untrusted server with a hard size cap: refuses at once when Content-Length is over
 * the cap, otherwise counts bytes while streaming and cancels the stream as soon as it passes the cap. A huge or
 * endless body therefore never sits in the Worker's memory.
 */
export async function readCapped(r: Response, max: number): Promise<Uint8Array> {
  const declared = Number(r.headers.get("Content-Length") ?? "");
  if (Number.isFinite(declared) && declared > max) {
    await r.body?.cancel().catch(() => {});
    throw new Error("Body too large");
  }
  if (!r.body) return new Uint8Array(0);
  const reader = r.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      await reader.cancel().catch(() => {});
      throw new Error("Body too large");
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.byteLength;
  }
  return out;
}

export async function readCappedText(r: Response, max: number): Promise<string> {
  return new TextDecoder().decode(await readCapped(r, max));
}
