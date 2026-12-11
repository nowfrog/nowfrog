import { addToInbox } from "../../saved";
import { ToolError, type Tool } from "../server";
import { schema } from "../validate";

/** Library › Saved: Claude can add a link; the phone downloads the page, video or post the next time nowfrog opens. */
const saveLink: Tool = {
  name: "save_link",
  title: "Saved: keep a link",
  description:
    "Saves a web page, YouTube video, Instagram/TikTok/X/Reddit post or file link to Andrea's nowfrog Library › Saved. " +
    "The iPhone downloads it for offline reading or viewing the next time nowfrog opens. Additive: nothing is published or deleted.",
  input: schema({
    url: { type: "string", format: "uri", maxLength: 2000, description: "http(s) address" },
    title: { type: "string", maxLength: 300 },
    tags: { type: "array", items: { type: "string", maxLength: 40 }, maxItems: 10 },
    note: { type: "string", maxLength: 500 },
  }, ["url"]),
  kind: "write",
  async run(ctx, a) {
    let url: URL;
    try {
      url = new URL(String(a.url).trim());
    } catch {
      throw new ToolError("Not a valid address");
    }
    if (url.protocol !== "https:" && url.protocol !== "http:") throw new ToolError("Only http and https links can be saved");
    url.hash = "";
    const tags = Array.isArray(a.tags) ? [...new Set((a.tags as string[]).map((t) => t.trim()).filter(Boolean))] : undefined;
    const r = await addToInbox(ctx.env.BACKUP, {
      url: url.toString(),
      title: typeof a.title === "string" && a.title.trim() ? a.title.trim() : undefined,
      tags: tags?.length ? tags : undefined,
      note: typeof a.note === "string" && a.note.trim() ? a.note.trim() : undefined,
      addedAt: ctx.now.toISOString(),
    });
    if (!r.added && r.waiting >= 500) throw new ToolError("Too many links are waiting for the phone; open nowfrog first");
    return {
      url: url.toString(),
      already_waiting: !r.added,
      note: "Saved. The iPhone downloads it into Library › Saved the next time nowfrog opens.",
    };
  },
};

export const savedTools: Tool[] = [saveLink];
