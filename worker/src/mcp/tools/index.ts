import type { Tool } from "../server";
import { gamesTools } from "./games";
import { gamesTimeTools } from "./games-time";
import { inventoryTools } from "./inventory";
import { commonTools } from "./life-common";
import { lifeTools } from "./life";
import { libraryTools } from "./library";
import { libraryPhotoTools } from "./library-photos";
import { musicTools } from "./music";
import { notesTools } from "./notes";
import { phoneTools } from "./phone";
import { phoneWriteTools } from "./phone-write";
import { photosTools } from "./photos";
import { serverWriteTools } from "./server-write";
import { savedTools } from "./saved";
import { shopTools } from "./shop";
import { socialTools } from "./social";

/** Every tool the connector offers. There is deliberately no Journal tool. */
export const allTools: Tool[] = [
  ...libraryTools, ...gamesTools, ...gamesTimeTools, ...serverWriteTools, ...socialTools, ...shopTools, ...phoneTools, ...notesTools,
  ...lifeTools, ...phoneWriteTools, ...savedTools, ...photosTools, ...musicTools, ...commonTools,
  ...libraryPhotoTools, ...inventoryTools,
];
