import path from "node:path";
import { existsSync } from "node:fs";

export const ROOT = path.resolve(__dirname, "../../..");          // repo root (dist/src -> agent -> root)
export const AGENT_DIR = path.resolve(__dirname, "../..");

/** Loads repo-root .env, then agent/.env (agent-specific overrides). Never logs values. */
export function loadEnv() {
  for (const f of [path.join(ROOT, ".env"), path.join(AGENT_DIR, ".env")]) if (existsSync(f)) process.loadEnvFile(f);
}

export const cfg = {
  get deployName() { return process.env.DEPLOY_NAME ?? "aevum"; },
  get deploymentsDir() { return process.env.DEPLOYMENTS_DIR ?? path.join(ROOT, "contracts/deployments"); },
  get rpcUrl() { return process.env.RPC_URL ?? "https://rpc-test.qday.info"; },
  get port() { return Number(process.env.PORT ?? 4000); },
  /** Send blocked payments anyway (fixed gas) so the revert is mined and visible on the explorer. */
  get demoMode() { return process.env.DEMO_MODE === "true"; },
  get demoGas() { return BigInt(process.env.DEMO_GAS ?? 300000); },
  get sellerUrls() { return (process.env.SELLER_URLS ?? "http://localhost:4001,http://localhost:4002").split(",").map((s) => s.trim()).filter(Boolean); },
  get pqBin() { return process.env.CUSTOS_PQ_BIN ?? path.join(ROOT, "pq/custos-pq"); },
  /** keccak256 of the owner's ML-DSA-65 public key. The agent only accepts mandates signed by this key. */
  get trustedPqKeyHash() { return process.env.TRUSTED_PQ_PUBKEY_HASH?.toLowerCase(); },
  get keeperMs() { return Number(process.env.KEEPER_INTERVAL_MS ?? 30000); },
  get dbPath() { return process.env.DB_PATH ?? path.join(AGENT_DIR, "data/custos.db"); },
  get apiToken() { return process.env.API_TOKEN; },
  get llmModel() { return process.env.LLM_MODEL ?? "claude-opus-5-5"; },
  get llmEffort() { return (process.env.LLM_EFFORT ?? "medium") as "low" | "medium" | "high"; },
  get hasLlm() { return !!(process.env.ANTHROPIC_API_KEY || process.env.ANTHROPIC_AUTH_TOKEN) && process.env.BRAIN !== "scripted"; },
};
