import type { Tool } from "../server";
import { libraryTools } from "./library";
import { notesTools } from "./notes";
import { phoneTools } from "./phone";
import { shopTools } from "./shop";
import { socialTools } from "./social";

/** Every tool the connector offers. There is deliberately no Journal tool. */
export const allTools: Tool[] = [...libraryTools, ...socialTools, ...shopTools, ...phoneTools, ...notesTools];
