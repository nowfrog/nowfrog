import { ToolError, type Tool } from "../server";
import { schema } from "../validate";
import { callService } from "./backend";
import { inputPhoto, photoProps, sizeText, type PhotoKind } from "./file-input";
import { findShow, listsOf, tvDoc } from "./library";

/**
 * Screenshots of films (NowMovies) and shows (TVfrog), uploaded by the Worker straight to Andrea's backends with the
 * app's own requests (NowMoviesAPI.upload, TVfrogAPI.uploadScreenshot). Both are public files on those sites
 * (unguessable names), like the ones the app adds.
 */

const UPLOAD_TIMEOUT_MS = 60_000;

// MARK: Movies

/** MoviesPhotoPrep keeps PNG and JPEG as they are and converts anything else to JPEG, which the Worker cannot do. */
const MOVIE_KINDS: readonly PhotoKind[] = ["jpeg", "png"];

const moviesAddScreenshot: Tool = {
  name: "movies_add_screenshot",
  title: "Movies: add a screenshot",
  description:
    "Adds a screenshot (a photo) to a film in NowMovies, like the app's Screenshots section: its content (photo_base64) or its " +
    "http(s) address (photo_url), JPEG or PNG, at most 10 MB (convert HEIC and others to JPEG first). The film must be in at least " +
    "one list (movies_list). It shows in the app and on the NowMovies site; the same image twice is kept once. Additive: nothing is replaced.",
  input: schema({
    tmdb_id: { type: "integer", minimum: 1, maximum: 100_000_000, description: "TMDB id (from movies_list)" },
    ...photoProps("The screenshot", MOVIE_KINDS),
  }, ["tmdb_id"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const p = await inputPhoto(ctx, a, "movies_add_screenshot", { kinds: MOVIE_KINDS });
    // MoviesPhotoPrep's name, "IMG_<seconds>_<n>.<ext>": the server adds its own unique prefix.
    const name = `IMG_${Math.floor(ctx.now.getTime() / 1000)}_1.${p.type.ext}`;
    const form = new FormData();
    form.append("tmdb_id", String(a.tmdb_id));
    form.append("screenshots[]", new Blob([p.bytes], { type: p.type.mime }), name);
    const r = await callService<any>(ctx, "nowmovies", "admin/api.php", {
      method: "POST", query: { action: "upload_screenshots" }, form, timeoutMs: UPLOAD_TIMEOUT_MS,
    });
    const path = Array.isArray(r?.uploaded) && typeof r.uploaded[0] === "string" ? r.uploaded[0] : undefined;
    if (!path) throw new ToolError("NowMovies did not confirm the upload.");
    return {
      tmdb_id: a.tmdb_id, screenshot: path, bytes: p.bytes.byteLength, size: sizeText(p.bytes.byteLength),
      screenshots: Array.isArray(r?.screenshots) ? r.screenshots.length : undefined,
    };
  },
};

// MARK: TV

/** TVScreenshotEncoder always sends a JPEG ("shot.jpg"); the Worker cannot convert or downscale, so only JPEG goes. */
const TV_KINDS: readonly PhotoKind[] = ["jpeg"];

const tvAddScreenshot: Tool = {
  name: "tv_add_screenshot",
  title: "TV: add a screenshot",
  description:
    "Adds a screenshot (a memorable moment) to a show in TVfrog, like the app's Screenshots section: its content (photo_base64) or " +
    "its http(s) address (photo_url), JPEG only, at most 10 MB (convert PNG, HEIC and others to JPEG first; it is stored as it is, " +
    "not downscaled like the app does). The show must be in the library and in the Seen list, where the app shows screenshots. Additive.",
  input: schema({
    show: { type: "string", minLength: 1, maxLength: 100, description: "Show name or id (from tv_library)" },
    ...photoProps("The screenshot", TV_KINDS),
  }, ["show"]),
  kind: "write",
  largeInput: true,
  async run(ctx, a) {
    const doc = await tvDoc(ctx);
    const key = findShow(doc, a.show);
    const name = doc.showData?.[key]?.name ?? key;
    if (!listsOf(doc, key).includes("Seen")) {
      throw new ToolError(`"${name}" is not in Seen: the app keeps screenshots only for shows in Seen. Add it there first (tv_add_to_list).`);
    }
    const p = await inputPhoto(ctx, a, "tv_add_screenshot", { kinds: TV_KINDS });
    const form = new FormData();
    form.append("show", key);
    form.append("file", new Blob([p.bytes], { type: "image/jpeg" }), "shot.jpg");
    const r = await callService<any>(ctx, "tvfrog", "admin/api/screenshots.php", { method: "POST", form, timeoutMs: UPLOAD_TIMEOUT_MS });
    if (r?.success !== true || typeof r?.file !== "string" || !r.file) {
      throw new ToolError(`TVfrog did not save the screenshot${typeof r?.message === "string" ? `: ${r.message.slice(0, 200)}` : ""}.`);
    }
    return { show: name, id: key, screenshot: r.file, bytes: p.bytes.byteLength, size: sizeText(p.bytes.byteLength) };
  },
};

export const libraryPhotoTools: Tool[] = [moviesAddScreenshot, tvAddScreenshot];
