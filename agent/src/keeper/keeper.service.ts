import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from "@nestjs/common";
import { SchedulerRegistry } from "@nestjs/schedule";
import { custosReputationAdapterAbi, fmtUSD8 } from "@custos/shared";
import type { Address } from "viem";
import { ActivityService } from "../activity/activity.service";
import { ChainService } from "../chain/chain.service";
import { EscrowStatus, PaymentsService } from "../payments/payments.service";
import { cfg } from "../config";

/**
 * Handles async failures without anyone watching: every KEEPER_INTERVAL_MS (30 s) it
 *  - refunds escrows whose seller never delivered by deliverBy   (seller gets 0 feedback)
 *  - releases escrows whose review window ended                  (protects honest sellers)
 * refund/release are permissionless on-chain, so any keeper (or the owner) could do this too.
 */
@Injectable()
export class KeeperService implements OnModuleInit, OnModuleDestroy {
  private readonly log = new Logger("Keeper");
  private running = false;

  constructor(
    private readonly chain: ChainService,
    private readonly payments: PaymentsService,
    private readonly activity: ActivityService,
    private readonly scheduler: SchedulerRegistry,
  ) {}

  onModuleInit() {
    this.scheduler.addInterval("keeper", setInterval(() => void this.tick(), cfg.keeperMs));
  }
  onModuleDestroy() {
    if (this.scheduler.doesExist("interval", "keeper")) this.scheduler.deleteInterval("keeper");
  }

  async tick(): Promise<{ refunded: string[]; released: string[] }> {
    const out = { refunded: [] as string[], released: [] as string[] };
    if (this.running) return out;
    this.running = true;
    try {
      const pending = this.activity.escrows(["open", "delivered"]);
      if (!pending.length) return out;
      const now = await this.chain.now();
      for (const row of pending) {
        const id = BigInt(row.id);
        const e = await this.payments.getEscrow(id);
        if (e.status === EscrowStatus.Released || e.status === EscrowStatus.Refunded) {
          this.activity.updateEscrow(row.id, { status: e.status === EscrowStatus.Released ? "released" : "refunded" });
          continue;
        }
        if (e.status === EscrowStatus.Open && now > e.deliverBy) {
          const ok = await this.payments.settle(null, id, "refund", [id], "refunded", (a) => `Seller never delivered: refunded ${fmtUSD8(a)} tUSD8 from escrow #${id} to the vault (0 reputation feedback).`);
          if (ok) { out.refunded.push(row.id); await this.logScore(row.taskId, e.seller); }
        } else if (e.status === EscrowStatus.Delivered && now > e.reviewEndsAt) {
          const ok = await this.payments.settle(null, id, "release", [id], "released", (a) => `Review window over: released ${fmtUSD8(a)} tUSD8 from escrow #${id} to the seller.`);
          if (ok) out.released.push(row.id);
        }
      }
    } catch (err) {
      this.log.warn(`tick failed (will retry next round): ${(err as Error).message.split("\n")[0]}`);
    } finally {
      this.running = false;
    }
    return out;
  }

  private async logScore(taskId: string | null, seller: Address) {
    const score = await this.chain.pub.readContract({ address: this.chain.core.CustosReputationAdapter, abi: custosReputationAdapterAbi, functionName: "scoreOf", args: [seller] });
    this.activity.log({ taskId, kind: "thought", seller, message: `Seller ${seller.slice(0, 6)}…${seller.slice(-4)} reputation is now ${score}/100.`, data: { score } });
  }
}
