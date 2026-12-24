import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { splitRef } from "../src/mcp/tools/music";
import { parseSearch } from "../src/mcp/tools/music-search";
import { admin, connect, putBackupFile, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json } from "./mcp-fake";

installFake();

const BOHEMIAN = "fJ9rUzIMcZQ";
const RADIO = "azdwsXLmrHE";
const SEARCHED = "BSTsnWoslP4";
const QUEEN = "UCiMhD4jzUqG-IgPzUmmytRQ";
const OPERA = "MPREb_eEpQf8QskKl";

const library = {
  format: "spotifrog-backup", version: 1, createdAt: "2026-12-20T10:00:00.000Z",
  tracks: [
    { id: BOHEMIAN, title: "Bohemian Rhapsody", artists: ["Queen"], album: "A Night at the Opera", durationSec: 355, updatedAt: 1 },
    { id: RADIO, title: "Radio Ga Ga", artists: ["Queen"], durationSec: 348, updatedAt: 1 },
  ],
  liked: [{ trackId: BOHEMIAN, likedAt: 2 }, { trackId: RADIO, likedAt: 1 }],
  playlists: [{ id: 3, name: "Road trip", createdAt: 1, updatedAt: 5, tracks: [{ trackId: RADIO, addedAt: 1 }, { trackId: BOHEMIAN, addedAt: 2 }] }],
  followedArtists: [{ id: QUEEN, name: "Queen", followedAt: 1 }],
  savedAlbums: [{ id: OPERA, title: "A Night at the Opera", artists: ["Queen"], savedAt: 1, year: "1975" }],
  plays: [], dislikes: [], settings: {},
};

const run = (text: string, browseId?: string, pageType?: string, videoId?: string) => ({
  text,
  navigationEndpoint: browseId ? { browseEndpoint: { browseId, browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType } } } }
    : videoId ? { watchEndpoint: { videoId } } : undefined,
});
const col = (...runs: unknown[]) => ({ musicResponsiveListItemFlexColumnRenderer: { text: { runs } } });
const thumb = { musicThumbnailRenderer: { thumbnail: { thumbnails: [{ url: "https://i.test/s.jpg", width: 60 }, { url: "https://i.test/l.jpg", width: 544 }] } } };
const shelf = (items: unknown[]) => ({
  contents: { tabbedSearchResultsRenderer: { tabs: [{ tabRenderer: { content: { sectionListRenderer: { contents: [{ itemSectionRenderer: {} }, { musicShelfRenderer: { contents: items.map((i) => ({ musicResponsiveListItemRenderer: i })) } }] } } } }] } },
});

const songsAnswer = shelf([
  {
    thumbnail: thumb, playlistItemData: { videoId: SEARCHED },
    flexColumns: [col(run("Bohemian Rhapsody (Live)", undefined, undefined, SEARCHED)),
      col(run("Queen", QUEEN, "MUSIC_PAGE_TYPE_ARTIST"), run(" • "), run("Live Killers", "MPREb_live0001", "MUSIC_PAGE_TYPE_ALBUM"), run(" • "), run("5:55")), col(run("2.7B plays"))],
  },
  { flexColumns: [col(run("Video without id"))] },
]);
const albumsAnswer = shelf([{
  thumbnail: thumb, navigationEndpoint: { browseEndpoint: { browseId: "MPREb_jazz00001" } },
  flexColumns: [col(run("Jazz")), col(run("Album"), run(" • "), run("Queen", QUEEN, "MUSIC_PAGE_TYPE_ARTIST"), run(" • "), run("1978"))],
}]);
const artistsAnswer = shelf([{
  thumbnail: thumb, navigationEndpoint: { browseEndpoint: { browseId: "UCxxxxxxxxxxxxxxxxxxxxx1" } },
  flexColumns: [col(run("Freddie Mercury")), col(run("Artist"), run(" • "), run("10M monthly audience"))],
}]);

let access = "";

async function share(sections: Record<string, boolean>) {
  expect((await admin("PUT", "/connector/settings", { sections })).status).toBe(200);
}

