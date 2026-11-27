import { Injectable, Logger, OnModuleInit } from "@nestjs/common";
import { readFileSync } from "node:fs";
import {
  createPublicClient, createWalletClient, http, type Address, type Hex, type PublicClient, type TransactionReceipt, type WalletClient,
} from "viem";
import { privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import { aevumChain, loadDeployments, type DemoDeployment, type Deployment } from "@custos/shared";
import { cfg } from "../config";
import { decryptKeystore } from "../keystore";
import { readSecret } from "../secret";

/** Retries transient failures (RPC hiccups, seller restarts) with exponential backoff. */
export async function withRetry<T>(fn: () => Promise<T>, attempts = 3, baseMs = 500, retryIf: (e: unknown) => boolean = () => true): Promise<T> {
  let last: unknown;
  for (let i = 0; i < attempts; i++) {
    try { return await fn(); } catch (e) {
      last = e;
      if (i === attempts - 1 || !retryIf(e)) break;
      await new Promise((r) => setTimeout(r, baseMs * 2 ** i));
    }
  }
  throw last;
}

/** viem clients for Aevum, Custos addresses, and the agent's signing key (from an encrypted keystore). */
@Injectable()
export class ChainService implements OnModuleInit {
  private readonly log = new Logger("Chain");
  core!: Deployment;
  demo!: DemoDeployment;
  vault!: Address;
  account!: PrivateKeyAccount;
  pub!: PublicClient;
  wallet!: WalletClient;
  keyStorage: "encrypted-keystore" | "plaintext-env (dev only)" = "encrypted-keystore";
  private queue: Promise<unknown> = Promise.resolve();

  async onModuleInit() {
    const d = loadDeployments(cfg.deployName, cfg.deploymentsDir);
    this.core = d.core;
    this.demo = d.demo;
    this.vault = (process.env.VAULT as Address) ?? d.demo.vault;
    const chain = aevumChain(cfg.rpcUrl, Number(process.env.CHAIN_ID ?? d.core.chainId));
    this.account = privateKeyToAccount(await this.loadKey());
    const transport = http(cfg.rpcUrl, { retryCount: 3, retryDelay: 400, timeout: 20_000 });
    this.pub = createPublicClient({ chain, transport }) as PublicClient;
    this.wallet = createWalletClient({ chain, account: this.account, transport });
    this.log.log(`agent ${this.account.address} | vault ${this.vault} | key: ${this.keyStorage}`);
  }

  private async loadKey(): Promise<Hex> {
    const ksPath = process.env.AGENT_KEYSTORE;
    if (ksPath) {
      const pw = await readSecret("AGENT_KEYSTORE_PASSWORD", "Agent keystore password: ");
      return decryptKeystore(JSON.parse(readFileSync(ksPath, "utf8")), pw);
    }
    if (!process.env.AGENT_PK) throw new Error("set AGENT_KEYSTORE (recommended, see `pnpm keystore`) or AGENT_PK");
    this.keyStorage = "plaintext-env (dev only)";
    this.log.warn("AGENT_PK read from .env in plain text. Run `pnpm --filter @custos/agent keystore` and set AGENT_KEYSTORE instead.");
    return process.env.AGENT_PK as Hex;
  }

  /** All agent writes go through here, one at a time, so nonces never collide. */
  serial<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.queue.then(fn, fn);
    this.queue = next.catch(() => undefined);
    return next;
  }

  async now(): Promise<bigint> {
    return (await withRetry(() => this.pub.getBlock({ blockTag: "latest" }))).timestamp;
  }

  receipt(hash: Hex): Promise<TransactionReceipt> {
    return withRetry(() => this.pub.waitForTransactionReceipt({ hash, timeout: 90_000 }), 3, 1000);
  }
}
