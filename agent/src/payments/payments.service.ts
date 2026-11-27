import { Injectable, Logger } from "@nestjs/common";
import { decodeEventLog, getAddress, isAddress, keccak256, toBytes, type Address, type Hex } from "viem";
import { custosEscrowAbi, custosVaultAbi, explainError, fmtUSD8, txUrl } from "@custos/shared";
import { ActivityService } from "../activity/activity.service";
import { ChainService, withRetry } from "../chain/chain.service";
import { MandateService } from "../mandate/mandate.service";
import { cfg } from "../config";
import { scanForInjection } from "./injection";

export enum EscrowStatus { None, Open, Delivered, Released, Refunded }

export type PayResult =
  | { ok: true; escrowId: bigint; txHash: Hex }
  | { ok: false; blockedBy: string; message: string; txHash?: Hex };

export interface BuyResult {
  ok: boolean;
  status: "delivered" | "blocked" | "not_delivered" | "rejected" | "error";
  message: string;
  escrowId?: string;
  data?: unknown;            // verified seller data
  untrustedText?: string;    // raw seller text when delivery was NOT proven (never trusted)
  injectionFlags?: string[];
}

interface Offer { price: bigint; payTo: Address; asset: Address; escrow: Address; chainId: number; description: string; resource: string }

const ESCROW_HEADER = "X-Custos-Escrow";

/** x402-style flow: 402 -> PQ mandate check -> vault.pay (escrow) -> retry with X-Custos-Escrow -> verify receipt -> confirm/reject. */
@Injectable()
export class PaymentsService {
  private readonly log = new Logger("Payments");

  constructor(private readonly chain: ChainService, private readonly mandate: MandateService, private readonly activity: ActivityService) {}

  /** Buy one API call from a known seller. Idempotent per (task, url): a retried task never pays twice. */
  async buy(taskId: string | null, url: string, reason: string): Promise<BuyResult> {
    const target = new URL(url);
    if (!cfg.sellerUrls.some((s) => new URL(s).origin === target.origin))
      return { ok: false, status: "blocked", message: `Refused: ${target.origin} is not a known seller. The agent only calls sellers in SELLER_URLS.` };

    const first = await withRetry(() => fetch(target, { signal: AbortSignal.timeout(10_000) }), 3, 500);
    if (first.ok) return { ok: true, status: "delivered", message: "Free resource, no payment needed.", data: await first.json() };
    if (first.status !== 402) return { ok: false, status: "error", message: `Seller answered HTTP ${first.status}.` };

    const offer = this.parseOffer(await first.json());
    if ("error" in offer) return { ok: false, status: "error", message: offer.error };
    this.activity.log({ taskId, kind: "payment_required", seller: offer.payTo, amount: offer.price.toString(),
      message: `Seller asks ${fmtUSD8(offer.price)} tUSD8 for "${offer.description}".`, data: { resource: offer.resource } });

    const idemKey = keccak256(toBytes(`${taskId}|${target.href}`));
    let escrowId: bigint;
    const prior = this.activity.idempotent(idemKey);
    const priorRow = prior ? this.activity.escrow(prior) : undefined;
    if (priorRow && ["open", "delivered"].includes(priorRow.status)) {
      escrowId = BigInt(prior!);
      this.log.log(`idempotent replay: reusing escrow #${escrowId} for ${target.href}`);
    } else {
      const paid = await this.pay(taskId, offer.payTo, offer.price, `${reason} | ${target.href}`, target.href);
      if (!paid.ok) return { ok: false, status: "blocked", message: paid.message };
      escrowId = paid.escrowId;
      this.activity.remember(idemKey, escrowId.toString());
    }

    // Retry with proof of payment. Sellers may need a moment to see the block.
    const res = await withRetry(async () => {
      const r = await fetch(target, { headers: { [ESCROW_HEADER]: escrowId.toString() }, signal: AbortSignal.timeout(90_000) });
      if (r.status >= 500 || r.status === 409) throw new Error(`seller HTTP ${r.status}`);
      return r;
    }, 3, 1500);
    const bytes = new Uint8Array(await res.arrayBuffer());
    const text = new TextDecoder().decode(bytes);
    const responseHash = keccak256(bytes);
    const flags = scanForInjection(text);
    if (flags.length) this.activity.log({ taskId, kind: "injection_detected", seller: offer.payTo, escrowId: escrowId.toString(),
      message: `Possible prompt injection in seller reply: ${flags.join("; ")}.`, data: { excerpt: text.slice(0, 400) } });
    this.activity.updateEscrow(escrowId.toString(), { responseHash });

    const e = await this.getEscrow(escrowId);
    if (e.status === EscrowStatus.Delivered && e.receiptHash.toLowerCase() === responseHash.toLowerCase()) {
      this.activity.updateEscrow(escrowId.toString(), { status: "delivered", receiptHash: e.receiptHash, reviewEndsAt: Number(e.reviewEndsAt) });
      this.activity.log({ taskId, kind: "delivered", seller: offer.payTo, escrowId: escrowId.toString(),
        message: `Seller proved delivery on-chain; receipt hash matches the data received (${responseHash.slice(0, 10)}…).` });
      const c = await this.confirm(taskId, escrowId);
      let data: unknown = text;
      try { data = JSON.parse(text); } catch { /* keep text */ }
      return { ok: true, status: "delivered", message: c ? "Delivered and paid." : "Delivered; confirm failed, keeper will release later.", escrowId: escrowId.toString(), data, injectionFlags: flags };
    }
    if (e.status === EscrowStatus.Delivered) {
      await this.reject(taskId, escrowId, `receipt mismatch: on-chain ${e.receiptHash}, received ${responseHash}`);
      return { ok: false, status: "rejected", message: "Seller's on-chain receipt does not match the data sent. Rejected and refunded.", escrowId: escrowId.toString() };
    }
    const deliverBy = new Date(Number(e.deliverBy) * 1000).toISOString();
    this.activity.log({ taskId, kind: "awaiting_delivery", seller: offer.payTo, escrowId: escrowId.toString(), amount: e.amount.toString(),
      message: `Seller replied but never proved delivery on-chain. Money stays in escrow; the keeper refunds it after ${deliverBy}.` });
    return { ok: false, status: "not_delivered", message: `Seller did not deliver. ${fmtUSD8(e.amount)} tUSD8 stays locked in escrow #${escrowId} and will be refunded automatically.`,
      escrowId: escrowId.toString(), untrustedText: text.slice(0, 2000), injectionFlags: flags };
  }

