import { Inject, Injectable } from "@nestjs/common";
import { keccak256, type Hex } from "viem";
import { custosEscrowAbi } from "@custos/shared";
import { ChainService } from "./chain.service";
import { PRICE, SELLER_CONFIG, type SellerConfig } from "./config";

export enum EscrowStatus { None, Open, Delivered, Released, Refunded }

export class PaymentError extends Error {
  constructor(public readonly status: number, message: string) { super(message); }
}

/** Checks on-chain that an escrow really pays this seller before any data is served. */
@Injectable()
export class EscrowCheckService {
  private inFlight = new Set<string>();

  constructor(private readonly chain: ChainService, @Inject(SELLER_CONFIG) private readonly cfg: SellerConfig) {}

  /** Throws PaymentError unless escrow `id` is Open, from a real Custos vault, to us, in tUSD8, for >= PRICE, with time left. */
  async verify(rawId: string | undefined) {
    if (!rawId || !/^\d+$/.test(rawId)) throw new PaymentError(402, "missing or invalid X-Custos-Escrow header");
    const id = BigInt(rawId);
    const { pub, core, account } = this.chain;
    const e = await pub.readContract({ address: core.CustosEscrow, abi: custosEscrowAbi, functionName: "getEscrow", args: [id] });
    if (e.status !== EscrowStatus.Open) throw new PaymentError(402, `escrow ${id} is not open (status ${EscrowStatus[e.status]})`);
    if (e.seller.toLowerCase() !== account.address.toLowerCase()) throw new PaymentError(402, `escrow ${id} pays someone else`);
    if (e.token.toLowerCase() !== core.tUSD8.toLowerCase()) throw new PaymentError(402, `escrow ${id} is not in tUSD8`);
    if (e.amount < PRICE) throw new PaymentError(402, `escrow ${id} holds ${e.amount}, price is ${PRICE}`);
    const isVault = await pub.readContract({ address: core.CustosEscrow, abi: custosEscrowAbi, functionName: "isVault", args: [e.vault] });
    if (!isVault) throw new PaymentError(402, `escrow ${id} was not opened by a Custos vault`);
    if (e.deliverBy <= (await this.chain.now()) + 5n) throw new PaymentError(402, `escrow ${id} has no time left to deliver`);
    return { id, escrow: e };
  }

  /** One request per escrow at a time (on-chain status stops reuse after delivery). */
  async claim<T>(id: bigint, fn: () => Promise<T>): Promise<T> {
    const k = id.toString();
    if (this.inFlight.has(k)) throw new PaymentError(409, `escrow ${id} is already being served`);
    this.inFlight.add(k);
    try { return await fn(); } finally { this.inFlight.delete(k); }
  }

  /** Proves delivery on-chain with keccak256 of the exact response bytes. */
  async markDelivered(id: bigint, body: Buffer): Promise<{ receiptHash: Hex; txHash: Hex }> {
    const receiptHash = keccak256(body);
    const txHash = await this.chain.serial(async () => {
      const { request } = await this.chain.pub.simulateContract({
        account: this.chain.account, address: this.chain.core.CustosEscrow, abi: custosEscrowAbi,
        functionName: "markDelivered", args: [id, receiptHash],
      });
      const h = await this.chain.wallet.writeContract(request);
      await this.chain.waitOk(h);
      return h;
    });
    return { receiptHash, txHash };
  }

  price() { return PRICE; }
  get cfgName() { return this.cfg.name; }
}
