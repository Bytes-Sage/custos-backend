/**
 * Encrypts the agent key into a v3 keystore so the running agent never needs it in plain text.
 *   pnpm --filter @custos/agent keystore            (reads AGENT_PK from the repo .env, asks for a password)
 * Then in agent/.env:  AGENT_KEYSTORE=~/.custos/agent.keystore.json   (and type the password when the agent starts)
 */
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import type { Hex } from "viem";
import { loadEnv } from "../src/config";
import { encryptKeystore } from "../src/keystore";
import { askHidden } from "../src/secret";

async function main() {
  loadEnv();
  const pk = process.env.AGENT_PK as Hex | undefined;
  if (!pk) throw new Error("AGENT_PK not found in .env");
  const out = process.argv[2] ?? path.join(homedir(), ".custos/agent.keystore.json");
  if (existsSync(out)) throw new Error(`${out} already exists; refusing to overwrite`);
  const pw = await askHidden("New keystore password (min 8 chars): ");
  if (pw.length < 8) throw new Error("password too short");
  if (pw !== (await askHidden("Repeat password: "))) throw new Error("passwords do not match");
  const ks = encryptKeystore(pk, pw);
  mkdirSync(path.dirname(out), { recursive: true, mode: 0o700 });
  writeFileSync(out, JSON.stringify(ks, null, 2), { mode: 0o600 });
  console.log(`wrote ${out} for agent 0x${ks.address}\nSet AGENT_KEYSTORE=${out} in agent/.env. You can then remove AGENT_PK from the agent's environment.`);
}
main().catch((e) => { console.error(e.message); process.exit(1); });
