import { readFileSync } from "node:fs";
import path from "node:path";
import { getAddress, type Address } from "viem";

export interface Deployment {
  chainId: number;
  deployBlock: number;
  deliveryWindow: number;
  reviewWindow: number;
  tUSD8: Address;
  IdentityRegistry: Address;
  ReputationRegistry: Address;
  CustosReputationAdapter: Address;
  CustosEscrow: Address;
  CustosFactory: Address;
}

export interface DemoDeployment {
  vault: Address;
  owner: Address;
  agent: Address;
  goodSeller: Address;
  badSeller: Address;
  agentId: number;
  goodSellerId: number;
  badSellerId: number;
}

/** Reads contracts/deployments/<name>.json (+ <name>.demo.json). dir defaults to ../contracts/deployments. */
export function loadDeployments(name = "aevum", dir = path.resolve(process.cwd(), "../contracts/deployments")) {
  const read = (f: string) => JSON.parse(readFileSync(path.join(dir, f), "utf8"));
  const d = read(`${name}.json`);
  const demo = read(`${name}.demo.json`);
  const addr = (o: Record<string, unknown>) => {
    for (const k of Object.keys(o)) if (typeof o[k] === "string" && /^0x[0-9a-fA-F]{40}$/.test(o[k] as string)) o[k] = getAddress(o[k] as string);
    return o;
  };
  return { core: addr(d) as unknown as Deployment, demo: addr(demo) as unknown as DemoDeployment };
}
