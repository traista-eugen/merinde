// Reads receipt photos. Callers are signed-in users, but their token is checked by the handler
// against the auth server, so deploy with --no-verify-jwt (see supabase/config.toml).
import { backendFromEnv } from "../_shared/receipts/backend.ts";
import { handleParse } from "./handler.ts";

Deno.serve((req) => handleParse(req, { backend: backendFromEnv() }));
