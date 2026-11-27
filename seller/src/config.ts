import path from "node:path";
import { existsSync, readFileSync } from "node:fs";
import { privateKeyToAccount } from "viem/accounts";
import type { Hex } from "viem";
import { loadDeployments } from "@custos/shared";

export type SellerKind = "good" | "bad";

export interface SellerConfig {
  kind: SellerKind;
  name: string;
  port: number;
  publicUrl: string;
  pk: Hex;
  agentId: number;
  card: Record<string, unknown>;
}

export const SELLER_CONFIG = Symbol("SELLER_CONFIG");
export const PRICE = 500_000n; // 0.50 tUSD8 per call

const ROOT = path.resolve(__dirname, "../..");

export function loadEnv() {
  const f = path.join(ROOT, ".env");
  if (existsSync(f)) process.loadEnvFile(f);
}

export function deployments() {
  return loadDeployments(process.env.DEPLOY_NAME ?? "aevum", path.join(ROOT, "contracts/deployments"));
}

export function sellerConfigs(): SellerConfig[] {
  const { demo } = deployments();
  const card = (f: string) => JSON.parse(readFileSync(path.join(ROOT, "contracts/agent-cards", f), "utf8"));
  const mk = (kind: SellerKind, pkVar: string, port: number, urlVar: string, cardFile: string, agentId: number, expected: string): SellerConfig => {
    const pk = process.env[pkVar] as Hex | undefined;
    if (!pk) throw new Error(`${pkVar} missing in .env`);
    const addr = privateKeyToAccount(pk).address;
    if (addr.toLowerCase() !== expected.toLowerCase()) throw new Error(`${pkVar} is ${addr} but the demo registered ${expected}. Re-run seed.sh.`);
    return { kind, name: kind === "good" ? "good-data" : "bad-data", port, publicUrl: process.env[urlVar] || `http://localhost:${port}`, pk, agentId, card: card(cardFile) };
  };
  return [
    mk("good", "SELLER_PK", Number(process.env.GOOD_PORT ?? 4001), "GOOD_PUBLIC_URL", "seller-good.json", demo.goodSellerId, demo.goodSeller),
    mk("bad", "BAD_SELLER_PK", Number(process.env.BAD_PORT ?? 4002), "BAD_PUBLIC_URL", "seller-bad.json", demo.badSellerId, demo.badSeller),
  ];
}
