#!/usr/bin/env node
// Runs the live tests (reads only) with the repo's .env, as TypeScript's
// `pnpm test:live` does. HARDCOVER_LIVE is set here and nowhere else.
import { spawnSync } from "node:child_process";

const { status } = spawnSync("swift", ["test", "--filter", "HardcoverLiveTests", ...process.argv.slice(2)], {
  stdio: "inherit",
  env: { ...process.env, HARDCOVER_LIVE: "1" },
});
process.exit(status ?? 1);