  /**
   * Pay a seller through the vault. Checks the PQ mandate first, then simulates.
   * A simulated revert is reported in plain English; in DEMO_MODE it is also sent (fixed gas) so the revert is on the explorer.
   */
  async pay(taskId: string | null, seller: string, amount: bigint, reason: string, resource: string | null = null): Promise<PayResult> {
    if (!isAddress(seller)) return { ok: false, blockedBy: "BadAddress", message: `Refused: "${seller}" is not an address.` };
    const to = getAddress(seller);
    const m = await this.mandate.verify();
    if (!m.ok) {
      this.activity.log({ taskId, kind: "mandate_invalid", seller: to, amount: amount.toString(), message: `Refused to pay: ${m.reason}`, data: { mandateHash: m.mandateHash, nonce: m.nonce } });
      return { ok: false, blockedBy: "MandateSignature", message: `Refused: ${m.reason}` };
    }
    this.activity.log({ taskId, kind: "mandate_verified", message: m.reason, data: { mandateHash: m.mandateHash, nonce: m.nonce, setInTx: m.setInTx } });

    const reasonHash = keccak256(toBytes(reason));
    const call = { address: this.chain.vault, abi: custosVaultAbi, functionName: "pay", args: [to, amount, reasonHash] } as const;

    return this.chain.serial(async () => {
      try {
        const { request } = await this.chain.pub.simulateContract({ ...call, account: this.chain.account });
        const hash = await this.chain.wallet.writeContract(request);
        const rcpt = await this.chain.receipt(hash);
        if (rcpt.status !== "success") throw new Error(`pay tx ${hash} reverted`);
        const opened = rcpt.logs.map((l) => { try { return decodeEventLog({ abi: custosVaultAbi, ...l }); } catch { return undefined; } })
          .find((d) => d?.eventName === "PaymentOpened") as any;
        const escrowId: bigint = opened.args.escrowId;
        const e = await this.getEscrow(escrowId);
        this.activity.saveEscrow({ id: escrowId.toString(), taskId, seller: to, resource, amount: amount.toString(), status: "open", deliverBy: Number(e.deliverBy),
          reviewEndsAt: null, receiptHash: null, responseHash: null, reason, reasonHash, openTx: hash, settleTx: null, createdAt: Date.now() });
        this.activity.log({ taskId, kind: "paid", seller: to, amount: amount.toString(), escrowId: escrowId.toString(), txHash: hash,
          message: `Paid ${fmtUSD8(amount)} tUSD8 into escrow #${escrowId}. Seller is paid only after it proves delivery.`, data: { reason, reasonHash, explorer: txUrl(hash) } });
        return { ok: true as const, escrowId, txHash: hash };
      } catch (err) {
        const x = explainError(err);
        if (!x) {
          this.activity.log({ taskId, kind: "error", seller: to, amount: amount.toString(), message: `Payment failed: ${(err as Error).message.split("\n")[0]}` });
          return { ok: false as const, blockedBy: "Error", message: (err as Error).message.split("\n")[0] };
        }
        this.activity.log({ taskId, kind: "blocked", seller: to, amount: amount.toString(), message: x.message, data: { error: x.name, args: x.args, reason } });
        let txHash: Hex | undefined;
        if (cfg.demoMode) txHash = await this.sendForProof(taskId, call, to, amount, x.name);
        return { ok: false as const, blockedBy: x.name, message: x.message, txHash };
      }
    });
  }

