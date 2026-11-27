import { Inject, Injectable, Logger } from "@nestjs/common";
import { createPublicClient, createWalletClient, http, type Hex, type PublicClient, type WalletClient } from "viem";
import { privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import { aevumChain, type Deployment } from "@custos/shared";
import { deployments, SELLER_CONFIG, type SellerConfig } from "./config";

/** viem clients for one seller wallet. Writes are serialised so two deliveries never race on the nonce. */
@Injectable()
export class ChainService {
  readonly log = new Logger(ChainService.name);
  readonly core: Deployment;
  readonly account: PrivateKeyAccount;
  readonly pub: PublicClient;
  readonly wallet: WalletClient;
  private queue: Promise<unknown> = Promise.resolve();

  constructor(@Inject(SELLER_CONFIG) cfg: SellerConfig) {
    this.core = deployments().core;
    const chain = aevumChain(process.env.RPC_URL, Number(process.env.CHAIN_ID ?? this.core.chainId));
    this.account = privateKeyToAccount(cfg.pk);
    this.pub = createPublicClient({ chain, transport: http(undefined, { retryCount: 3 }) }) as PublicClient;
    this.wallet = createWalletClient({ chain, account: this.account, transport: http(undefined, { retryCount: 3 }) });
  }

  /** Run fn after every earlier write from this wallet has finished. */
  serial<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.queue.then(fn, fn);
    this.queue = next.catch(() => undefined);
    return next;
  }

  async now(): Promise<bigint> {
    return (await this.pub.getBlock({ blockTag: "latest" })).timestamp;
  }

  async waitOk(hash: Hex) {
    const r = await this.pub.waitForTransactionReceipt({ hash, timeout: 60_000 });
    if (r.status !== "success") throw new Error(`tx ${hash} reverted`);
    return r;
  }
}