async function last(): Promise<{ type: string; summary: string; args: any }> {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

function youtube() {
  fake.routes = (c) => {
    if (!c.url.startsWith("https://music.youtube.com/youtubei/v1/search")) return undefined;
    const p = c.body?.params as string;
    return json(p.startsWith("EgWKAQIIAW") ? songsAnswer : p.startsWith("EgWKAQIYAW") ? albumsAnswer : artistsAnswer);
  };
}

beforeEach(async () => {
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  await env.BACKUP.delete("mcp/music-seen.json");
  await env.BACKUP.delete("mcp/settings.json");
  await putBackupFile("Music/library.json", JSON.stringify(library));
  access = (await connect()).access_token;
});

describe("music settings", () => {
  it("is shared by default and can be switched off", async () => {
    const s = (await (await admin("GET", "/connector/settings")).json()) as any;
    expect(s.sections.music).toBe(true);
    expect(data(await tool(access, "music_library")).counts.liked).toBe(2);
    await share({ music: false });
    expect(err(await tool(access, "music_library"))).toContain("Settings → Claude");
    expect(err(await tool(access, "music_like", { tracks: [BOHEMIAN] }))).toContain("Music is not shared");
    await share({ music: true });
    expect(data(await tool(access, "music_library")).counts.playlists).toBe(1);
  });

  it("explains a missing library", async () => {
    await env.BACKUP.delete("documents/Music/library.json");
    expect(err(await tool(access, "music_library"))).toContain("open Music");
  });
});

describe("music_library", () => {
  it("lists liked songs, playlists with songs, artists and albums", async () => {
    const r = data(await tool(access, "music_library"));
    expect(r.backup_at).toBe("2026-12-20T10:00:00.000Z");
    expect(r.liked.tracks.map((t: any) => t.id)).toEqual([BOHEMIAN, RADIO]);
    expect(r.liked.tracks[0]).toMatchObject({ title: "Bohemian Rhapsody", artist: "Queen", duration: "5:55" });
    expect(r.playlists[0]).toMatchObject({ id: "3", name: "Road trip", track_count: 2 });
    expect(r.playlists[0].tracks.map((t: any) => t.title)).toEqual(["Radio Ga Ga", "Bohemian Rhapsody"]);
    expect(r.followed_artists).toEqual([{ id: QUEEN, name: "Queen" }]);
    expect(r.saved_albums[0]).toMatchObject({ id: OPERA, year: "1975" });
  });

  it("filters by text, shows one playlist and pages", async () => {
    const r = data(await tool(access, "music_library", { query: "radio", section: "liked" }));
    expect(r.liked.total).toBe(1);
    expect(r.playlists).toBeUndefined();
    const p = data(await tool(access, "music_library", { playlist: "road trip", limit: 1, offset: 1 }));
    expect(p.playlist).toMatchObject({ id: "3", track_count: 2 });
    expect(p.playlist.tracks.map((t: any) => t.id)).toEqual([BOHEMIAN]);
  });

  it("shows queued changes on top of the backup", async () => {
    await tool(access, "music_unlike", { tracks: ["Radio Ga Ga — Queen"] });
    await tool(access, "music_like", { tracks: ["Don't Stop Me Now — Queen"] });
    const created = data(await tool(access, "music_create_playlist", { name: "Gym", tracks: [RADIO] }));
    await tool(access, "music_rename_playlist", { playlist: "Road trip", name: "Road trip 2026" });
    const r = data(await tool(access, "music_library"));
    expect(r.waiting_changes).toBe(4);
    expect(r.liked.tracks.map((t: any) => t.title)).toEqual(["Don't Stop Me Now", "Bohemian Rhapsody"]);
    expect(r.liked.tracks[0].pending).toBe(true);
    expect(r.playlists.map((p: any) => p.name)).toEqual(["Gym", "Road trip 2026"]);
    expect(r.playlists[0]).toMatchObject({ id: created.playlist_id, pending: true, track_count: 1 });
  });
});

describe("music_search", () => {
  it("returns songs with ids and remembers them for the write tools", async () => {
    youtube();
    const r = data(await tool(access, "music_search", { query: "bohemian rhapsody" }));
    expect(r.results).toEqual([{ id: SEARCHED, title: "Bohemian Rhapsody (Live)", artist: "Queen", album: "Live Killers", duration: "5:55", album_id: "MPREb_live0001", artist_id: QUEEN }]);
    const call = fake.calls[0];
    expect(call.method).toBe("POST");
    expect(call.body.context.client.clientName).toBe("WEB_REMIX");
    expect(call.body.query).toBe("bohemian rhapsody");
    await tool(access, "music_like", { tracks: [SEARCHED] });
    expect((await last()).args.tracks[0]).toMatchObject({ id: SEARCHED, title: "Bohemian Rhapsody (Live)", artists: ["Queen"], albumId: "MPREb_live0001", durationSec: 355, artworkUrl: "https://i.test/l.jpg" });
  });

  it("finds albums and artists", async () => {
    youtube();
    const al = data(await tool(access, "music_search", { query: "jazz queen", kind: "albums" }));
    expect(al.results).toEqual([{ id: "MPREb_jazz00001", title: "Jazz", artist: "Queen", year: "1978", type: "album" }]);
    const ar = data(await tool(access, "music_search", { query: "freddie", kind: "artists" }));
    expect(ar.results).toEqual([{ id: "UCxxxxxxxxxxxxxxxxxxxxx1", name: "Freddie Mercury" }]);
    await tool(access, "music_save_album", { album: "MPREb_jazz00001" });
    expect((await last()).args.album).toMatchObject({ id: "MPREb_jazz00001", title: "Jazz", artists: ["Queen"], artistId: QUEEN, year: "1978" });
    await tool(access, "music_follow_artist", { artist: "Freddie Mercury" });
    expect((await last()).args.artist).toMatchObject({ id: "UCxxxxxxxxxxxxxxxxxxxxx1", name: "Freddie Mercury" });
  });

  it("points to the Title — Artist fallback when YouTube refuses", async () => {
    fake.routes = () => new Response("blocked", { status: 403 });
    const e = err(await tool(access, "music_search", { query: "x" }));
    expect(e).toContain("HTTP 403");
    expect(e).toContain("Title — Artist");
  });
});

describe("music writes", () => {
  it("like: library ids, Title — Artist for the phone to find, unknown ids refused", async () => {
    const r = data(await tool(access, "music_like", { tracks: [RADIO, "Under Pressure — Queen & David Bowie", "Bohemian Rhapsody - Queen"] }));
    expect(r.queued).toBe(true);
    const c = await last();
    expect(c.type).toBe("music.like");
    expect(c.args.tracks).toEqual([
      { id: RADIO, title: "Radio Ga Ga", artists: ["Queen"], durationSec: 348 },
      { title: "Under Pressure", artists: ["Queen & David Bowie"] },
      { id: BOHEMIAN, title: "Bohemian Rhapsody", artists: ["Queen"], album: "A Night at the Opera", durationSec: 355 },
    ]);
    expect(err(await tool(access, "music_like", { tracks: ["zzzzzzzzzzz"] }))).toContain("music_search");
  });

  it("unlike only liked songs", async () => {
    await tool(access, "music_unlike", { tracks: ["bohemian rhapsody"] });
    expect((await last()).args).toEqual({ trackIds: [BOHEMIAN] });
    expect(err(await tool(access, "music_unlike", { tracks: ["Thriller — Michael Jackson"] }))).toContain("No song matching");
  });

  it("playlists: create, use the new id at once, add, remove, rename", async () => {
    const created = data(await tool(access, "music_create_playlist", { name: "Gym" }));
    expect(created.playlist_id).toMatch(/^[0-9a-f-]{36}$/);
    expect((await last()).args).toEqual({ playlistRef: created.playlist_id, name: "Gym" });
    expect(err(await tool(access, "music_remove_from_playlist", { playlist: "Gym", tracks: [RADIO] }))).toContain("is not in");
    await tool(access, "music_add_to_playlist", { playlist: created.playlist_id, tracks: [BOHEMIAN] });
    expect((await last()).args).toMatchObject({ playlistRef: created.playlist_id, tracks: [{ id: BOHEMIAN }] });
    await tool(access, "music_add_to_playlist", { playlist: "Gym", tracks: ["Radio Ga Ga — Queen"] });
    expect((await last()).args.playlistRef).toBe(created.playlist_id);
    const dup = data(await tool(access, "music_add_to_playlist", { playlist: "Road trip", tracks: [RADIO] }));
    expect(dup.warning).toContain("Already in the playlist");
    expect((await last()).args).toMatchObject({ playlistId: 3 });
    await tool(access, "music_remove_from_playlist", { playlist: "3", tracks: ["Radio Ga Ga"] });
    expect((await last()).args).toEqual({ playlistId: 3, trackIds: [RADIO] });
    await tool(access, "music_rename_playlist", { playlist: "Road trip", name: "Trip" });
    expect((await last()).args).toEqual({ playlistId: 3, name: "Trip" });
    expect(err(await tool(access, "music_rename_playlist", { playlist: "Nope", name: "x" }))).toContain("No playlist");
  });

  it("delete playlist is confirmed and pinned", async () => {
    const p = data(await tool(access, "music_delete_playlist", { playlist: "Road trip" }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toContain("Road trip");
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect((await last())).toMatchObject({ type: "music.playlist_delete", args: { playlistId: 3, name: "Road trip" } });

    await env.BACKUP.delete(COMMANDS_INBOX_KEY);
    const again = data(await tool(access, "music_delete_playlist", { playlist: "3" }));
    // the playlist changes on the phone before Andrea confirms
    await putBackupFile("Music/library.json", JSON.stringify({ ...library, playlists: [{ ...library.playlists[0], tracks: [] }] }));
    expect(err(await tool(access, "confirm_action", { action_id: again.action_id }))).toContain("changed or no longer exists");
  });

  it("artists and albums", async () => {
    await tool(access, "music_unfollow_artist", { artist: "queen" });
    expect((await last()).args).toEqual({ artistId: QUEEN, name: "Queen" });
    await tool(access, "music_follow_artist", { artist: "Mina" });
    expect((await last()).args).toEqual({ artist: { name: "Mina" } });
    expect(err(await tool(access, "music_follow_artist", { artist: "UCzzzzzzzzzzzzzzzzzzzzzz" }))).toContain("Unknown artist id");
    await tool(access, "music_remove_album", { album: "A Night at the Opera — Queen" });
    expect((await last()).args).toEqual({ albumId: OPERA, title: "A Night at the Opera" });
    await tool(access, "music_save_album", { album: "Innuendo — Queen" });
    expect((await last()).args).toEqual({ album: { title: "Innuendo", artists: ["Queen"] } });
  });

  it("download: exactly one target", async () => {
    expect(err(await tool(access, "music_download", {}))).toContain("exactly one");
    expect(err(await tool(access, "music_download", { liked: true, playlist: "Road trip" }))).toContain("exactly one");
    await tool(access, "music_download", { liked: true });
    expect((await last()).args).toEqual({ liked: true });
    await tool(access, "music_download", { playlist: "Road trip" });
    expect((await last()).args).toEqual({ playlistId: 3 });
    await tool(access, "music_download", { album: OPERA });
    expect((await last()).args.album).toMatchObject({ id: OPERA, title: "A Night at the Opera" });
    await tool(access, "music_download", { album: "Jazz — Queen" });
    expect((await last()).args.album).toEqual({ title: "Jazz", artists: ["Queen"] });
    await tool(access, "music_download", { tracks: [BOHEMIAN] });
    expect((await last()).args.tracks[0].id).toBe(BOHEMIAN);
    expect((await last()).summary).toContain("Bohemian Rhapsody");
  });

  it("command_status filters by the music section", async () => {
    await tool(access, "music_like", { tracks: [RADIO] });
    const s = data(await tool(access, "command_status", { section: "music" }));
    expect(s.waiting).toHaveLength(1);
    expect(s.waiting[0].type).toBe("music.like");
  });
});

describe("parsing", () => {
  it("reads songs without artist links and skips the type label", () => {
    const r = parseSearch(shelf([{
      playlistItemData: { videoId: "abcdefghijk" },
      flexColumns: [col(run("Song A")), col(run("Song"), run(" • "), run("Artist One, Artist Two"), run(" • "), run("1:02:03"))],
    }]), "songs");
    expect(r.items).toEqual([{ id: "abcdefghijk", title: "Song A", artists: ["Artist One", "Artist Two"], durationSec: 3723 }]);
    expect(parseSearch({}, "albums").items).toEqual([]);
  });

  it("splits Title — Artist", () => {
    expect(splitRef("Song - Remastered 2011 - Queen")).toEqual({ title: "Song - Remastered 2011", artist: "Queen" });
    expect(splitRef("Song — Queen")).toEqual({ title: "Song", artist: "Queen" });
    expect(splitRef("Song")).toEqual({ title: "Song" });
  });
});