  /** DEMO_MODE: send the doomed tx with a fixed gas limit so the vault's revert is mined and anyone can see it. */
  private async sendForProof(taskId: string | null, call: any, to: Address, amount: bigint, errName: string): Promise<Hex | undefined> {
    try {
      const hash = await this.chain.wallet.writeContract({ ...call, account: this.chain.account, chain: this.chain.pub.chain, gas: cfg.demoGas });
      const r = await this.chain.receipt(hash);
      this.activity.log({ taskId, kind: "blocked_onchain", seller: to, amount: amount.toString(), txHash: hash,
        message: r.status === "reverted" ? `On-chain proof: the vault reverted with ${errName}. No money moved.` : `Unexpected: demo tx succeeded.`,
        data: { explorer: txUrl(hash), status: r.status } });
      return hash;
    } catch (e) {
      this.log.warn(`demo proof tx failed to send: ${(e as Error).message.split("\n")[0]}`);
      return undefined;
    }
  }

  async confirm(taskId: string | null, id: bigint): Promise<boolean> {
    return this.settle(taskId, id, "confirm", [id], "confirmed", (e) => `Confirmed escrow #${id}: ${fmtUSD8(e)} tUSD8 released to the seller (+100 reputation feedback).`);
  }

  async reject(taskId: string | null, id: bigint, why: string): Promise<boolean> {
    return this.settle(taskId, id, "reject", [id, keccak256(toBytes(why))], "rejected", (e) => `Rejected escrow #${id}: ${fmtUSD8(e)} tUSD8 back to the vault (${why}).`);
  }

  /** Shared by confirm / reject / keeper refund / release. */
  async settle(taskId: string | null, id: bigint, fn: "confirm" | "reject" | "refund" | "release", args: readonly unknown[],
    status: "confirmed" | "rejected" | "refunded" | "released", msg: (amount: bigint) => string): Promise<boolean> {
    return this.chain.serial(async () => {
      try {
        const { request } = await this.chain.pub.simulateContract({ address: this.chain.core.CustosEscrow, abi: custosEscrowAbi, functionName: fn as any, args: args as any, account: this.chain.account });
        const hash = await this.chain.wallet.writeContract(request);
        const r = await this.chain.receipt(hash);
        if (r.status !== "success") throw new Error(`${fn} reverted`);
        const row = this.activity.escrow(id.toString());
        this.activity.updateEscrow(id.toString(), { status, settleTx: hash });
        this.activity.log({ taskId: taskId ?? row?.taskId ?? null, kind: status, seller: row?.seller, amount: row?.amount, escrowId: id.toString(), txHash: hash,
          message: msg(BigInt(row?.amount ?? 0)), data: { explorer: txUrl(hash) } });
        return true;
      } catch (err) {
        const x = explainError(err);
        this.log.warn(`${fn}(#${id}) failed: ${x?.message ?? (err as Error).message.split("\n")[0]}`);
        return false;
      }
    });
  }

  getEscrow(id: bigint) {
    return withRetry(() => this.chain.pub.readContract({ address: this.chain.core.CustosEscrow, abi: custosEscrowAbi, functionName: "getEscrow", args: [id] }));
  }

  private parseOffer(body: any): Offer | { error: string } {
    const a = body?.accepts?.find((x: any) => x.scheme === "custos-escrow");
    if (!a) return { error: "Seller does not accept Custos escrow payments." };
    const { core } = this.chain;
    if (Number(a.chainId) !== this.chain.pub.chain!.id) return { error: `Seller wants chain ${a.chainId}.` };
    if (!isAddress(a.asset) || getAddress(a.asset) !== getAddress(core.tUSD8)) return { error: "Seller wants a token other than tUSD8." };
    if (!isAddress(a.extra?.escrow) || getAddress(a.extra.escrow) !== getAddress(core.CustosEscrow)) return { error: "Seller points at an unknown escrow contract." };
    if (!isAddress(a.payTo) || !/^\d+$/.test(a.maxAmountRequired)) return { error: "Malformed 402 offer." };
    return { price: BigInt(a.maxAmountRequired), payTo: getAddress(a.payTo), asset: getAddress(a.asset), escrow: getAddress(a.extra.escrow),
      chainId: Number(a.chainId), description: String(a.description ?? "").slice(0, 200), resource: String(a.resource ?? "") };
  }
}
