import type { Tool } from "../server";
import { gamesTools } from "./games";
import { libraryTools } from "./library";
import { notesTools } from "./notes";
import { phoneTools } from "./phone";
import { serverWriteTools } from "./server-write";
import { shopTools } from "./shop";
import { socialTools } from "./social";

/** Every tool the connector offers. There is deliberately no Journal tool. */
export const allTools: Tool[] = [
  ...libraryTools, ...gamesTools, ...serverWriteTools, ...socialTools, ...shopTools, ...phoneTools, ...notesTools,
];
